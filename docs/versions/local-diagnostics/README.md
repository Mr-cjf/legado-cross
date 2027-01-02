# local-diagnostics：本地诊断日志（结构化事件、滚动落盘与诊断包导出）

| 字段 | 内容 |
| --- | --- |
| 需求标识 | local-diagnostics |
| 需求名称 | 本地诊断日志：纯 Dart 结构化事件核心、本地滚动文件、全局异常捕获、脱敏与诊断包导出 |
| 绑定功能分支 | `feat/local-diagnostics` |
| 目标合并分支 | `main` |
| 需求状态 | 验收中（P3 复评：有条件通过，正式验收待闭环）——P0 契约与设计门禁已落盘并修订，P0.5 设计稿门禁全部完成并勾选，P1/P2 实现完成（P1 已勾选 36/37、P2 已勾选 7/11，见 [acceptance.md](acceptance.md)）；全量分片 `flutter test`（8/8 分片、332 文件、5676 通过 / 0 失败 / 31 跳过）、`git diff --check`、证据档（[全量测试](../../evidence/local-diagnostics/full-test-2027-01-02.md)、[审阅记录](../../evidence/local-diagnostics/review-record.md)）已留档；剩余未勾 P1-34（工作树范围隔离）、P2-01（人工核对）、P2-04（六端保存对话框实测）、P2-05（真实取消/失败与半截文件）、P2-10（主线程/UI 实测）；macOS 维持只读、默认禁用导出已由用户确认 |
| 创建日期 | 2027-01-02 |
| 更新日期 | 2027-01-02 |

> 分支绑定核对（2027-01-02，用户确认新建功能分支后）：已从原绑定分支 `backup/pre-integration-20260102`（HEAD `d011410`，`chore: snapshot local work before upstream integration`）基于当前 HEAD 创建并检出 `feat/local-diagnostics`，`git branch --show-current` 实测输出 `feat/local-diagnostics`；创建前后 `git status --short` 逐行一致，工作区未提交改动完整保留；未执行 git add/commit/push。原分支 `backup/pre-integration-20260102` 为备份/集成快照分支，保留作历史记录，不再作为本需求绑定。

## 背景与目标

阅读端出问题（启动失败、HTTP 失败、书源解析/JS 异常、UI 卡顿）时，目前只有三类**内存**日志可查，进程结束即丢失，用户复现后无法跨重启取证：

| 既有能力 | 位置 | 现状 |
| --- | --- | --- |
| HTTP 内存日志（200 条） | `apps/reader/lib/core/services/http_log_store.dart`（`HttpLogStore`，默认 `maxEntries = 200`、`recording = true`） | 仅内存环形、`recording = false` 只停新增不清空；MCP `get_http_logs` / `get_http_log` / `set_http_log_recording` 可读写 |
| 当前操作日志 | `apps/reader/lib/core/services/source_operation_log.dart`（`SourceOperationLog`，内存、非持久化；`run` 以 `runZoned` 绑定操作上下文） | 只读文本行；对 detail/stack 做脱敏与限长；不落盘 |
| 书源诊断存储 | `apps/reader/lib/core/services/source_diagnostic_store.dart`（`SourceDiagnosticStore`，`maxTotal = 500`、`maxPerSource = 50`） | 内存环形，按源限量，可查询与聚合 |

同时缺少全局异常采集（`apps/reader/lib/main.dart` 当前入口直接 `runApp(const _BootstrapApp())`，未装配 `runZonedGuarded` / `FlutterError.onError` / `PlatformDispatcher.instance.onError` / `ErrorWidget.builder`），启动失败只有错误页与重试，没有可带走的诊断证据。已有脱敏基础为 `HttpLogSanitizer`（`apps/reader/lib/core/services/http_log_sanitizer.dart`：`truncateUtf8`、`redactBody`、`sanitizeUrl`、`sanitizeHeaders`，统一替换 `***`），本地持久化可复用它并补齐路径、URL 用户信息、Bearer、JWT、邮箱、手机号识别。

目标：在 `apps/reader` 内建立**纯 Dart 结构化日志核心 + 本地滚动文件 + 既有三套内存日志的适配器**，默认关闭持久化，不引入第三方日志框架，不接任何外部上报。分支完成后：

- 用户与支持者可按需在「关于 → 日志与诊断」打开本地诊断记录，跨启动持续留下固定事件码的结构化事件（JSONL），并能导出单个 UTF-8 JSON 诊断包；
- 崩溃/未捕获异常由**入口安装的全局钩子**捕获，开启授权后写入独立的 `crash/` 日志（授权 OFF 时不产生任何事件文件）；首帧前捕获的事件先进入有界内存缓存，落盘器在首帧后读取授权才启用；
- 落盘与导出的内容只含白名单字段（无自由文本），URL、路径、请求头、Cookie、请求响应正文、账户信息、书名、书源内容、原始异常堆栈不落盘；
- 既有 HTTP/操作/诊断三套内存日志的字段、容量、文本格式与开关语义保持不变，仅新增适配输出；
- 导出保存能力按 P0 固化的平台结论门禁：macOS 在 read-only entitlements 解除前默认禁用导出，HarmonyOS 明确禁用导出与本地落盘，其余四端代码支持、运行待验证（见 [事件契约](event-contract.md) 第 13 节）。

## 交付范围

包含：

- **日志核心**（`apps/reader/lib/core/logging/`）：`log_event.dart`（事件模型与校验）、`app_logger.dart`（记录入口与级别过滤）、`log_context.dart`（关联 ID 传递）、`log_sanitizer.dart`（独立文本脱敏防线，复用 `HttpLogSanitizer`）、`rolling_log_sink.dart`（单写者异步队列、滚动文件、清理与清空）、`log_preferences.dart`（默认 OFF 的偏好，`AtomicJsonStore` 读写）、`log_exporter.dart`（诊断包重建与导出前二次校验）。
- **启动与异常装配**（`apps/reader/lib/app/`）：`logging_bootstrap.dart`（首帧后读取授权再装配落盘、回放早期缓存）、`global_error_capture.dart`（四钩子入口安装与去重），以及 `apps/reader/lib/main.dart` 入口改造。
- **既有内存日志适配**：`HttpLogStore`（200 条）、`SourceOperationLog`、`SourceDiagnosticStore`（500/50）向结构化事件的只读输出，不改变其既有协议。
- **脱敏**：字段白名单为主（封闭字段，无自由文本）；`log_sanitizer` 作为独立文本防线复用 `HttpLogSanitizer`（顺序见功能与行为 §4）；导出二次校验。
- **UI 设计稿（强制前置门禁）**：`docs/design/modu-ui-handoff/local-diagnostics/`（`index.html` 可交互稿 + `README.md`）须先于任何 UI 实现完成并获用户明确确认（AGENTS.md:24-33「UI 交互变更：设计稿先行（强制）」）；同步 `docs/design/modu-ui-handoff/settings-module/README.md`（「关于」分组新增「日志与诊断」入口行）。覆盖范围：设置入口、日志与诊断页（开关默认关且配置缺失/损坏关、不清历史语义、事件字段与级别筛选、空状态）、导出确认与不支持状态、不可恢复清空确认、ErrorWidget 安全占位、启动失败错误码与清理/重试。
- **开关与入口**：「关于 → 日志与诊断」入口（经 `SettingsRouteConfig.onOpenLogs` 注入，保持现有七组目录不变）；平台门禁读取 `PlatformCapabilities.diagnosticsSave`（P0 已固化，见 [事件契约](event-contract.md) 第 13 节：Android/iOS/Windows/Linux `available`、macOS `planned`、HarmonyOS/unknown `unavailable`）。
- **测试**：`apps/reader/test/core/logging/`、`apps/reader/test/app/global_error_capture_test.dart`、设置页组件测试。
- **文档**：本需求文档、[事件契约](event-contract.md)、[验收清单](acceptance.md)、`docs/versions/README.md` 索引登记（P0 初版已登记）；六端状态在 `docs/platform-matrix.md` 如实登记（由后续改动该文件的任务执行）。

明确排除：

- 不引入第三方日志框架（不新增如 logger/hive 等日志依赖），不接外部上报、崩溃上报、遥测或网络发送；诊断包只由用户手动导出。
- 不改变 `HttpLogStore`（200 条、`recording` 语义）、`SourceOperationLog`（现有 `runZoned` 上下文、文本行格式、20 操作/24 事件/160 长度上限）、`SourceDiagnosticStore`（500/50）的既有字段、容量与文本格式；不把落盘开关与 HTTP 内存开关合并。
- 不改变 MCP `get_http_logs` / `get_http_log` / `set_http_log_recording` 的既有语义；`set_http_log_recording` 不获得开启落盘或导出的权限；**不新增任何读写落盘日志、清空落盘文件、导出诊断包或查看导出包的 MCP 工具**（远程通道不能开启落盘、不能导出、不能清除本地事件文件）。
- 不改动业务逻辑、解析/HTTP/JS 行为、设置页七组目录与顺序；不打包原 `.jsonl` 文件、`preferences.json`、数据库（书源/Cookie/草案/令牌）进诊断包。
- P0（含本次修订）只改 `docs/versions/local-diagnostics/**` 文档；不改业务代码、不改 `docs/platform-matrix.md`、不提交 git；后续 P1/P2 的范围与授权另行明确。

边界：

- 现有三套内存日志在 P1/P2 继续按原样工作，适配器只消费其已脱敏/固定类别的数据，不影响其容量与开关；默认 OFF 时也不产生落盘副作用。
- 存储只在 `getApplicationSupportDirectory()/logs/` 下写入本模块命名的文件；清理/清空不越界（不跟随符号链接、不递归删目录、不触碰偏好与其它文件）。
- 诊断入口位于「关于」分组内，不新增设置分组（现有 `SettingsGroupId` 七个值，id 依次为 `appearance` / `nav` / `agent` / `app` / `downloadcache` / `sources` / `about`，见 `apps/reader/lib/features/reader/presentation/settings_page.dart:35-46`）。
- UI 交互变更（入口行、日志与诊断页、导出/清空确认、错误占位与启动失败页的可见改动）按 AGENTS.md:24-33 设计稿先行：用户明确确认「UI 稿没有问题」前不得修改业务代码或原型。

## 功能与行为

> 以下均为**待开发 / 待对齐**内容；事件字段、枚举、范围、映射、落盘归属、平台门禁与首帧前策略以 [事件契约](event-contract.md) 为唯一执行依据，验收项编号见 [验收清单](acceptance.md)。P1 中 `log_event.dart`、`app_logger.dart`、`log_context.dart`、`log_preferences.dart` 与 `PlatformCapabilities.diagnosticsSave` 已在工作区落盘（见阶段成果），其余待开发。

### 1. 事件模型与日志核心（P1 部分已落盘）

- 级别 `LogLevel`：`debug` / `info` / `warn` / `error` / `fatal`；正式版最低写入级别 `info`（`debug` 不落盘、不导出、不进入诊断包）。
- 模块 `LogModule`：`app` / `bootstrap` / `http` / `source` / `parser` / `js` / `performance`。
- 固定事件码 `LogCode`：`APP_STARTED`、`BOOT_FAILED`、`HTTP_COMPLETED`、`SOURCE_FAILED`、`PARSE_FAILED`、`JS_FAILED`、`UI_STALL`、`UNHANDLED_ERROR`（完整枚举与每事件允许字段见事件契约）。
- 公共字段：`schemaVersion`、UTC 时间、级别、模块、事件码；按事件允许 `requestId` / `taskId` / `statusCode` / `upstreamCode` / `durationMs` / `retryCount` / `errorCategory`，另只允许 `platform`、`appVersion` 两个非敏感扩展字段（事件契约封闭列出）。
- **不接受任意 `message` / `extra`**（也不接受任意 metadata、堆栈、异常文本、URL 等）：字段全部是枚举、有界数值、有格式 ID 或版本号，**没有自由文本字段**；写入只能经强类型工厂构造，读取（`fromJson`/导入）遇未知或禁止键整条拒绝；未知枚举值/格式不符拒写并计无效；禁止以哈希（md5/sha1/sha256 等）变相保留凭据、URL 或其它被禁值。
- 关联 ID：`requestId` 在同一次逻辑请求（含重试）内复用；`taskId` 的 `op-<操作号>` 由 `SourceOperationLog` 现有操作号派生，**只在生成它的进程会话内有效**（重启后操作号从 1 重新计数，同一字符串代表新任务，不跨会话关联，不写回内存日志字段）。
- 序列化：每条事件为一行 JSON（JSONL），UTF-8、无 BOM、`\n` 换行、键按字典序、UTC 毫秒时间；`schemaVersion = 1`（当前值）。

### 2. 本地滚动存储、队列与清空（待开发）

- 位置：`getApplicationSupportDirectory()/logs/`；普通日志 `app-<UTC>-<序号>.jsonl`，异常日志 `crash/crash-<UTC>-<序号>.jsonl`（`<UTC>` 为 `yyyyMMdd-HHmmss`，`<序号>` 为 3 位零填充 `001`–`999`；命名与匹配规则见事件契约第 1 节）。
- **落盘目录由事件码决定**：`UNHANDLED_ERROR`、`BOOT_FAILED` → `crash/`；其余六个事件 → 普通 `logs/`；`level` 只影响队列优先级、舍弃顺序与 flush 策略，不决定目录（事件契约 2.1/2.5）。
- **文件序号规则**（消除同秒冲突、定死跨重启策略）：新建文件前扫描目标目录中同 UTC 秒的现存匹配文件，取最大序号 +1（无则 `001`），不覆盖任何已有文件；同一 UTC 秒内（含重启后的新实例）序号单调递增不回退；达到 `999` 时等待到下一个 UTC 秒再创建；不同时间戳的序号互不冲突；序号只在同秒内有意义。
- 限额：单文件 1 MiB；普通日志最多 10 个文件；异常日志最多 3 个文件；保留 7 天（按修改时间）；数量淘汰按创建时间最旧优先（同秒按序号最小）。
- 单写者异步队列：容量上限 512 条，批量写入；队列满载时舍弃低级别事件（顺序 `info`/`warn` → `error` → `fatal` 最后）并统计丢弃量 `droppedQueue`；`UNHANDLED_ERROR`/`BOOT_FAILED` 与 `fatal` 优先并限时 flush。
- 清理边界：只清理本模块命名匹配的文件（`logs/` 根 `^app-\d{8}-\d{6}-\d{3}\.jsonl$`、`logs/crash/` 内 `^crash-\d{8}-\d{6}-\d{3}\.jsonl$`）；不跟随符号链接（含目录与文件项）、不递归删除目录、不触碰 `preferences.json` 及其他任何文件；清理失败不阻断业务、不抛出到 UI。
- **清空（必做，P1 提供核心操作、P2 提供页面入口）**：显式清空只移除本模块命名匹配的事件文件（与清理相同边界），不动偏好、其它文件与链接目标；关闭开关不清空（关闭只停新增）；清空须二次确认。
- 生命周期：退出时对队列做限时 flush；单条事件或日志内部失败绝不影响业务行为。

### 3. 全局异常捕获与启动失败（待开发）

- `main.dart` 入口改造：`runZonedGuarded` 包裹、`FlutterError.onError`、`PlatformDispatcher.instance.onError`、`ErrorWidget.builder` 安全占位（渲染固定占位文案，不回显异常文本/堆栈；**不产生事件**，由 `FlutterError.onError` 统一记录并去重）。
- **钩子入口安装，落盘首帧后启用**：四个钩子在 `main()` 中 `WidgetsFlutterBinding.ensureInitialized()` 之后、`runApp` 之前安装（只保存/转发回调，不读磁盘、不落盘）；首帧后由 `logging_bootstrap` 读取 `preferences.json` 授权再装配落盘器：ON → 启用并回放早期缓存；OFF → NoopLogger、清空缓存、不写任何文件。
- **首帧前早期缓存**：首帧前捕获的 `UNHANDLED_ERROR`、`BOOT_FAILED`（已校验的强类型事件）进入内存有界缓存，上限 64 条、满则弃最旧并累计 `droppedPreBootstrap`；首帧后授权 ON 回放写入 `crash/`，OFF 清空不落盘（事件契约第 14 节）。
- 去重与防重入：同一错误经多个钩子上报只记一条 `UNHANDLED_ERROR`；日志/捕获钩子内部再抛错不得递归；捕获过程**保留原错误语义**（原有处理仍被调用，不吞异常、不改变返回值/退出行为）。
- 钩子 → `code`/`level`/`errorCategory` 的固定映射与分类规则见事件契约 6.5/6.6（仅依据固定异常类型/结构化错误码/既有固定类别，禁止读取异常 message/堆栈文本做关键词分类）。
- 启动失败：保留现有清理（关闭已创建运行时）与重试流程；失败页面回显固定错误码（契约错误类别的固定映射，不显示原始异常文本）；`BOOT_FAILED` 仅在授权 ON 时写入 `crash/`。

### 4. 脱敏与零泄漏（待开发）

- 字段白名单为主：只有事件契约列出的字段可名写入，**当前 `schemaVersion = 1` 的合法事件不含任何自由文本字段（因此也不含 `***`）**；导出二次校验：导出前按同一白名单重建对象，任何不在白名单的键被丢弃/整条拒绝。
- `log_sanitizer` 是独立文本防线（供外部文本兜底与未来字段扩展，不构成可写自由文本的授权）：顺序为 `HttpLogSanitizer.truncateUtf8` → `redactBody` → `sanitizeUrl` → 本模块补充规则 → 末尾 `truncateUtf8`（与 `http_log_entry.dart:27-38` 的 `_sanitizeError` 同序）；补充识别：URL（含用户信息/主机/路径/查询/片段）、本地与文件路径、URL 用户信息（`user:pass@`）、Bearer、JWT、邮箱、手机号，统一替换 `***`；统一替换串不哈希、不保留前后缀。
- 不保存：URL、路径、请求头、Cookie、请求/响应正文、账户信息、书名、书源内容、原始异常堆栈；不以哈希变相保留凭据；同一内容脱敏后不得以编码、分片等形式绕过；任何字段值含 `***` 视为非法格式拒写。
- **零泄漏验收口径**：以落盘 `logs/**/*.jsonl` 与导出 JSON 为扫描对象——所有哨兵原值出现次数 = 0、禁止/自由文本键 = 0、事件中不出现 `***`；`***` 的正确性只在 `log_sanitizer` 单测中验证（见 [验收清单](acceptance.md) P1-24、P1-25）。

### 5. 开关、设置入口、清空与导出（待开发 / P2）

- 本地诊断记录默认 **OFF**（含异常落盘）；开关状态存于 `logs/preferences.json`，经 `AtomicJsonStore` 原子读写；缺失或主备均不可用、未知 `schemaVersion`/非法内容按 OFF 处理，主文件损坏时按既有 `AtomicJsonStore` 行为回退有效 `.bak` 备份（按备份内容校验），不崩溃、不自动把损坏文件覆盖为 ON；关闭只停新增、不清空已有事件文件（清空须用户显式操作并二次确认）。
- HTTP 内存开关独立（`HttpLogStore.recording` 现状语义不变）；HTTP 统一日志需**两开关同时开**（持久化诊断开关 ON 且 HTTP 内存开关 ON）；`set_http_log_recording` 等 MCP 调用不赋予远程开启落盘/导出的权限，也不改变持久化偏好；不新增读写落盘、清空、导出或查看导出包的 MCP 工具。
- 设置入口：「关于 → 日志与诊断」（保持七组目录不变，经 `SettingsRouteConfig.onOpenLogs` 注入）；**`onOpenLogs` 未注入时入口行不触发任何动作（禁用、不可点、不新建实例、不崩溃，不显示任何日志内容；具体呈现以已确认设计稿为准）**——与 [验收清单](acceptance.md) P1-32 同一口径。
- 诊断包：单个 UTF-8 JSON；导出前重新白名单过滤（二次校验）；只含白名单事件与统计元信息（`schemaVersion`、`generatedAt`、`appVersion`、`platform`、`counts`、`events`；`counts` 只含 `events`、`droppedQueue`、`droppedPreBootstrap`、`droppedInvalid`、`files` 五个整数，`files` 为导出时刻本模块命名匹配的现存事件文件总数），不打包原日志文件、`preferences.json` 或数据库。
- **平台门禁（P0 固化结论，取代原「待探测」）**：导出保存入口读取 `PlatformCapabilities.diagnosticsSave` 三态（`available` 才可操作；`planned`/`unavailable` 禁用并给固定说明，不静默失败）——Android/iOS/Windows/Linux 为 `available`（代码支持、运行待验证）；**macOS 因两份 entitlements 仅 `com.apple.security.files.user-selected.read-only`（`DebugProfile.entitlements:13`、`Release.entitlements:9`）阻断写入，`planned`，默认禁用导出**，解禁前置条件见事件契约第 13 节；**HarmonyOS 无 `file_picker`/`path_provider` 的 ohos 适配，导出与本地落盘均明确禁用**。本地日志落盘依赖 `getApplicationSupportDirectory()` 可用，不可用时按 OFF 行为运行、不崩溃、不生成文件。
- 导出取消/失败：用户取消不产生文件、无错误副作用；保存失败回显固定错误码且不留下半截文件。
- 页面（P2，设计稿确认后实现）：「日志与诊断」页显示开关状态、落盘目录/文件数与占用、丢弃统计（含 `droppedQueue`/`droppedPreBootstrap`）、最近事件摘要（仅白名单字段）、清空与导出的明确说明与二次确认；不直接展示/复制 `logs/` 原文。

### 6. 既有内存日志适配（待开发，回归约束）

- `HttpLogStore`（200 条）：适配输出 `HTTP_COMPLETED`（`requestId`、`statusCode`、`durationMs`、`retryCount`、`errorCategory`），**不**输出 URL、方法、请求/响应头、正文、其 metadata 原值；`recording=false` 时只停新增，适配器同样不再新增；`level`/`errorCategory` 按事件契约 6.4 固定规则。
- `SourceOperationLog`：以现有操作号派生 `taskId` `op-<操作号>`（**会话内有效**），不向文本行添加字段；输出 `SOURCE_FAILED`/`PARSE_FAILED`/`JS_FAILED` 等固定类别；其既有文本格式、上限与脱敏保持不变。
- `SourceDiagnosticStore`（500/50）：只消费其已分类/已脱敏的记录字段映射的固定类别，不改变按源限量与查询语义。
- 所有适配只读消费；既有内存协议测试全量回归通过（见验收清单）。

## 阶段成果

| 阶段 | 内容 | 依赖 | 状态 |
| --- | --- | --- | --- |
| P0 契约与设计门禁 | 需求文档（本文档）、[事件契约](event-contract.md)、[验收清单](acceptance.md)；`docs/versions/README.md` 索引登记；分支核对（P0 阶段为 `backup/pre-integration-20260102`；2027-01-02 用户确认新建功能分支后已创建 `feat/local-diagnostics` 并回填绑定）；方案已确认：纯 Dart 核心 + 本地滚动文件 + 三套内存日志适配、默认 OFF、无第三方日志框架、不上报；按 co-oracle 审查（p0-review）完成脱敏口径、crash/ 归属、钩子映射与分类、平台结论入契约、示例修正、taskId 会话内语义、首帧前捕获、序号/counts 定义、设计稿门禁、验证表述等修订 | — | 已落盘并修订（仅 `docs/versions/local-diagnostics/**`；未提交 git）；C6 复核：有条件通过（P0 契约与文档不再阻断），正式验收待 P1/P2 未勾项闭环 |
| P0.5 UI 设计稿门禁（UI 开工前置） | `docs/design/modu-ui-handoff/local-diagnostics/`（`index.html` 可交互稿 + `README.md` 设计依据/多端自适应/亮暗主题/无障碍/待确认项）；同步 `docs/design/modu-ui-handoff/settings-module/README.md`「关于」组入口行；提交用户审阅并获明确确认「UI 稿没有问题」后才可进入 UI 实现（AGENTS.md:24-33） | 独立任务（设计稿任务 p0-design） | 设计稿齐备并获用户确认（2027-01-02），P0.5-01～P0.5-04 全部勾选：`index.html`（约 32.7 KB）与 `README.md` 已落盘并覆盖五项评审路径与清空二次确认；用户确认「设计稿通过（可进入 P2 UI 实现）」；确认前未改本需求 UI 业务代码或原型；`settings-module` 稿已同步「关于」组入口行与 `onOpenLogs` 注入/缺省禁用说明（P0.5-02 已勾选，2027-01-02）；**P0.5-04 已复核通过（2027-01-02）**：设计稿 `README.md:23` 平台门禁改为唯一门禁 `PlatformCapabilities.diagnosticsSave` 三态（`available` 可操作；`planned`/`unavailable` 禁用并给固定说明），补 macOS `planned`（read-only entitlements 阻断、默认禁用导出）与 HarmonyOS `unavailable`（禁用导出与本地落盘）固化结论；`index.html:292` 提示按能力位语义并说明两端处置；`README.md:3/:34` 状态标注改为已获用户确认并区分已确认结论与待验证；`settings-module/README.md:91` 与 `:49` 统一为未注入时整行禁用（不隐藏）。详见 [acceptance.md](acceptance.md) P0.5-04 复核记录；P1-36 显式开工条件（P0.5-01～P0.5-03）已满足，P0.5 门禁整体收尾完成，可进入 P2 UI 实现；C6 判定有条件通过，本阶段无未决项 |
| P1 本地日志与异常闭环 | `core/logging/` 七个文件、`app/logging_bootstrap.dart`、`app/global_error_capture.dart`、`main.dart` 入口改造、三套内存日志适配、偏好与队列/轮转/清理/清空、MCP 边界、测试（`test/core/logging/`、`test/app/global_error_capture_test.dart`、设置页组件测试） | P0 契约；P0.5 设计稿确认（仅入口行 UI） | 实现完成；P1 已勾选 36/37（仅 P1-34 未勾：工作树混有并行功能改动、提交范围未隔离）；P1-30 全量分片 `flutter test` 8/8 分片退出码 0、覆盖 332/332 文件、5676 通过 / 0 失败 / 31 跳过（源码声明跳过，见 [full-test-2027-01-02.md](../../evidence/local-diagnostics/full-test-2027-01-02.md)）；P1-37 git 审阅通过、P1-33 文档一致复核通过（见 [review-record.md](../../evidence/local-diagnostics/review-record.md)）；C5a 两安全阻断已修复并最小验证通过（`flutter analyze --no-pub` 无问题；`rolling_log_sink_test` 18/18、`log_preferences_test` 36/36、`logging_bootstrap_test` 28/28，共 82 通过 0 失败）；C5b 补齐启动失败页「错误码 BOOT_FAILED」与清理说明、清空确认层「N 条（普通与异常）记录」计数（`main_entry_test` 9/9、`test/features/logs` 36/36、analyze 无问题）；P3 复评：有条件通过 |
| P2 查看 / 导出 / 交付 | 「关于 → 日志与诊断」页面与开关、清空确认、诊断包导出（按平台能力位门禁、取消/失败处理）、六端平台矩阵如实登记、验收记录与状态回填 | P1；P0.5 设计稿确认（页面 UI 实现前） | 实现完成（P2 已勾选 7/11：P2-02、P2-03、P2-06、P2-07、P2-08、P2-09、P2-11）；P2-08 证据档（[full-test-2027-01-02.md](../../evidence/local-diagnostics/full-test-2027-01-02.md)、[review-record.md](../../evidence/local-diagnostics/review-record.md)）已落盘并链接；P2-09 需求状态/阶段成果/变更记录与索引已回填；P2-11 逐屏复核 9 场景（设置入口、关于未接入、日志页、导出确认、保存失败、平台禁用说明、清空二次确认、ErrorWidget 安全占位、启动失败重试）与已确认设计稿一致、无阻断偏差（D1-D9 非阻断偏差、V1 设备走查未做已登记）；P3 复评：有条件通过；未勾 P2-01/P2-04/P2-05/P2-10（缺人工核对、真机/保存对话框实测、主线程/UI 实测） |

## 验收标准

- [ ] P0：需求文档、事件契约、验收清单齐备，元信息齐全且绑定分支与 `git branch --show-current` 一致；本次 P0 修订只改 `docs/versions/local-diagnostics/**`，未改业务代码、未改 `docs/versions/README.md` 与 `docs/platform-matrix.md`、未提交 git。**P0 为纯文档阶段，按 `docs/standards/verification.md:12`「仅文档：核对内容、路径和相对链接，运行 `git diff --check`；另查未跟踪文档的格式」检查，不执行 `flutter analyze/test`**（P0 已完成项见 [acceptance.md](acceptance.md) P0 节）。
- [x] P0.5：UI 设计稿先行与用户确认——`docs/design/modu-ui-handoff/local-diagnostics/index.html` 与 `README.md` 齐备并覆盖要求页面状态、同步 `settings-module` 稿、用户明确确认「UI 稿没有问题」；确认前未改 UI 业务代码或原型。**（2027-01-02 更新：设计稿齐备、用户确认「设计稿通过（可进入 P2 UI 实现）」、`settings-module` 稿同步与 P0.5-04 口径一致性复核均已完成（P0.5-01～P0.5-04 均已勾选）；P0.5 门禁整体完成，详见 [acceptance.md](acceptance.md) P0.5 节）**
- [ ] P1/P2（代码改动阶段）：按 [验收清单](acceptance.md) 逐项判定，重点包括：默认 OFF 不产生事件文件、脱敏零泄漏哨兵扫描（哨兵=0、无自由文本键、事件无 `***`）、开启后跨启动持续记录、既有内存日志协议回归、七组设置不变、导出取消/失败、轮转与清理/清空边界、异常去重/防重入、首帧前捕获与退出 flush、平台门禁与六端如实标注；验证命令 `pwsh -NoProfile -Command 'Set-Location -LiteralPath apps/reader && flutter analyze --no-pub && flutter test --no-pub'`（预算 300s）通过，且 `git diff --check` 通过（适用于 P1/P2 代码改动，不适用于 P0 文档阶段）。
- [ ] 实现与文档一致；六端状态以 `docs/platform-matrix.md` 的实际登记为准，未验证标「待验证」，不得以推断代替验证。

## 依赖与待确认事项

- **分支绑定（已确认，2027-01-02）**：用户明确要求新建功能分支；已基于 `backup/pre-integration-20260102`（HEAD `d011410`）创建并检出 `feat/local-diagnostics`，元信息「绑定功能分支」与 `docs/versions/README.md` 索引行已回填，工作区未提交改动完整保留（创建前后 `git status --short` 一致）；未执行 git add/commit/push。
- **工作区既有改动**：工作区存在大量与本次需求无关的未提交改动（书源诊断、朗读、MCP 等）；P0 修订只改 `docs/versions/local-diagnostics/**`；P1/P2 的实现文件另行明确范围，不得把无关改动纳入本需求提交。
- **UI 设计稿门禁（已获用户确认，2027-01-02）**：`docs/design/modu-ui-handoff/local-diagnostics/index.html`（约 32.7 KB）与 `README.md` 已齐备并覆盖要求页面状态；用户已明确确认「设计稿通过（可进入 P2 UI 实现）」，确认记录见 [acceptance.md](acceptance.md) P0.5-03；确认前未改本需求 UI 业务代码或原型（`apps/reader/lib/features/reader/presentation/` 无本需求改动；`docs/design/modu-ui-handoff/prototype/` 下并发出现的工作区改动属「发现书源按需加载」任务，与本需求无关）。`docs/design/modu-ui-handoff/settings-module/` 稿已同步「日志与诊断」入口行与 `onOpenLogs` 注入/缺省禁用说明（P0.5-02 已勾选，2027-01-02）。**已完成（2027-01-02）**：P0.5-04 口径一致性修订后复核通过并已勾选——设计稿 `README.md:23` 平台门禁改为唯一门禁 `PlatformCapabilities.diagnosticsSave`（仅 `available` 可操作，`planned`/`unavailable` 禁用并给固定说明），补 macOS `planned`（read-only entitlements 阻断、默认禁用导出）与 HarmonyOS `unavailable`（禁用导出与本地落盘）固化结论；`index.html:292` 提示按能力位语义并说明两端处置；设计稿 `README.md:3/:34` 状态标注改为已获用户确认并区分已确认结论与待验证事项；`settings-module/README.md:91` 与 `:49` 统一为未注入时整行禁用（不隐藏）。P1-36 显式条件（P0.5-01～P0.5-03）已满足，P0.5 门禁整体收尾完成，可进入 P2 UI 实现（详见 [acceptance.md](acceptance.md) P0.5-04 复核记录）。
- **平台结论（P0 已固化，见事件契约第 13 节）**：Android/iOS/Windows/Linux 代码支持 `file_picker.saveFile`、运行待验证，`diagnosticsSave = available`；macOS 源码支持但 `DebugProfile.entitlements:13` 与 `Release.entitlements:9` 仅 `com.apple.security.files.user-selected.read-only` → 写入被阻断，`planned`，**默认禁用导出**（解禁二选一，**用户已于 2027-01-02 确认方案 (b)**：维持只读沙盒、默认禁用导出并登记——macOS 两份 entitlements 保持 `com.apple.security.files.user-selected.read-only` 不变，不开放 macOS 导出，平台矩阵与 P2-04/P2-07 按此登记；方案 (a) 仅在后续用户另行决定解禁时适用：两份 entitlements 改为 `com.apple.security.files.user-selected.read-write` 并在 macOS 实测导出成功后开放）；HarmonyOS 无 `file_picker`/`path_provider` 的 ohos 适配（`file_picker 13.4.1`、`path_provider 2.1.7` 平台声明均无 ohos）→ `unavailable`，**明确禁用导出与本地落盘**。导出/保存入口以 `PlatformCapabilities.diagnosticsSave`（`platform_capabilities.dart:137-148`）为唯一平台门禁。
- **关于组件既有测试（预检）**：`apps/reader/test/features/reader/settings_data_about_test.dart:148-227` 既有断言基于「关于墨读」「开源许可」两行（`aboutRowKey`/`licensesRowKey`/`infoKey` 等）；新增「日志与诊断」入口行时，仅允许同步更新该分组条目数量/顺序相关期望，**不得放宽或删除既有行为断言**；`settings_page_test.dart:123-124` 与 `:49-66` 断言的七组目录/顺序不受影响（P1-30/P1-31/P1-32/P1-36）。
- **文件命名与阈值（本阶段已定）**：`<UTC>` = `yyyyMMdd-HHmmss`、序号 3 位零填充 `001`–`999` 与同秒/跨重启规则、1 MiB / 10 个 / 3 个 / 7 天 / 队列 512 / 首帧前缓存 64、`UI_STALL` 等事件字段范围均以 [事件契约](event-contract.md) 为准；实现如需调整须先改契约与验收清单。
- **六端实测**：本机仅 Windows；Android/iOS/macOS/Linux/HarmonyOS 未实测前一律标「待验证」，不得以本地单测代替。六端状态登记在 `docs/platform-matrix.md`（由后续改动该文件的任务执行，P0 阶段因范围限制未改）。
- **MCP 权限边界**：`set_http_log_recording` 只切内存 recording；不新增任何读写落盘日志、清空事件文件、导出诊断包或查看导出包的 MCP 工具；不新增远程开启落盘/导出的工具；实现时需有单测与工具清单快照锁定该边界（P1-10、P2-06）。

## 关联文档

- [事件契约 event-contract.md](event-contract.md)（字段、枚举、范围、映射、落盘归属、关联 ID、平台门禁、首帧前策略）
- [验收清单 acceptance.md](acceptance.md)（P0/P0.5/P1/P2 可判定验收项）
- 验收证据：[全量分片测试证据档](../../evidence/local-diagnostics/full-test-2027-01-02.md)、[审阅记录（P1-37/P2-11）](../../evidence/local-diagnostics/review-record.md)
- [版本与功能分支需求文档规范](../README.md)
- [六端平台矩阵](../../platform-matrix.md)（P1/P2 登记六端状态）
- UI 设计稿：`docs/design/modu-ui-handoff/local-diagnostics/index.html`（可交互稿已齐备）、`docs/design/modu-ui-handoff/local-diagnostics/README.md`（设计依据/多端自适应/亮暗主题/无障碍/待确认项）；`docs/design/modu-ui-handoff/settings-module/README.md`（「关于」组已同步「日志与诊断」入口行与 `onOpenLogs` 交互说明）；规范 `AGENTS.md:24-33`、`docs/design/modu-ui-handoff/visual-spec.md` §14
- 规范：`docs/standards/verification.md`（仅文档改动与代码改动的检查差异）、`docs/standards/workspace.md`（未跟踪文件与工作区检查）、`docs/design/platform-adaptation-layer.md`（三态能力位与诊断码约定）
- 既有实现（P1 适配对象，不改变协议）：`apps/reader/lib/core/services/http_log_store.dart`（`HttpLogStore` 200 条）、`apps/reader/lib/core/services/source_operation_log.dart`（`SourceOperationLog`）、`apps/reader/lib/core/services/source_diagnostic_store.dart`（`SourceDiagnosticStore` 500/50）、`apps/reader/lib/core/services/http_log_sanitizer.dart`（`HttpLogSanitizer`）、`apps/reader/lib/core/persistence/atomic_json_store.dart`（`AtomicJsonStore`）
- 既有入口与设置：`apps/reader/lib/main.dart`（`_BootstrapApp` 启动壳）、`apps/reader/lib/features/reader/presentation/settings_page.dart`（`SettingsGroupId` 七组）、`apps/reader/lib/features/reader/presentation/settings_route.dart`（`SettingsRouteConfig`，P1 新增 `onOpenLogs`）、`apps/reader/lib/features/reader/presentation/settings_data_about_section.dart`（关于分组）、`apps/reader/lib/services/mcp/mcp_tools.dart`（`set_http_log_recording`）
- 平台与许可：`apps/reader/pubspec.lock`（`file_picker 13.4.1`、`path_provider 2.1.7` 及其平台实现版本）、`apps/reader/macos/Runner/DebugProfile.entitlements`、`apps/reader/macos/Runner/Release.entitlements`、`apps/reader/lib/core/platform/platform_capabilities.dart`（`diagnosticsSave`）
- 已落盘的 P1 文件（工作区）：`apps/reader/lib/core/logging/log_event.dart`、`app_logger.dart`、`log_context.dart`、`log_preferences.dart`

## 变更记录

| 日期 | 来源或原因 | 原要求与新要求的差异 | 受影响范围 | 处理结果 |
| --- | --- | --- | --- | --- |
| 2027-01-02 | 首次建立需求文档（P0 契约与设计门禁） | 初始版本，无差异 | 需求文档、事件契约、验收清单、索引 | 新建 `docs/versions/local-diagnostics/README.md`、`event-contract.md`、`acceptance.md`，并在 `docs/versions/README.md` 登记索引；绑定分支按 `git branch --show-current` 写为 `backup/pre-integration-20260102` |
| 2027-01-02 | co-oracle 审查（p0-review）结论，P0 修订 | ① 脱敏口径：原 P1-25 要求落盘 `***` 可见，与「封闭白名单字段、无自由文本、非法值拒写」矛盾 → 改为「落盘/导出：哨兵=0、无自由文本键、事件不含 `***`；`***` 只在 sanitizer 单测验证」；② crash/ 归属：原「fatal 才写 crash/」与 `UNHANDLED_ERROR` 可用 error 级矛盾 → 改为按 `code` 归属（`UNHANDLED_ERROR`/`BOOT_FAILED` → `crash/`）并新增钩子→code/level/errorCategory 映射与分类规则；③ 补 UI 设计稿先行门禁（`docs/design/modu-ui-handoff/local-diagnostics/` + 用户确认 + 同步 settings-module 稿）；④ 平台结论入契约：macOS read-only entitlements 阻断（默认禁用、解禁前置）、HarmonyOS 无适配禁用导出与本地落盘、`PlatformCapabilities.diagnosticsSave` 三态登记，取代「待探测」；⑤ 修正示例行 `statusCode:0` 的 `level` 为 `error` 并明示 6.4 优先序；⑥ `taskId` `op-<n>` 明确为会话内有效，取代冲突的「不跨进程/跨会话复用」；⑦ 补首帧前捕获策略（钩子入口安装、落盘首帧后、早期缓存 64、`droppedPreBootstrap`）、清空口径统一为必做、入口缺省口径统一为「禁用不触发/不崩溃」、同秒文件名与跨重启序号策略、`counts.files` 语义、全局异常分类规则；⑧ P0 验证表述改为仅文档检查（不执行 analyze/test），补相对链接与未跟踪文件格式检查；⑨ sanitizer 顺序补末尾 `truncateUtf8`；⑩ MCP 边界补「不新增读写落盘/清空/导出/查看工具」；⑪ 补关于组件既有测试预检 | 需求文档、事件契约、验收清单 | 已修订三份文档（工作区未提交，未改索引与其它文件）；需求状态更新为「开发中（P0 修订完成、P1 部分落盘、UI 设计稿进行中）」；阶段成果补 P0.5 设计稿门禁并如实记录现状 |
| 2027-01-02 | 用户三项决策确认（分支与设计门禁、平台结论） | ① 用户要求新建功能分支 → 绑定由 `backup/pre-integration-20260102` 改为 `feat/local-diagnostics`（基于原 HEAD `d011410` 创建，工作区未提交改动完整保留）；② 用户确认「设计稿通过（可进入 P2 UI 实现）」→ P0.5 设计稿门禁获得用户确认，可进入 P2 UI 实现（`settings-module` 稿同步待 co-designer 另行完成，P0.5-02 未勾选）；③ 用户确认 macOS 维持 read-only entitlements、默认禁用导出并登记 → 平台结论二选一确定为方案 (b) | 元信息、分支核对、阶段成果 P0/P0.5、验收标准 P0.5、依赖与待确认事项、`docs/versions/README.md` 索引行、[acceptance.md](acceptance.md) P0.5 门禁项与 P0-02 注记 | 已回填绑定与决策留档；未改业务代码；未 git add/commit/push |
| 2027-01-02 | P0.5 门禁收尾（settings-module 稿同步已完成） | `settings-module` 稿已在「关于」组新增「日志与诊断」入口行与 `SettingsRouteConfig.onOpenLogs` 注入/缺省禁用说明（不新增第八组），P0.5-02 勾选；P0.5-04 口径一致性审阅对照设计稿 README/index.html 与需求 README、事件契约、验收清单，发现平台门禁表述差异（设计稿「逐端探测 `file_picker` 保存能力」vs 契约第 13 节唯一门禁 `PlatformCapabilities.diagnosticsSave` 三态与 macOS `planned`/HarmonyOS `unavailable` 固化结论），未勾选并记录差异；其余口径（默认 OFF 含异常、关闭只停新增不清空、导出前说明、清空二次确认与范围、未接入入口禁用、筛选/导出/清空范围）一致 | 元信息需求状态、阶段成果 P0.5 行、验收标准 P0.5、依赖与待确认事项、关联文档、[acceptance.md](acceptance.md) P0.5 节与 P1-36 注记 | 已更新事实记录；P0.5 门禁未整体收尾（P0.5-04 待设计稿对齐后复核）；未改业务代码；未 git add/commit/push |
| 2027-01-02 | P0.5-04 复核通过（设计稿口径对齐） | 按 P0.5-04 审阅结论修订设计稿口径：① 设计稿 `README.md:23` 平台门禁由「逐端探测 `file_picker` 保存能力」改为唯一门禁 `PlatformCapabilities.diagnosticsSave`（`available` 可操作，`planned`/`unavailable` 禁用并给固定说明），补 macOS `planned`（read-only entitlements 阻断、默认禁用导出，维持只读方案 (b)）与 HarmonyOS `unavailable`（禁用导出与本地落盘）固化结论；`index.html:292` 固定提示改为能力位语义并说明两端处置（场景选项 :221 与 README:13 同步）；② 设计稿 `README.md:3` 改为已获用户确认（P0.5-03 已勾选）、`:34` 区分已确认结论与仍待验证事项；`settings-module/README.md:91` 与 `:49` 统一为「未注入 `onOpenLogs` 时整行禁用（不隐藏）」；③ 修订后复核：设计稿与事件契约第 13 节及验收清单口径一致，[acceptance.md](acceptance.md) P0.5-04 已勾选并记录复核结论 | 设计稿 `docs/design/modu-ui-handoff/local-diagnostics/README.md`、`index.html`；`docs/design/modu-ui-handoff/settings-module/README.md`；[acceptance.md](acceptance.md) P0.5 节、P1-36；本文件元信息、阶段成果、验收标准、依赖与待确认事项、变更记录 | 已修订并勾选 P0.5-04，P0.5 门禁整体完成；未改业务代码；未 git add/commit/push |
| 2027-01-02 | P3 验收推进中：C4 复验、C5a/C5b 审查、C6 判定 | 需求状态由「开发中」改为「验收中（C6 有条件通过，正式验收待闭环）」；阶段成果 P0/P0.5/P1/P2 按事实回填（P1/P2 实现完成、C5a 两安全阻断修复验证通过、C6 有条件通过）；验收统计以 [acceptance.md](acceptance.md) 为准（P1 33/37、P2 4/11） | 本文件元信息（需求状态）、阶段成果、变更记录；`docs/versions/README.md` 索引 local-diagnostics 行状态列 | 已回填（仅上述两份文档；未运行 flutter、未提交 git）；未决：全量 `flutter test` 与 `git diff --check`、`docs/evidence/local-diagnostics/` 证据档、六端实测与保存对话框、人工核对、逐屏对照复核、P1-33/P2-09 勾选复核 |
| 2027-01-02 | P3 复评终判：有条件通过 | 依据全量分片测试证据档（8/8 分片、332 文件、5676 通过 / 0 失败 / 31 跳过）、review-record.md（P1-37 通过、P2-11 九场景一致无阻断）、C5b 文案补齐与 `git diff --check` 0，复评勾选 P1-30、P1-33、P1-37、P2-08、P2-09、P2-11；统计更新为 P1 36/37、P2 7/11；终判「有条件通过」（不是「已验收」） | 元信息需求状态、阶段成果 P1/P2 行、关联文档（证据链接）、变更记录、索引 local-diagnostics 行、acceptance.md 各条目与文末「最终终判」 | 已回填文档（仅 acceptance.md、本文件、索引；未运行 flutter、未改业务代码、未提交 git）；未闭环：P1-34 提交范围隔离、P2-01 人工核对、P2-04 六端保存对话框、P2-05 真实取消/失败与半截文件、P2-10 主线程/UI 实测；31 条源码声明跳过未执行 |
