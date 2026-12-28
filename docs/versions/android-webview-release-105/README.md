<!-- managed-by: project-standards-template -->
# android-webview-release-105：修复 1.0.5+6 Android release lint 构建异常

| 字段 | 内容 |
| --- | --- |
| 需求标识 | android-webview-release-105 |
| 需求名称 | 修复 1.0.5+6 发布构建的 Android release lint 异常（保留完整检查） |
| 绑定功能分支 | fix/android-webview-release-105 |
| 目标合并分支 | main |
| 需求状态 | 开发中 |
| 创建日期 | 2026-12-28 |
| 更新日期 | 2026-12-28 |

## 背景与目标

PR #3（需求 dsh-web-ui，合并提交 `a239dd9`）已通过五端调试构建，但合并后 main 上的 CI 运行 `52212717495` 出现 Android release lint 异常，`1.0.5+6` 尚未发布。本分支修复该构建异常，保留完整检查（不关闭或绕过 lint 等既有门禁），使 `1.0.5+6` 发布构建通过；修正与发版结果以实际 CI 与构建结果为准。

## 交付范围

包含：定位并修复 main 运行 `52212717495` 暴露的 Android release lint 问题；保持 CI 与构建脚本的完整检查。

排除：不以禁用、降级或跳过 lint 等方式绕过检查；不改动与本次异常无关的功能；发布与 tag 以实际结果为准，不在本文预先固定。

## 功能与行为

当前事实：PR #3 五端调试通过；main 运行 `52212717495` 的 Android release lint 异常；`1.0.5+6` 未发布。采用官方上游修复：将 AGP 从 9.3.1 升级到 9.3.2，保持 Java 17 编译目标、Gradle 9.5、Kotlin 版本、lint 启用、签名与工作流不变，详见下节。

## Android Gradle 构建修复（AGP 9.3.2）

- 异常：CI 运行 `52212717495`（job `161460200349`）中，AGP 9.3.1 的 Android Lint 在 JDK 17 下调用 Java 21 API `java.util.List.removeLast()`，抛出 `NoSuchMethodError`；Gradle wrapper 为 9.5.0。
- 上游依据：官方 issue `522845800` 在 AGP 9.3.2 已修复。Google Maven 上 AGP 9.3.1 依赖的 `intellij-core` 32.3.1 直接调用 `java.util.List.removeLast`，32.3.2 改为调用 Kotlin helper（不再依赖 JDK 21 运行时 API）。
- 修复：`apps/reader/android/settings.gradle.kts` 中 AGP 版本由 `9.3.1` 改为 `9.3.2`（仅此一处）；采用更小的官方补丁，不引入 Gradle Daemon JVM criteria 或 JDK 环境变量配置。
- 不变项：`app/build.gradle.kts` 的 Java 编译目标 17 与 Kotlin `JVM_17` 保持不变；Gradle wrapper 9.5.0、Kotlin 2.4.20、lint 启用、签名与 `.github/workflows` 均未改。
- 校验：`git grep 9.3.1` 仅剩 `scripts/android-probe/app/android/settings.gradle.kts`（独立探针工程，不在本次范围）；CI 工作流无 9.3.1 硬性校验。
- CI 待验：本机无 JDK/Gradle，未运行构建 smoke；待 `build-android` 与 `build-android-test-artifact` 两个 CI job 实际验证（lint 不再报 `NoSuchMethodError`）。

## 阶段成果

| 阶段 | 状态 |
| --- | --- |
| PR #3（dsh-web-ui）五端调试构建 | 通过（合并提交 `a239dd9`） |
| main CI 运行 `52212717495` | Android release lint 异常 |
| Android release lint 修复 | 已写入 AGP 9.3.2 官方上游补丁；CI 待验 |
| `1.0.5+6` 发布 | 未发布 |

## 验收标准

- [ ] Android release 构建通过，且完整检查保持启用（未关闭或绕过 lint）。
- [ ] 修复通过 CI 并合并到 `main`（待实际结果）。
- [ ] `1.0.5+6` 发布按实际结果执行（当前未发布）。

## 依赖与待确认事项

- 依赖 GitHub Actions 实际运行结果与 Android release 构建环境（AGP 9.3.2 从 Google Maven 下载；本机无 JDK/Gradle，尚未做构建 smoke）。
- `1.0.5+6` 发布尚未发生；发布授权、版本号与 tag 以实际发版结果为准。

## 关联文档

- 主需求：[dsh-web-ui](../dsh-web-ui/README.md)
- 规范与索引：[docs/versions/README.md](../README.md)

## 变更记录

| 日期 | 来源或原因 | 原要求与新要求的差异 | 受影响范围 | 处理结果 |
| --- | --- | --- | --- | --- |
| 2026-12-28 | main CI 运行 `52212717495` Android release lint 异常（PR #3 五端调试通过；`1.0.5+6` 未发布） | 新增构建修复需求：保留完整检查，修复 release lint 异常 | Android release 构建、CI 检查门禁、`1.0.5+6` 发布 | 建立需求文档与分支绑定；修正以实际结果为准 |
| 2026-12-28 | CI 运行 `52212717495` job `161460200349`：AGP 9.3.1 lint 在 JDK 17 下报 `NoSuchMethodError`（`java.util.List.removeLast()`）；Gradle 9.5.0 | 无需求变化：确定以 Gradle Daemon JVM criteria 使用 JDK 21 运行 lint，保持编译目标 17 与 lint 启用 | `apps/reader/android/gradle`、`gradle.properties`、本需求文档 | 写入 `gradle-daemon-jvm.properties`（`toolchainVersion=21`）与 `fromEnv=JAVA_HOME_21_X64`；本地无 JDK/Gradle 未做构建 smoke，待 CI 验证 |
| 2026-12-28 | 独立调研：官方 issue `522845800` 在 AGP 9.3.2 已修复（Google Maven `intellij-core` 32.3.1 调 `java.util.List.removeLast`，32.3.2 调 Kotlin helper） | 无需求变化：改用更小的官方补丁（AGP 9.3.1 → 9.3.2），撤销 Gradle Daemon JVM criteria 与 JDK 21 环境变量方案 | `apps/reader/android/settings.gradle.kts`、`gradle.properties`、`gradle-daemon-jvm.properties`、本需求文档 | 删除未跟踪的 `gradle-daemon-jvm.properties`；还原 `gradle.properties` 追加行；AGP 升到 9.3.2；CI 待验 |
