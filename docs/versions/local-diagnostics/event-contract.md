# local-diagnostics · 事件契约

> 所属需求：[local-diagnostics](README.md)（P0 契约与设计门禁）。本文件是本地诊断日志的**唯一执行契约**：事件字段、枚举、范围、映射、落盘归属、关联 ID 与平台门禁规则均以此为准；需求文档与验收清单引用本文件，不复制正文。任何实现若需偏离，先改本契约与 [acceptance.md](acceptance.md)。

| 项 | 值 |
| --- | --- |
| 契约版本（`schemaVersion`） | `1` |
| 状态 | 已定稿（P0，2027-01-02 初版；同日按 co-oracle 审查结论修订，见第 15 节） |
| 适用模块 | `apps/reader/lib/core/logging/`（`log_event.dart`、`app_logger.dart`、`log_context.dart`、`log_sanitizer.dart`、`rolling_log_sink.dart`、`log_preferences.dart`、`log_exporter.dart`）、`apps/reader/lib/app/logging_bootstrap.dart`、`global_error_capture.dart` |
| 不包含 | 外部上报、遥测、远端日志；任意自由文本消息（`message` / `extra`） |

## 1. 版本与文件格式

- 每条事件是一行 JSON 对象（JSONL）：UTF-8、无 BOM、行尾 `\n`，行内不含未转义换行；键按字典序稳定序列化，null 值不写键。
- 每行必含公共字段 `schemaVersion`=1、`timestamp`（UTC，ISO-8601 毫秒精度，正则 `^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$`）、`level`、`module`、`code`。
- 序列化后单行 ≤ 4096 字节；超出的事件拒写并计入丢弃统计（不做字段截断去“挤进”一行）。
- 写文件：
  - 普通日志：`<getApplicationSupportDirectory()>/logs/app-<yyyyMMdd-HHmmss>-<NNN>.jsonl`（`<UTC>`=`yyyyMMdd-HHmmss`，`<序号>` 3 位零填充十进制 `001`–`999`）；
  - 异常日志：`<getApplicationSupportDirectory()>/logs/crash/crash-<yyyyMMdd-HHmmss>-<NNN>.jsonl`；
  - 哪些事件写 `crash/` 由 `code` 决定（见 2.5），`level` 不决定目录；
  - 命名匹配仅认 `^app-\d{8}-\d{6}-\d{3}\.jsonl$`（仅 `logs/` 根目录）与 `^crash-\d{8}-\d{6}-\d{3}\.jsonl$`（仅 `logs/crash/`）；清理只处理匹配文件，不跟随符号链接、不递归删除目录。
- 文件序号规则（同秒冲突与跨重启）：
  1. 新建文件前扫描目标目录中与目标 `<yyyyMMdd-HHmmss>` 完全匹配的现存文件，取其中最大 `<NNN>` + 1 作为新序号；无匹配则 `001`；**不覆盖任何已有文件**。
  2. 同一 UTC 秒内（包括进程重启后新实例在同一秒内建文件）序号单调递增、不回退；达到 `999` 时等待到下一个 UTC 秒再创建（不丢事件、不覆盖）。
  3. 序号只在同一 UTC 秒内有意义；不同时间戳即使序号相同也不冲突。已淘汰/已清理且目录中已不存在的同秒序号允许按规则 1 复用；任何时候不得覆盖现存文件。
  4. 数量上限淘汰按创建时间最旧优先（同秒内按序号最小最旧）；按保留期清理按修改时间。
- 限额：单文件 1 MiB；普通日志最多 10 个文件；异常日志最多 3 个文件；保留 7 天（按修改时间）。单写者异步队列上限 512 条，满载舍弃低级别事件并累计丢弃量（可导出观测），异常事件优先并限时 flush。
- 偏好文件：`logs/preferences.json`，经 `AtomicJsonStore` 原子读写，仅含 `{"schemaVersion":1,"diagnosticsEnabled":false}`；缺失或主备均不可用时按 OFF（`false`）；主文件损坏时按既有 `AtomicJsonStore` 行为回退有效 `.bak` 备份（按备份内容校验，可能为 ON）；未知 `schemaVersion`、顶层非对象或 `diagnosticsEnabled` 非布尔时按 OFF；不崩溃、不自动把损坏文件覆盖为 ON；关闭只停新增，不清空已有事件文件。
- 清空：显式清空（核心操作，P1 提供、P2 页面提供入口）只移除本模块命名匹配的事件文件（`logs/` 根 `app-*.jsonl` 与 `logs/crash/` 内 `crash-*.jsonl`），与第 1 节清理边界相同（不跟随符号链接、不递归删目录、不触碰 `preferences.json` 与其它文件）；与关闭开关不同（关闭不清空）。

## 2. 枚举

### 2.1 LogLevel

| 值 | 权重 | 语义 | 落盘/导出规则 |
| --- | --- | --- | --- |
| `debug` | 0 | 调试细节 | **不落盘、不导出、不进诊断包**（正式版最低 `info`；`debug` 仅可在调试输出/测试中使用） |
| `info` | 1 | 正常关键节点 | 落盘/导出最低级别 |
| `warn` | 2 | 可恢复异常或降级 | 可落盘/导出 |
| `error` | 3 | 失败 | 可落盘/导出；队列满载时优先保留 |
| `fatal` | 4 | 致命/未捕获异常 | 可落盘/导出；队列满载最后舍弃；优先并限时 flush。**不决定落盘目录**（目录由 `code` 决定，见 2.5） |

队列满载舍弃顺序：先舍 `info`/`warn`，再舍 `error`，`fatal` 最后；被舍条数计入丢弃统计。

### 2.2 LogModule

`app`、`bootstrap`、`http`、`source`、`parser`、`js`、`performance`（封闭，7 个）。

### 2.3 LogCode

| 事件码 | 固定模块 | 语义 / 触发时机 | 典型级别 | 落盘目录（2.5） |
| --- | --- | --- | --- | --- |
| `APP_STARTED` | `app` | 应用首帧完成（启动成功） | `info` | 普通 `logs/` |
| `BOOT_FAILED` | `bootstrap` | 启动装配失败（与现有「启动失败」错误页同事件） | `error` / `fatal` | `crash/` |
| `HTTP_COMPLETED` | `http` | 一次 HTTP 逻辑请求结束（由 HTTP 统一日志适配） | `info` / `warn` / `error` | 普通 `logs/` |
| `SOURCE_FAILED` | `source` | 书源操作（搜索/发现/详情/目录/正文等）失败（由操作日志适配） | `warn` / `error` | 普通 `logs/` |
| `PARSE_FAILED` | `parser` | 规则/正文解析失败 | `warn` / `error` | 普通 `logs/` |
| `JS_FAILED` | `js` | JS 规则/脚本执行失败 | `warn` / `error` | 普通 `logs/` |
| `UI_STALL` | `performance` | 主线程帧卡顿超过阈值（阈值由实现定义，默认 200 ms；只记录持续时长） | `warn` | 普通 `logs/` |
| `UNHANDLED_ERROR` | `app` | 未捕获异常（由全局异常捕获适配） | `error` / `fatal` | `crash/` |

`LogCode` 为封闭集合（当前 8 个）；新增事件码须升级契约（见第 10 节）。

### 2.4 errorCategory（封闭枚举，19 个）

`timeout`、`dns`、`tls`、`reset`、`before_header`、`refused`、`unreachable`、`interrupted`、`connection`、`http`、`risk`、`parse`、`js`、`capability`、`storage`、`permission`、`cancelled`、`crypto`、`unknown`。

它只描述**错误类别**，禁止携带异常文本、堆栈、URL、主机、路径、书名、书源名等（见第 6 节映射）。

### 2.5 落盘目标（普通 `logs/` 与 `crash/`）

- **按 `code` 归属，不看 `level`**：`UNHANDLED_ERROR`、`BOOT_FAILED` → `crash/crash-<UTC>-<NNN>.jsonl`；其余 6 个事件 → `logs/app-<UTC>-<NNN>.jsonl`。
- 因此 `UNHANDLED_ERROR` 以 `error` 或 `fatal` 级别写入都会进入 `crash/`；`fatal` 只出现在 `UNHANDLED_ERROR`/`BOOT_FAILED` 时也遵循同一归属规则。
- 队列优先级与限时 flush：`UNHANDLED_ERROR`、`BOOT_FAILED` 与 `fatal` 事件优先；具体舍弃顺序按 2.1 权重。

## 3. 字段词典

公共字段（每条必填，不可省略）：

| 字段 | 类型 | 约束 |
| --- | --- | --- |
| `schemaVersion` | 整数 | 当前仅允许 `1` |
| `timestamp` | 字符串 | UTC，`^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$` |
| `level` | 字符串枚举 | `LogLevel`（2.1） |
| `module` | 字符串枚举 | `LogModule`（2.2），且必须等于事件表的固定模块 |
| `code` | 字符串枚举 | `LogCode`（2.3） |

扩展字段（按第 4 节每事件允许表；值非法按第 8 节处理）：

| 字段 | 类型 | 范围 / 格式 | 说明 |
| --- | --- | --- | --- |
| `requestId` | 字符串 | `^r-[0-9a-z]{8,32}$` | 一次 HTTP 逻辑请求的随机标识（只含随机字母数字，不含 URL/主机/用户信息/时间戳）；仅在生成它的进程会话内有效 |
| `taskId` | 字符串 | `^t-[0-9a-z]{8,32}$` 或 `^op-\d{1,9}$` | 一次书源操作/后台任务的标识；`op-<操作号>` 由 `SourceOperationLog` 现有操作号派生（不新增其文本字段），**仅在其所在进程会话内有效**（重启后操作号从 1 重新计数，见第 7 节） |
| `statusCode` | 整数 | `0`，或 `100`–`599` | 仅 `HTTP_COMPLETED`；`0` 表示未收到响应，`null` 不写该键 |
| `upstreamCode` | 字符串枚举 | 第 6.3 节白名单（`E_*` 固定码） | 上游/引擎固定错误码，不承接口令、URL 或文案 |
| `durationMs` | 整数 | `0`–`3600000`（超过截断为 `3600000`） | 毫秒耗时 |
| `retryCount` | 整数 | `1`–`100`（超过截断为 `100`） | 已重试次数；仅在发生重试时写，未重试省略 |
| `errorCategory` | 字符串枚举 | 2.4 的 19 个值之一 | 固定错误类别；无错误时省略 |
| `platform` | 字符串枚举 | `android` / `ios` / `windows` / `macos` / `linux` / `harmonyos` / `unknown` | 六端 + 未知 |
| `appVersion` | 字符串 | `^\d+\.\d+\.\d+\+\d+$`（当前 `1.0.32+33`）；未知时省略 | 版本号 |

**除上述 5 个公共字段与 9 个扩展字段外，不存在任何其它允许写入的键；所有字段都是枚举、有界数值、有格式 ID 或版本号，没有自由文本字段。**

## 4. 每事件允许字段表

`●` 必填、`○` 可选、`—` 不允许。

| 事件码 | 固定 module | 允许 level | requestId | taskId | statusCode | upstreamCode | durationMs | retryCount | errorCategory | platform | appVersion |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| `APP_STARTED` | `app` | `info` | — | — | — | — | ○ | — | — | ○ | ○ |
| `BOOT_FAILED` | `bootstrap` | `error`、`fatal` | — | — | — | — | ○ | — | ● | ○ | ○ |
| `HTTP_COMPLETED` | `http` | `info`、`warn`、`error` | ● | ○ | ● | ○ | ● | ○ | ○ | — | — |
| `SOURCE_FAILED` | `source` | `warn`、`error` | ○ | ● | — | ○ | ○ | ○ | ● | — | — |
| `PARSE_FAILED` | `parser` | `warn`、`error` | ○ | ● | — | ○ | — | — | ● | — | — |
| `JS_FAILED` | `js` | `warn`、`error` | ○ | ● | — | ○ | — | — | ● | — | — |
| `UI_STALL` | `performance` | `warn` | — | — | — | — | ● | — | — | ○ | ○ |
| `UNHANDLED_ERROR` | `app` | `error`、`fatal` | ○ | ○ | — | ○ | — | — | ● | ○ | ○ |

补充规则：

- `HTTP_COMPLETED`：`requestId` 必填（无真实请求就不产生此事件）；`statusCode` 必填（无响应记 `0`）；成功且无重试/错误时可省略 `errorCategory`、`upstreamCode`、`retryCount`；`retryCount` 仅在发生重试时写（值 1–100），未重试省略。
- `SOURCE_FAILED`：`taskId` 必填；`requestId` 仅在该操作由某个 HTTP 请求直接触发时填写；`errorCategory` 必填。
- `BOOT_FAILED`：`errorCategory` 必填（分类失败原因，如 `storage`、`permission`、`unknown`），不写原始异常文本；页面回显固定错误码（取其 `errorCategory` 或固定文案，不显示堆栈）。
- `UNHANDLED_ERROR`：`errorCategory` 必填（无法分类时 `unknown`）；不写原始异常文本与堆栈；`requestId`/`taskId` 仅在异常发生在该上下文内时填写；`level` 与 `errorCategory` 的来源见 6.5/6.6。
- `APP_STARTED`：`durationMs` 可选（启动到首帧耗时），`appVersion`/`platform` 可选；不写其它字段。

## 5. 禁止字段与禁止内容

禁止出现以下键（写入无此入口；任何外部 map 经 `fromJson`/导出读取时整条拒绝，见第 8 节）：

- 任意消息与自由结构：`message`、`msg`、`extra`、`metadata`、`detail`、`fields`、`args`、`data`、`payload`、`params`、`headers`、`requestHeaders`、`responseHeaders`、`requestBody`、`responseBody`、`body`、`cookie`、`cookies`、`authorization`、`token`、`apiKey`、`password`、`secret`。
- 地址与路径：`url`、`uri`、`host`、`hostname`、`origin`、`path`、`filePath`、`query`、`fragment`、`method`。
- 业务与账户：`account`、`userId`、`deviceId`、`bookId`、`bookName`、`bookTitle`、`chapterTitle`、`chapterContent`、`sourceName`、`sourceUrl`、`bookSource`、`content`、`bookSourceUrl`。
- 原始错误：`error`、`errorMessage`、`errorText`、`exception`、`stack`、`stackTrace`、`trace`、`cause`。

禁止内容（无论经何字段或以何形式进入）：

1. URL（含主机、路径、查询、片段、用户信息）与本地路径（`/…`、`C:\…`、`file://…`）；
2. 请求头、Cookie、Bearer、JWT、API Key、账户信息、密码、令牌；
3. 请求/响应正文、书源内容（规则/脚本/书源 JSON）、书名、章节标题与正文；
4. 原始异常文本与堆栈；
5. 以哈希（md5/sha1/sha256 等）、编码、分片、截断拼接等方式变相保留上述内容。

## 6. 数值范围与枚举映射

### 6.1 范围与截断

| 字段 | 合法范围 | 越界处理 |
| --- | --- | --- |
| `durationMs` | 0–3,600,000 | 超过截断到 3,600,000（不拒写）；小于 0 拒写该条 |
| `retryCount` | 1–100 | 大于 100 截断为 100（不拒写）；小于 1 或未重试则省略该键（不写出 0） |
| `statusCode` | 0 或 100–599 | 拒写该条（值非法） |
| `requestId` / `taskId` | 格式见第 3 节，长度 ≤ 64 | 拒写该条 |
| `upstreamCode` | 第 6.3 节白名单，长度 ≤ 32 | 拒写该条 |
| `errorCategory` / `platform` / `level` / `module` / `code` | 第 2 节枚举 | 拒写该条 |
| `appVersion` | `^\d+\.\d+\.\d+\+\d+$` | 拒写该条 |
| `schemaVersion` | 1 | 拒写该条 |

拒写等价于该条事件不落盘、不进导出包，计入丢弃/无效统计，不向业务抛错。任何字段值包含 `***` 或空白/控制字符视为非法格式，拒写。

### 6.2 errorCategory ← 既有固定类别（适配映射）

`SourceOperationLog` 现有中文固定类别（`apps/reader/lib/core/services/source_operation_log.dart:94-154`）→ `errorCategory`：

| 现有固定类别 | errorCategory |
| --- | --- |
| 超时、解析失败(超时) | `timeout` |
| DNS | `dns` |
| TLS | `tls` |
| 重置 | `reset` |
| 响应头前断开 | `before_header` |
| 连接被拒绝 | `refused` |
| 网络不可达 | `unreachable` |
| 接收中断 | `interrupted` |
| 连接失败 | `connection` |
| HTTP 异常、解析失败(网络) | `http` |
| 解析失败(风控) | `risk` |
| 解析失败、解析失败(格式错误)、解析失败(无匹配)、解析失败(规则缺失)、格式错误 | `parse` |
| 解析失败(JS异常) | `js` |
| 解析失败(能力缺失) | `capability` |
| 其他 | `unknown` |

`RuleDiagnosticCode`（`apps/reader/lib/core/contracts/rule_engine.dart:7-74`）→ `errorCategory`（同时保留对应 `upstreamCode`）：

| upstreamCode | errorCategory |
| --- | --- |
| `E_TIMEOUT`、`E_BUDGET_EXCEEDED`、`E_HOST_TIMEOUT`、`E_WEBVIEW_TIMEOUT`、`E_WEBVIEW_BROWSER_TIMEOUT` | `timeout` |
| `E_CANCELLED`、`E_WEBVIEW_BROWSER_CANCELLED` | `cancelled` |
| `E_PERMISSION_DENIED` | `permission` |
| `E_JS_EXCEPTION` | `js` |
| `E_HTTP` | `http` |
| `E_RISK_CONTROL` | `risk` |
| `E_CRYPTO` | `crypto` |
| `E_STORAGE` | `storage` |
| `E_RULE_MISSING`、`E_NO_MATCH` | `parse` |
| `E_CAPABILITY_UNSUPPORTED`、`E_CLASS_UNSUPPORTED`、`E_MEMBER_UNSUPPORTED`、`E_OVERLOAD_NOT_FOUND`、`E_WEBVIEW_UNAVAILABLE`、`E_WEBVIEW_BROWSER_UNAVAILABLE` | `capability` |
| `E_RESOURCE_LIMIT`、`E_WEBVIEW_INVALID_REQUEST`、`E_WEBVIEW_PAYLOAD_TOO_LARGE`、`E_WEBVIEW_RENDER_FAILED`、`E_WEBVIEW_INVALID_RESPONSE` 及无法识别者 | `unknown` |

### 6.3 upstreamCode 白名单（封闭，26 个）

- `RuleDiagnosticCode`（`rule_engine.dart:10-74`，17 个）：`E_CAPABILITY_UNSUPPORTED`、`E_CLASS_UNSUPPORTED`、`E_MEMBER_UNSUPPORTED`、`E_OVERLOAD_NOT_FOUND`、`E_PERMISSION_DENIED`、`E_JS_EXCEPTION`、`E_HTTP`、`E_RISK_CONTROL`、`E_CRYPTO`、`E_STORAGE`、`E_RESOURCE_LIMIT`、`E_TIMEOUT`、`E_BUDGET_EXCEEDED`、`E_HOST_TIMEOUT`、`E_CANCELLED`、`E_RULE_MISSING`、`E_NO_MATCH`。
- `SourceWebViewErrorCode`（`apps/reader/lib/core/contracts/source_web_view.dart:12-38`，9 个）：`E_WEBVIEW_UNAVAILABLE`、`E_WEBVIEW_INVALID_REQUEST`、`E_WEBVIEW_PAYLOAD_TOO_LARGE`、`E_WEBVIEW_TIMEOUT`、`E_WEBVIEW_RENDER_FAILED`、`E_WEBVIEW_INVALID_RESPONSE`、`E_WEBVIEW_BROWSER_CANCELLED`、`E_WEBVIEW_BROWSER_TIMEOUT`、`E_WEBVIEW_BROWSER_UNAVAILABLE`。

不在白名单的码一律不写 `upstreamCode`（`errorCategory` 取 `unknown` 或对应类别）；`platform_diagnostic.dart` 的 snake_case 诊断码不属于本契约白名单，写入须升级 `schemaVersion`。

### 6.4 HTTP 事件的 level 与 errorCategory（固定规则，优先序自上而下）

1. `statusCode == 0`（无响应）→ `level = error`；`errorCategory` 优先按 §6.2 从既有固定类别映射（超时 → `timeout`、DNS → `dns`、TLS → `tls` 等），无映射则 `unknown`；可带白名单内 `upstreamCode`。
2. 有响应且（`statusCode` 为 4xx/5xx，或 `retryCount ≥ 1`）→ `level = warn`；`errorCategory`：204/3xx 以外有响应失败且无更具体类别时记 `http`。
3. 其余（有响应、非 4xx/5xx、无重试）→ `level = info`；省略 `errorCategory` 与 `upstreamCode`。

适配器**不复制** `HttpLogStore` 的 error 文本或 metadata 原值，不得写入原始 error 文本、metadata 原值或请求细节。`level` 与 `errorCategory` 均以本规则为准（示例行 11 节遵守本规则）。

### 6.5 全局异常与启动失败：钩子 → code / level / errorCategory（固定映射）

| 触发来源（钩子/入口） | `code` | `level` | `errorCategory` | 落盘目录 | 备注 |
| --- | --- | --- | --- | --- | --- |
| `runZonedGuarded` onError（启动 Zone 内未捕获异步异常） | `UNHANDLED_ERROR` | `fatal` | §6.6 分类，无法分类 `unknown` | `crash/` | 保留原 onError 语义；去重 |
| `FlutterError.onError`（Framework 错误，含 build/layout/paint 抛错） | `UNHANDLED_ERROR` | `error` | §6.6 分类 | `crash/` | 链式调用原处理（如 `FlutterError.presentError`）；同一错误去重 |
| `PlatformDispatcher.instance.onError`（引擎未捕获异常） | `UNHANDLED_ERROR` | `fatal` | §6.6 分类 | `crash/` | 链式调用原回调并返回原值；去重 |
| `ErrorWidget.builder`（渲染期安全占位） | **不产生事件** | — | — | — | 只渲染固定安全占位文案；该错误已由 `FlutterError.onError` 记录，不重复写事件 |
| `_BootstrapApp._bootstrap` 装配失败（现有启动失败页路径） | `BOOT_FAILED` | `error` | §6.6 分类（多为 `storage`/`permission`/`unknown`） | `crash/` | 页面回显固定错误码；保留清理与重试流程 |
| 首帧成功（启动完成） | `APP_STARTED` | `info` | —（不得写） | 普通 `logs/` | 授权 OFF 不写 |

去重：同一错误经多个钩子上报只产生一条 `UNHANDLED_ERROR`（以错误对象/栈身份去重；`ErrorWidget.builder` 不产生事件）；去重窗口由实现定义且不得跨不同错误误合并。

### 6.6 全局异常与启动失败的 errorCategory 分类规则

按以下优先序判定；**仅依据固定异常类型、结构化错误码或既有固定类别枚举，禁止读取异常 message/堆栈文本做关键词分类，也不得把文本写入事件**：

1. 来源已有既有固定类别（`SourceOperationLog` 固定中文类别或 `RuleDiagnosticCode`/`SourceWebViewErrorCode`）→ 先按 6.2 映射得到 `errorCategory`；有白名单内码时同时写 `upstreamCode`。
2. 否则按异常类型（固定类型名）：
   - `TimeoutException` → `timeout`
   - `TlsException`（含 `HandshakeException`）→ `tls`
   - `HttpException` → `http`
   - `SocketException` → `connection`；仅当结构化 `osError.errorCode` 能按内置错误码表判定为连接拒绝/网络不可达/连接重置时，分别归 `refused`/`unreachable`/`reset`
   - `FormatException` → `parse`
   - `FileSystemException` → `storage`；仅当结构化错误码判定为权限拒绝时 `permission`
   - `StateError`、`ArgumentError`、`TypeError`、`RangeError` 及其他未知类型 → `unknown`
3. 无异常对象、类型不可判定或映射失败 → `unknown`。

## 7. 关联 ID 传递规则

1. **生成**：
   - `requestId`（`r-<随机>`）由 HTTP 日志装饰层（`LoggingSourceHttpClient` 适配点）在每次逻辑请求开始时生成一次；同一逻辑请求的重试与最终 `HTTP_COMPLETED` 复用同一个 `requestId`，重试次数记在 `retryCount`；不同逻辑请求不得复用。
   - `taskId` 由一次书源操作（`SourceOperationLog.run`）或后台任务入口生成：操作号派生 `op-<操作号>`（如 `op-12`），后台任务用随机 `t-<随机>`。操作内所有事件共享该 `taskId`。
2. **会话内有效**：`SourceOperationLog` 的操作号每次应用启动从 1 重新计数（`source_operation_log.dart:174,190-191`），因此 `op-<操作号>` 只在**生成它的进程会话内**有效；重启后的 `op-1` 是另一个任务，不得与上一会话的 `op-1` 关联或比对为同一任务。`requestId`、`t-<随机>` 同样只在会话内有效。所有关联 ID 不持久化、不写回内存日志字段或文本格式（`op-<n>` 只是对既有操作号的派生引用）。
3. **继承与作用域**：子任务以新 `taskId` 建立作用域（不携带父操作的 `requestId`）；`requestId` 只与触发它的 `HTTP_COMPLETED` 及按第 4 节允许该字段的、由该请求直接导致的事件共享；`taskId` 与 `requestId` 可同时出现于同一事件（仅限第 4 节同时允许两者的 `HTTP_COMPLETED`、`SOURCE_FAILED`、`PARSE_FAILED`、`JS_FAILED`）。关联只沿调用链向下传递，晚到的异步回调只能看到自己原来的上下文（与既有 `SourceOperationLog` 的 Zone 隔离一致），不得串到后续操作或其它实例。
4. **禁止**：无真实关联时不写该键，不伪造；不得把 URL、主机、路径、书名、书源名/URL、章节标题、账户、时间戳拼进 ID；ID 只含小写字母数字与 `-`，长度 ≤ 64；日志内部异常不得破坏业务上下文。
5. **传递载体（设计）**：`log_context.dart` 以 Zone 绑定（与 `SourceOperationLog` 同思路）或显式参数向下传递；禁止可变静态全局状态保存当前 ID。HTTP 装饰层、适配器、全局捕获钩子只在对应作用域内读取上下文。

## 8. 写入、导出与读取校验

- **写入前**：只能经强类型工厂构造 `LogEvent`（白名单字段）；不存在可传入未知键/自由文本的入口。公共字段/必填缺失、枚举非法、格式不符 → 整条拒写；越界可截断项（`durationMs`、`retryCount`）截断；不在该事件允许表的字段无法构造。**禁止**任何“任意 `message` / `extra` 透传”的入口。
- **读取（`fromJson`/导出导入）**：严格的封闭校验——出现任何未知/不允许的键、禁止键、缺失必填、非法枚举/格式、`schemaVersion != 1` → 整条拒绝（`LogValidationException`，不含原始值）；不“丢弃未知键后接受”。调用方（导出/统计）捕获拒写并计入无效统计，不向业务抛错。
- **导出前（诊断包）**：对每条待导出事件按同一白名单重建并校验；不合规或 `schemaVersion != 1` 的事件丢弃并计入导出统计 `droppedInvalid`；诊断包顶层只允许：`schemaVersion`、`generatedAt`（UTC，同 timestamp 格式）、`appVersion`、`platform`、`counts`、`events`（白名单事件数组）。
  - `counts` 只含以下五个整数：`events`（诊断包内 `events` 条数）、`droppedQueue`（队列满载舍弃条数）、`droppedPreBootstrap`（首帧前有界缓存溢出舍弃条数，见第 14 节）、`droppedInvalid`（校验/拒写无效条数）、`files`（导出时刻 `logs/` 根与 `logs/crash/` 中本模块命名匹配的现存事件文件总数：普通 + 异常。不含 `preferences.json`、`.bak`、非匹配文件或临时文件；与 `events` 无等量关系）。
  - 导出/保存只在平台门禁允许时可用（第 13 节）。
  - 不打包任何原 `.jsonl` 文件、`preferences.json`、书源/Cookie/草案/令牌或数据库内容。
- **失败语义**：写入/导出/清理任何失败都不向 UI 抛出原始异常；导出失败回显固定错误码（不显示路径/系统错误文本）。

## 9. 脱敏规则（文本兜底）

字段白名单为主；以下规则是 `log_sanitizer` 的独立防线（供外部文本兜底与未来字段扩展，不构成“可写入自由文本”的授权）：

1. 顺序：先 `HttpLogSanitizer.truncateUtf8(text, 上限×4)` 取有界前缀 → `HttpLogSanitizer.redactBody` → `HttpLogSanitizer.sanitizeUrl` → 本模块补充规则（第 2 条）→ 末尾 `HttpLogSanitizer.truncateUtf8(result, 上限)`（与 `http_log_entry.dart:27-38` 的 `_sanitizeError` 同序；上限常量由 `log_sanitizer` 定义并由单测断言输出有界）。
2. 补充识别（命中片段整体替换为 `***`）：URL（`scheme://…`，含用户信息、主机、路径、查询、片段）、本地/文件路径（`/…`、`C:\…`、`file://…`）、URL 用户信息（`user:pass@`）、`Bearer <token>`、JWT（`eyJ…\.eyJ…\….` 三段式）、邮箱、手机号（中国大陆 `1[3-9]\d{9}`）、常见凭据键值（沿用 `HttpLogSanitizer` 的归一化字段名集合）。
3. 统一替换串为 `***`；不做哈希、不保留前缀/后缀片段；不允许以截断后的部分保留敏感内容。
4. **`***` 的验证位置**：当前 `schemaVersion = 1` 的字段集合全部是枚举/有界数值/有格式 ID，合法事件序列化结果不可能包含 `***`。`***` 只应在 `log_sanitizer` 的单测（P1-24）与兜底通道单测中出现；落盘事件与导出 JSON 中若出现 `***`，视为白名单被突破（验收失败）。任何字段值含 `***` 的输入按非法格式拒写。
5. 导出前再按第 8 节与本节校验一次（二次校验）。

## 10. 变更规则

- 当前 `schemaVersion = 1`。新增事件码、枚举值、字段、或改变字段语义/范围/映射均属不兼容变更：必须递增 `schemaVersion`，先更新本契约与 [acceptance.md](acceptance.md)，再改实现；旧版本事件在导出时丢弃并计数。
- 同版本内只允许澄清文字、补充示例与测试；不得悄悄放宽白名单。
- 契约与代码不一致时以实现缺陷处理：先回到契约（或按本节升级契约），不得“以代码为准”绕过白名单。

## 11. 示例（合法行）

```jsonl
{"appVersion":"1.0.32+33","code":"APP_STARTED","durationMs":820,"level":"info","module":"app","platform":"windows","schemaVersion":1,"timestamp":"2027-01-02T08:30:00.000Z"}
{"code":"HTTP_COMPLETED","durationMs":135,"errorCategory":"timeout","level":"error","module":"http","requestId":"r-7k2m9x4q","retryCount":1,"schemaVersion":1,"statusCode":0,"timestamp":"2027-01-02T08:30:12.345Z"}
{"code":"UNHANDLED_ERROR","errorCategory":"unknown","level":"error","module":"app","schemaVersion":1,"timestamp":"2027-01-02T08:31:02.118Z"}
```

（实际序列化键序以字典序为准；上例字段集合与取值必须全部通过第 8 节校验。第 2 行的 `statusCode: 0` 按 6.4 第 1 条取 `level: error`。）

## 12. 禁例（必须被拒写/丢弃）

```json
{"schemaVersion":1,"timestamp":"2027-01-02T08:30:00.000Z","level":"info","module":"http","code":"HTTP_COMPLETED","message":"GET https://user:pass@example.com/book?token=abc 超时","extra":{"url":"https://example.com"}}
```

```json
{"schemaVersion":1,"timestamp":"2027-01-02T08:30:00.000Z","level":"error","module":"app","code":"UNHANDLED_ERROR","errorCategory":"unknown","stackTrace":"#0 main (file:///C:/Users/name/app.dart:12)","exception":"StateError: token=abc"}
```

以上两条中的 `message`、`extra`、`stackTrace`、`exception` 不在任何事件允许字段表内，经强类型构造无入口、经 `fromJson` 整条拒绝；文本若进入兜底通道，按第 9 节整体替换为 `***`，不得产生如上原样落盘内容。

## 13. 平台保存能力与落盘门禁（P0 固化结论，2027-01-02）

依据：`apps/reader/pubspec.lock`（`file_picker: 13.4.1`，含 `android_file_picker: 2.4.1`、`file_picker_darwin: 2.7.1`、`file_picker_linux: 2.1.0`、`windows_file_picker: 2.2.0`；`path_provider: 2.1.7`，含 `path_provider_android: 2.3.2`、`path_provider_foundation: 2.6.1`、`path_provider_linux: 2.2.3`、`path_provider_windows: 2.3.1`）、`apps/reader/macos/Runner/DebugProfile.entitlements:13`、`apps/reader/macos/Runner/Release.entitlements:9`、`apps/reader/lib/core/platform/platform_capabilities.dart:137-148`、`docs/design/platform-adaptation-layer.md`、`docs/platform-matrix.md`。

| 端 | `file_picker` 保存能力（平台声明/实现） | `getApplicationSupportDirectory`（本地日志目录） | `PlatformCapabilities.diagnosticsSave` | 本需求策略（P0 固化） |
| --- | --- | --- | --- | --- |
| Android | 代码支持（`android_file_picker`），运行待验证 | 支持（`path_provider_android`） | `available` | 导出入口可用（读取能力位）；运行未实测前平台矩阵标「待验证」 |
| iOS | 代码支持（`file_picker` 平台声明含 ios；`file_picker_darwin`），运行待验证 | 支持（`path_provider_foundation`） | `available` | 同上 |
| Windows | 代码支持（`windows_file_picker`），运行待验证 | 支持（`path_provider_windows`） | `available` | 同上 |
| Linux | 代码支持（`file_picker_linux`，Dart-only 插件），运行待验证 | 支持（`path_provider_linux`） | `available` | 同上 |
| macOS | 源码支持保存对话框，但沙盒 entitlement 仅 `com.apple.security.files.user-selected.read-only`，**写入被阻断** | 支持（`path_provider_foundation`） | `planned` | **默认禁用导出**（入口置灰并给固定说明，不静默失败）。解禁前置条件（二选一，先改文档/设计再实现）：(a) 把 `DebugProfile.entitlements` 与 `Release.entitlements` 的文件访问改为 `com.apple.security.files.user-selected.read-write` 并在 macOS 实测导出成功后，再将能力位改为 `available`、平台矩阵相应登记；(b) 决定维持只读沙盒，则明确禁用并在平台矩阵登记。未满足前不得开放 macOS 导出 |
| HarmonyOS | **无 ohos 适配**（`file_picker` 与 `path_provider` 平台声明均无 ohos） | 不可用（无 ohos 实现） | `unavailable` | **明确禁用导出；本地诊断落盘同样不启用**（按 OFF 行为运行、不崩溃、不生成文件），待 Flutter-OH 适配后另行评审 |
| unknown | 不可用 | 不可用 | `unavailable` | 禁用导出与本地落盘 |

规则：

- 导出/保存入口的唯一平台门禁是 `PlatformCapabilities.diagnosticsSave`：仅 `available` 允许入口可操作；`planned`/`unavailable` 禁用并给出固定说明（不崩溃、不静默降级）。导出实现不得自行用平台名绕过该能力位。
- 本地日志落盘依赖 `getApplicationSupportDirectory()` 可用；不可用（含 HarmonyOS）时按 OFF 行为运行（不生成事件文件、不崩溃），不得把目录获取失败当作开启落盘。
- 本需求不改动 `PlatformCapabilities` 既有能力位语义；能力位命名、诊断码与 fixture 测试按 `docs/design/platform-adaptation-layer.md` 约定，由对应实现任务登记。
- 六端状态与证据在 `docs/platform-matrix.md` 如实登记（见 [acceptance.md](acceptance.md) P2-07）；未实测端标「待验证」。

## 14. 首帧前捕获与装配时序

1. **钩子入口安装**：`main()` 在 `WidgetsFlutterBinding.ensureInitialized()` 之后、`runApp` 之前经 `global_error_capture.dart` 安装四个钩子（`runZonedGuarded`、`FlutterError.onError`、`PlatformDispatcher.instance.onError`、`ErrorWidget.builder`）；安装只保存/转发回调，**不读磁盘、不启用落盘、不写任何文件**。
2. **落盘首帧后启用**：首帧后由 `logging_bootstrap.dart` 读取 `logs/preferences.json`（`AtomicJsonStore`）再装配落盘器：ON → 启用 sink 并回放早期缓存；OFF → 使用 NoopLogger（清空缓存、不落盘任何事件文件），包括异常也不落盘。
3. **早期有界缓存**：首帧前捕获到的 `UNHANDLED_ERROR`、`BOOT_FAILED` 事件（已校验的强类型 `LogEvent`，无自由文本）进入内存早期缓存，上限 **64 条**、按到达顺序；满时丢弃最旧并累计 **`droppedPreBootstrap`**；只缓存这两类 `code`，其它事件首帧前不缓存。
4. **回放/丢弃**：首帧后授权 ON → 按到达顺序回放写入对应目录（`crash/`）；授权 OFF → 缓存清空、不落盘。首帧前拒写/校验失败事件计入 `droppedInvalid`。
5. 首帧前与首帧后未授权期间均不产生任何事件文件（目录可不存在或为空）；早期缓存与丢弃计数可在导出 `counts` 中观测。

## 15. 契约修订记录

| 日期 | 来源 | 变更 | 受影响章节 |
| --- | --- | --- | --- |
| 2027-01-02 | 首次定稿（P0 契约与设计门禁） | 初始版本 | 全篇 |
| 2027-01-02 | co-oracle 审查（p0-review）阻断项与非阻断项修订 | ① 脱敏口径统一为「白名单封闭字段、无自由文本、合法事件不含 `***`；`***` 只在 sanitizer 单测验证」；② 落盘目标明确按 `code` 归属（`UNHANDLED_ERROR`/`BOOT_FAILED` → `crash/`），新增钩子→code/level/errorCategory 映射表（6.5）与全局异常分类规则（6.6）；③ 新增平台保存能力与落盘门禁（第 13 节：macOS read-only entitlements 阻断与解禁前置、HarmonyOS 禁用、`PlatformCapabilities.diagnosticsSave` 三态）；④ 修正示例行 `statusCode:0` 的 `level` 为 `error` 并明确 6.4 优先序；⑤ `taskId` `op-<n>` 明确为会话内有效（§7.2 取代原「不跨进程/跨会话复用」冲突表述）；⑥ 新增首帧前捕获与装配时序（第 14 节）、早期缓存 64 与 `droppedPreBootstrap`；⑦ 文件序号规则（同秒冲突/跨重启不回退/999 等待）；`counts.files` 语义定义；⑧ 写入/读取校验对齐强类型构造与 `fromJson` 严格拒绝；⑨ sanitizer 顺序补末尾 `truncateUtf8` | 1、2.1、2.3、2.5、3、4、5、6.1、6.4–6.6、7、8、9、11、12、13、14 |
