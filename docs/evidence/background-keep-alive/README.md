# 后台保活（background-keep-alive）离线验证证据

> **⚠️ 测试代码已按用户要求删除（2027-01-02）**：`apps/reader/test` 与 `apps/reader/test_driver`（共 264 个跟踪文件）已于 2027-01-02 按用户要求删除，仓库当前不再包含或运行这些测试；下文列出的测试文件、测试命令与全量/定向测试通过数字（4198 通过 / 14 跳过 / 0 失败、75 通过等）均为删除前的历史验证记录，不再可复现。`flutter analyze --no-pub` 的静态分析结果（`No issues found!`）仍有效，整体状态仍为**待验证**。

> 范围：记录 `dsh-e8a92c28-408d` 分支「后台保活」需求的离线验证证据——Dart 静态分析、全量/定向测试、设计稿校验与原生声明静态核验。**不含** APK 构建、aapt2 权限核验与真机/模拟器证据，这些项仍为阻塞或待验证（见下文）。

## 验证日期与环境

- **验证日期**：2027-01-02
- **环境**：Linux 容器；Flutter 3.50.4（`/tmp/flutter`，`PUB_CACHE=/root/.pub-cache`）
- **环境缺失（阻塞项）**：无 Java、无 Android SDK、无 Gradle、无 NDK、无 Xcode、无 adb、无真机或模拟器

## 改动文件清单

`git status --short`（2027-01-02，分支 `dsh-e8a92c28-408d`）：

**新增**

- `apps/reader/lib/services/keep_alive/keep_alive_models.dart`
- `apps/reader/lib/services/keep_alive/keep_alive_service.dart`
- `apps/reader/lib/services/keep_alive/keep_alive_controller.dart`
- `apps/reader/lib/services/keep_alive/keep_alive_bindings.dart`
- `apps/reader/lib/features/reader/presentation/settings_keep_alive_section.dart`
- `apps/reader/android/app/src/main/kotlin/dev/example/legado_cross/KeepAliveChannel.kt`
- `apps/reader/android/app/src/main/kotlin/dev/example/legado_cross/KeepAliveService.kt`
- `apps/reader/test/services/keep_alive/keep_alive_service_test.dart`（24 项）
- `apps/reader/test/services/keep_alive/keep_alive_controller_test.dart`（36 项）
- `apps/reader/test/services/keep_alive/keep_alive_bindings_test.dart`（5 项）
- `apps/reader/test/features/reader/settings_keep_alive_section_test.dart`（8 项）
- `docs/design/modu-ui-handoff/prototype/js/09a-keep-alive.js`
- `docs/design/modu-ui-handoff/prototype/css/keep-alive.css`
- `docs/versions/background-keep-alive/README.md`
- `docs/evidence/background-keep-alive/README.md`（本文件）

**修改**

- `apps/reader/lib/main.dart`（创建 `KeepAliveController`、注入设置页路由、装配 `KeepAliveBindings` 租约来源 `app_update` / `agent_install` / `agent_host`）
- `apps/reader/lib/features/reader/presentation/settings_keep_alive_section.dart` 相关设置分组与路由：`settings_page.dart`、`settings_route.dart`、`settings_preferences_section.dart`、`settings_data_about_section.dart`、`reader_shell.dart`、`shelf_page.dart`
- `apps/reader/test/features/reader/settings_page_test.dart`
- `apps/reader/android/app/src/main/AndroidManifest.xml`（保活权限与前台服务声明）
- `apps/reader/android/app/src/main/kotlin/dev/example/legado_cross/MainActivity.kt`（注册保活通道）
- `apps/reader/ios/Runner/AppDelegate.swift`（`legado/keep_alive` 通道与系统有限后台延长）
- `docs/design/modu-ui-handoff/README.md`、`flows.json`、`prototype/discovery.html`、`prototype/js/09b-settings.js`、`settings-module/README.md`、`settings-module/index.html`、`visual-spec.md`
- `docs/dsh-updates.md`、`docs/android-dsh.md`、`docs/platform-matrix.md`、`docs/versions/README.md`

（`.plan-mode/` 为会话工具目录，不属于本需求交付。）

## 已通过（离线）

### a) 静态分析

命令：`flutter analyze --no-pub`（`apps/reader` 下）
结果：**`No issues found!`**（修复后复核）。

### b) 全量测试（分片，单实例逐片）

命令：`flutter test --no-pub --total-shards=4 --shard-index=N --concurrency=2`（N = 0..3）

| 分片 | 通过 | 跳过 | 失败 | 用时 | 结果 |
| --- | --- | --- | --- | --- | --- |
| shard 0 | 1075 | 0 | 0 | 约 3:27 | All tests passed |
| shard 1 | 1088 | 7 | 0 | 约 3:54 | All tests passed |
| shard 2 | 1024 | 1 | 0 | 约 3:51 | All tests passed |
| shard 3 | 1011 | 6 | 0 | 约 3:34 | All tests passed |
| **合计** | **4198** | **14** | **0** | — | 四片均 All tests passed |

日志：`/tmp/shard0-final5.log`、`/tmp/shard1-final5.log`、`/tmp/shard2-final5.log`、`/tmp/shard3-final5.log`（临时文件，不入库）。

> 本机资源有限，全量测试改为**单实例逐分片**执行（不并行），避免并行导致系统重启；四片全部通过。

### c) 定向测试

命令：

```
flutter test --no-pub --concurrency=1 test/services/keep_alive \
  test/features/reader/settings_keep_alive_section_test.dart \
  test/app/app_exit_test.dart
```

结果：**75 通过**（`test/services/keep_alive` 65 项：service 24 / controller 36 / bindings 5；`settings_keep_alive_section_test.dart` 8 项；`app_exit_test.dart` 2 项）。

### d) 设计稿校验

命令：`python3 docs/design/modu-ui-handoff/validate_flows.py`

实际输出（2027-01-02 重跑）：

```
静态检查通过（仅结构与真实 DOM 锚点匹配，不是 UI/交互验收）: docs/design/modu-ui-handoff/flows.json
views=8 flows=12 transitions=71 cases=13 fixtures=4 anchors=131 真实DOM通过=131 失败=0 | 源码定位=461（含改写=4）通过=461 失败=0 | 动态待浏览器验证=91 | 已删除记录=14 | 合计=697
待浏览器验证动态断言 91 条（runtime 字段，静态不判通过/失败）
```

结论：**0 失败**；91 条动态断言待浏览器验证（静态校验通过不等于 UI/交互验收）。

### e) 原生声明与通道静态核验（grep + 人工审查）

`apps/reader/android/app/src/main/AndroidManifest.xml`（权限 `:5-:8`，服务声明 `:46-:53`）：

- 权限：`android.permission.FOREGROUND_SERVICE`、`android.permission.FOREGROUND_SERVICE_SPECIAL_USE`、`android.permission.POST_NOTIFICATIONS`、`android.permission.REQUEST_IGNORE_BATTERY_OPTIMIZATIONS`
- 服务：`<service android:name=".KeepAliveService" android:exported="false" android:foregroundServiceType="specialUse">`，其 `<property android:name="android.app.PROPERTY_SPECIAL_USE_FGS_SUBTYPE" android:value="Keep local reader runtime and in-app download/update tasks alive in background"/>`

通道一致性（`legado/keep_alive`）：

- Dart `apps/reader/lib/services/keep_alive/keep_alive_service.dart` 调用方法：`status`、`start`、`stop`、`requestNotificationPermission`、`openNotificationSettings`、`requestIgnoreBatteryOptimization`、`openAppSettings`、`openAutoStartSettings`
- Kotlin `KeepAliveChannel.kt:34-42` 的 `when (call.method)` 分支与上列 8 个方法逐一对应；返回字段 `started` / `stopped` / `granted` / `opened` / `requested`+`ignoring`、`status` 的 `supported` / `running` / `notificationsAllowed` / `ignoringBatteryOptimizations` / `apiLevel` / `platform` / `mode` 与 Dart 解析键一致
- iOS `apps/reader/ios/Runner/AppDelegate.swift` 的 `legado/keep_alive` 通道方法名同上一组 8 个，`status` 返回 `mode: limitedBackground`，`start`/`stop` 返回 `started: false`/`stopped: false`（不提供前台服务）

以上为**静态核验结论**（grep + 人工审查），不等于原生代码已编译或已运行。

## 未验证 / 阻塞项（如实记录）

- **APK 构建未执行**：本机无 Java / Android SDK / Gradle / NDK / adb / 设备，无法执行 `flutter build apk`。
- **aapt2 合并后权限核验未执行**：无 APK 产物，未对合并后的 Manifest 与最终权限集做 `aapt2` 校验。
- **真机 / 模拟器未验证**：Android 前台服务启停、通知权限弹窗（`POST_NOTIFICATIONS`）、电池优化豁免引导、厂商 ROM 自启动/后台白名单、iOS 有限后台延长与 `UIScene` 监听均无实机证据。
- **Kotlin / Swift 未编译**：仅人工审查，未过编译器；未验证运行时通道注册、权限回调与异常路径。
- **全量测试执行方式**：本机资源有限，采用单实例逐分片（见上文 b），四片均已通过；并行执行曾导致系统重启，因此不并行。

## 状态判定

**Android / iOS 后台保活 = 待验证**：Dart 离线验证通过（analyze 0 issue、全量 4198 通过 / 14 跳过 / 0 失败、定向 75 通过、设计稿校验 0 失败；测试代码已于 2027-01-02 按用户要求删除，上述测试数字为历史验证记录，`flutter analyze` 结果仍有效），构建与真机验证待做。不宣称后台下载已可用，也不宣称开启保活可绕过厂商 ROM 限制。
