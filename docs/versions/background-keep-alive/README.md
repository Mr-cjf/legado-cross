# background-keep-alive：后台保活

| 字段 | 内容 |
| --- | --- |
| 需求标识 | background-keep-alive |
| 需求名称 | 后台保活（Android 前台服务常驻、iOS 有限后台任务、保活状态查询与系统设置入口） |
| 绑定功能分支 | `dsh-e8a92c28-408d` |
| 目标合并分支 | main |
| 需求状态 | 待验收（离线验证通过（测试代码已于 2027-01-02 按用户要求删除，历史验证记录）；APK 构建与真机验证待做，整体能力仍标「待验证」） |
| 创建日期 | 2027-01-01 |
| 更新日期 | 2027-01-02 |

## 背景与目标

移动端阅读用户在切到后台后继续阅读/听书、执行后台下载、同步书源等场景需要应用进程存活。Android 系统会在后台冻结或回收进程，导致前台任务中断；iOS 只提供有限的后台运行时间。

目标：在 Android 上提供可手动开关的前台服务常驻保活（含通知权限、电池优化豁免、厂商自启动入口的引导），在 iOS 上提供系统允许的有限后台运行时间；桌面端与 Web 明确判定为不支持、不提供入口。

## 交付范围

- **已完成（代码、装配与设计稿；离线验证通过（测试代码已于 2027-01-02 按用户要求删除，历史验证记录），构建与真机待验证）**：
  - **Dart 模型**（`apps/reader/lib/services/keep_alive/keep_alive_models.dart`）：平台支持形态枚举、`status` 返回值解析模型。
  - **Dart 服务层**（`apps/reader/lib/services/keep_alive/keep_alive_service.dart`）：`KeepAliveService` 抽象、`MethodChannelKeepAliveService`、`UnsupportedKeepAliveService`、`createKeepAliveService` 平台选择。
  - **控制器与租约绑定**（`keep_alive_controller.dart`、`keep_alive_bindings.dart`）：把手动开关与运行期租约汇总为「是否应当保活」（`manualEnabled || leases 非空 → shouldRun`）再驱动启停；手动开关经 `ReaderStorage` 持久化（键 `reader.keep_alive.v1`）；仅 Android 前台服务模式真正调用 `start`/`stop`，iOS 有限后台任务与不支持平台只更新本地状态。
  - **设置页入口与路由**（`apps/reader/lib/features/reader/presentation/settings_keep_alive_section.dart`、`settings_route.dart`、`settings_page.dart` 及其他设置分组文件）：设置页「后台保活」分组含手动开关、保活服务/平台能力/通知权限/电池优化状态与刷新状态、申请通知权限、打开通知设置、忽略电池优化、打开应用设置、自启动设置；组件只监听注入的控制器，不创建、不加载、不释放。
  - **`main.dart` 装配与运行期租约来源**：创建 `KeepAliveController`（`createKeepAliveService()`）并注入设置页路由；`_buildKeepAliveBindings()` 把应用更新下载/校验/安装（租约 `app_update`）、内嵌 Agent 运行时安装（`agent_install`）与内嵌 Node / Agent 宿主运行（`agent_host`）绑定为 `KeepAliveLeaseSource`，使「手动开关 + 运行期自动启停」在真实运行期生效。
  - **原生 Android 代码**：`apps/reader/android/app/src/main/kotlin/dev/example/legado_cross/KeepAliveChannel.kt`、`KeepAliveService.kt`（前台服务，`foregroundServiceType=specialUse`）与 `AndroidManifest.xml` 的 `FOREGROUND_SERVICE`、`FOREGROUND_SERVICE_SPECIAL_USE`、`POST_NOTIFICATIONS`、`REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` 权限及服务声明。
  - **原生 iOS 代码**：`apps/reader/ios/Runner/AppDelegate.swift` 的 `legado/keep_alive` 通道与系统有限后台延长（`limitedBackground`，无前台服务）。
  - **设计稿**：`docs/design/modu-ui-handoff` 的 keep-alive 原型（`prototype/js/09a-keep-alive.js`、`prototype/css/keep-alive.css`）与设置模块/视觉规范同步。
  - **测试（测试代码已于 2027-01-02 按用户要求删除，历史验证记录）**：`apps/reader/test/services/keep_alive/`（服务层、控制器、绑定三个文件，当前共 65 项：服务层 24 / 控制器 36 / 绑定 5；第二批时点为 47 项）：离线、不依赖真实平台，覆盖通道解析、容错、异常上抛、平台选择、开关持久化与租约启停；另有 `test/features/reader/settings_keep_alive_section_test.dart`（8 项）与 `test/app/app_exit_test.dart`（2 项）覆盖设置页与退出清理。
- **待验证（离线已验证，构建与真机待做；离线验证为测试代码删除前的历史验证记录）**：
  - APK 构建未执行（本机无 Java / Android SDK / Gradle / NDK / adb / 设备）；aapt2 合并后权限核验未执行。
  - 真机/模拟器未验证：Android 前台服务启停、通知权限弹窗、电池优化豁免引导、厂商 ROM 自启动/后台白名单、iOS 有限后台延长与 `UIScene` 监听；Kotlin/Swift 仅人工审查、未编译。

明确不包含：桌面端与 Web 的保活实现；开机自启动；通知文案与图标定制；iOS 长时后台音频等特殊后台模式。

## 功能与行为

- 通道名固定为 `legado/keep_alive`，方法名与原生实现对齐：`status`、`start`、`stop`、`requestNotificationPermission`、`openNotificationSettings`、`requestIgnoreBatteryOptimization`、`openAppSettings`、`openAutoStartSettings`。
- `status` 返回 map：`supported`、`running`、`notificationsAllowed`、`ignoringBatteryOptimizations`、`apiLevel`、`platform`、`mode`。Dart 侧安全解析：缺失或类型不符时 `supported` / `running` 默认 `false`、`platform` 默认 `android`、`mode` 按平台推断（`android` → `foregroundService`、`ios` → `limitedBackground`、其它 → `unsupported`）。
- 平台支持形态：`mode == 'foregroundService'` → Android 前台服务；`mode == 'limitedBackground'` → iOS 有限后台任务；其余或 `supported == false` → 不支持。
- 动作类方法的返回约定：`start` 取 `started`、`stop` 取 `stopped`、`requestNotificationPermission` 取 `granted`、`openAutoStartSettings` 取 `opened`、`requestIgnoreBatteryOptimization` 取 `requested` 或 `ignoring` 任一为 `true` 即视为成功；`openNotificationSettings` 与 `openAppSettings` 直接读取 bool 结果；返回 `null`、类型不符或非 map 时按 `false` 处理。
- 异常：`PlatformException`（以及原生未注册通道时的 `MissingPluginException`）不在服务层吞掉，原样上抛，由 controller 捕获并降级提示。
- 不支持平台：`UnsupportedKeepAliveService` 的 `status` 返回 `supported: false`、`running: false`、`platform: 'unsupported'`、`mode: 'unsupported'`，其余动作返回 `false`，且不调用原生通道。
- `createKeepAliveService` 平台选择：Web 恒返回不支持实现；`platformOverride` 优先于 `defaultTargetPlatform`；Android / iOS 返回通道实现（可注入自定义 `MethodChannel`）；其余平台返回不支持实现。构造不调用原生通道。
- 控制器行为：`load()` 先从存储恢复手动开关，再刷新原生状态并同步启停；`shouldRun = manualEnabled || leases.isNotEmpty`；同一租约 owner 重复获取/释放幂等，任一租约释放到空且手动开关关闭时才停止前台服务；原生调用失败记录 `lastError` 并提示降级，不向界面抛出。
- 绑定器行为：`KeepAliveBindings` 把每个来源的 `isActive` 映射为租约，`attach()` 立即同步一次且幂等，`detach()` 释放全部租约；绑定器不直接操作原生通道，全部经控制器完成。

## 阶段成果

> 注：本节中的 `flutter test` 命令与通过数字（47/47、4198 通过 / 14 跳过 / 0 失败、75 通过）均为历史验证记录；Flutter 测试代码已于 2027-01-02 按用户要求删除（`apps/reader/test`、`apps/reader/test_driver` 不再存在），不再运行 `flutter test`；`flutter analyze --no-pub` 静态门禁结果仍有效。

- **第一批（2027-01-01）**：需求文档、Dart 模型、Dart 服务层、服务层单测；离线 `flutter analyze --no-pub` 与定向 `flutter test --no-pub test/services/keep_alive` 通过。
- **第二批（2027-01-02）**：Dart 控制器与租约绑定、设置页「后台保活」UI 与路由接线、原生 Android（通知权限、电池优化豁免、厂商自启动入口、前台服务）与 iOS（有限后台任务）代码、`docs/design/modu-ui-handoff` 设计稿；定向 `flutter test --no-pub test/services/keep_alive` **47/47 通过**（离线、不依赖真实平台）。
- **第三批（2027-01-02）**：`main.dart` 装配与运行期租约来源接线（`app_update` / `agent_install` / `agent_host`）；离线验证全量复核：`flutter analyze --no-pub` 无 issue，全量 `flutter test --no-pub` 4 分片单实例逐片执行合计 **4198 通过 / 14 跳过 / 0 失败**，定向 `test/services/keep_alive` + `settings_keep_alive_section_test.dart` + `app_exit_test.dart` **75 通过**，设计稿 `python3 docs/design/modu-ui-handoff/validate_flows.py` **0 失败**（697 项，其中 91 条动态断言待浏览器验证）；证据见 [docs/evidence/background-keep-alive/README.md](../../evidence/background-keep-alive/README.md)。
- **后续批次**：APK 构建与 aapt2 合并后权限核验、真机/模拟器验证（Android 前台服务与权限流程、厂商 ROM 策略、iOS 有限后台任务）。

## 验收标准

> 注：本节中「离线测试覆盖/通过」相关的 Flutter 测试已随测试代码于 2027-01-02 按用户要求删除，相关表述为历史验证记录；`flutter analyze --no-pub` 静态门禁结果仍有效；整体状态仍为待验收 / 待验证。

- [x] 第一批：`flutter analyze --no-pub` 0 issue，`flutter test --no-pub test/services/keep_alive` 全部通过（离线、不依赖真实平台；测试代码已于 2027-01-02 按用户要求删除，历史验证记录）；见下方验收记录。
- [x] 原生通道（Android / iOS）代码已实现，方法名与返回字段与本服务层一致（离线测试以模拟通道覆盖）。
- [x] 设置页入口、路由与 controller / bindings 已实现；桌面端与 Web 经 `UnsupportedKeepAliveService` 返回不支持、不提供保活控制（离线测试覆盖）。
- [x] `main.dart` 装配完成，应用更新下载/校验/安装、内嵌 Agent 运行时安装与内嵌 Node 运行期间自动启停接线完成（控制器/绑定层离线测试覆盖；真机行为待验证）。
- [ ] Android 真机可启停前台服务并完成通知权限、电池优化豁免、厂商自启动入口跳转；iOS 可查看有限后台任务状态；APK 已构建并留存真机/模拟器证据（**APK 未构建、aapt2 合并后权限未核验、无真机/模拟器证据**）。
- [x] 回归：既有测试集（含 `settings_page_test`）不因本需求失败——装配后全量 `flutter test --no-pub` 4 分片合计 4198 通过 / 14 跳过 / 0 失败（单实例逐片执行；测试代码已于 2027-01-02 按用户要求删除，历史验证记录）。

## 验收记录

> 注：以下记录中的 Flutter 测试命令与通过数字均为历史验证记录；测试代码已于 2027-01-02 按用户要求删除，仓库当前不再包含或运行这些测试。`flutter analyze --no-pub` 结果仍有效。

- 2027-01-01（第一批，Linux 容器，分支 `dsh-e8a92c28-408d`）：`flutter analyze --no-pub` 0 issue；`flutter test --no-pub test/services/keep_alive` 通过（离线，模拟 `legado/keep_alive` 通道）。
- 2027-01-02（第二批）：controller、bindings、设置页 UI、路由、原生 Android·iOS 代码与设计稿落地；定向 `flutter test --no-pub test/services/keep_alive` **47/47 通过**（离线，不依赖真实平台；本批复核测试文件内 `test(` 计数为 47）。**APK 未构建、无真机证据**，该批次时点 `main.dart` 装配未完成（已由第三批完成），整体仍为**待验证**；后续批次补记构建与真机记录。
- 2027-01-02（第三批，Linux 容器，分支 `dsh-e8a92c28-408d`）：`main.dart` 装配与租约来源接线完成；`flutter analyze --no-pub` 无 issue；全量 `flutter test --no-pub` 4 分片单实例逐片执行合计 **4198 通过 / 14 跳过 / 0 失败**（shard 0: 1075/0/0、shard 1: 1088/7/0、shard 2: 1024/1/0、shard 3: 1011/6/0）；定向 `test/services/keep_alive` + `settings_keep_alive_section_test.dart` + `app_exit_test.dart` **75 通过**；设计稿 `python3 docs/design/modu-ui-handoff/validate_flows.py` **0 失败**（views=8 flows=12 transitions=71 cases=13 fixtures=4 anchors=131 真实DOM通过=131 失败=0；源码定位=461 通过=461 失败=0；动态待浏览器验证=91；合计=697）。**APK 未构建（无 Java/Android SDK/Gradle/NDK/adb/设备）、aapt2 合并后权限未核验、无真机证据**，Android/iOS 后台保活整体仍为**待验证**。证据：[docs/evidence/background-keep-alive/README.md](../../evidence/background-keep-alive/README.md)。

## 依赖与待确认事项

- 依赖原生通道 `legado/keep_alive` 的方法名与字段与本服务层一致；Android `KeepAliveChannel` / `KeepAliveService` 与 iOS `AppDelegate` 已按此实现。
- 真机行为（前台服务启停、通知权限弹窗、电池优化豁免、各厂商自启动入口）无法在离线单测中覆盖；APK 未构建前不宣称后台保活或后台下载可用，开启保活也不保证绕过厂商 ROM 限制，仍需保持前台。
- iOS 后台运行时间由系统限制，不能保证长时保活；不提供前台服务。
- 桌面端与 Web 明确不支持，不提供入口。
- 待验证：APK 构建与 aapt2 合并后权限核验（本机无 Java / Android SDK / Gradle / NDK / adb / 设备）、真机/模拟器验证（Android 前台服务启停与通知权限弹窗、电池优化豁免引导、厂商 ROM 策略、iOS 有限后台延长与 `UIScene` 监听）；Kotlin/Swift 仅人工审查、未编译。`main.dart` 装配与租约来源接线已完成（`app_update` / `agent_install` / `agent_host`），设置页提示「应用更新下载/安装、内嵌 Agent 运行时安装与运行期间会自动开启前台服务」在真实运行期随租约生效，但仍待真机验证。

## 关联文档

- [版本需求索引](../README.md)
- 使用说明与限制：[android-dsh.md](../../android-dsh.md)、[dsh-updates.md](../../dsh-updates.md)、[platform-matrix.md](../../platform-matrix.md)
- 离线验证证据：[docs/evidence/background-keep-alive/README.md](../../evidence/background-keep-alive/README.md)
- 设计稿：`docs/design/modu-ui-handoff` 的设置模块与 keep-alive 原型
- 技术设计与实施任务：尚未单独建文档，交付范围与验收以本文件为准。

## 变更记录

| 日期 | 来源或原因 | 原要求与新要求的差异 | 受影响范围 | 处理结果 |
| --- | --- | --- | --- | --- |
| 2027-01-01 | 初始需求建立 | 新建 background-keep-alive 需求文档：定义后台保活范围、Dart 服务层契约与验收标准 | 需求文档、Dart 服务层与服务单测 | 第一批（模型 + 服务层 + 单测）完成并通过离线验证；原生通道与 UI 接线由后续任务交付 |
| 2027-01-02 | 第二批交付与文档同步 | 无范围变化：补充实际落地范围、验收勾选与验证状态（APK 未构建、无真机证据，待验证） | 需求文档全文、`docs/dsh-updates.md`、`docs/android-dsh.md`、`docs/platform-matrix.md` | controller/bindings/设置页 UI/路由/原生 Android·iOS 代码/设计稿完成；47/47 定向测试通过；`main.dart` 装配与真机验证待后续批次 |
| 2027-01-02 | 第三批交付与验证收尾 | 无范围变化：补记 `main.dart` 装配与运行期租约来源、离线全量/定向验证与设计稿校验结果，状态由「开发中」更新为「待验收（离线验证通过，构建与真机待验证）」 | 需求文档全文、`docs/versions/README.md`、`docs/platform-matrix.md`、`docs/dsh-updates.md`、`docs/android-dsh.md`、`docs/evidence/background-keep-alive/README.md` | `main.dart` 装配完成；`flutter analyze --no-pub` 无 issue、全量 4198 通过 / 14 跳过 / 0 失败、定向 75 通过、设计稿 0 失败；**APK 未构建、aapt2 权限未核验、无真机证据**，整体待验证 |
| 2027-01-02 | 用户要求删除全部 Flutter 测试代码 | 用户要求删除 Flutter 测试代码；`apps/reader/test`（260 个跟踪文件）、`apps/reader/test_driver`（4 个文件）已删除，不再运行 `flutter test`；离线测试通过数字改为历史验证记录，`flutter analyze --no-pub` 静态门禁结果仍有效；需求状态保持「待验收」、整体能力保持「待验证」 | 需求文档、`docs/evidence/background-keep-alive/README.md`、索引与相关平台/说明文档 | 测试文件已删除；相关验证数字旁已加历史记录注记；状态与待验证项保持不变 |
