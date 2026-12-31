# discovery-source-selection：换源分类、目录和图片内容兼容、更新网络中断修复

| 字段 | 内容 |
| --- | --- |
| 需求标识 | discovery-source-selection |
| 需求名称 | 换源分类、目录和图片内容兼容、更新网络中断修复 |
| 绑定功能分支 | fix/discovery-source-selection |
| 目标合并分支 | main |
| 需求状态 | 已合并，1.0.8+9 试用版已发布；真机验收待用户完成 |
| 创建日期 | 2026-12-26 |
| 更新日期 | 2026-12-30 |

## 背景与目标

用户反馈书源切换后的发现分类和阅读内容存在异常：从「看分类」「在此搜书」进入时可能落到别的书源，或仍显示上一个源的书单；部分书源的目录与图片正文规则无法按原样解析；运行时更新遇到网络中断时不会重试，失败后界面还会残留旧进度。

本分支在不改动用户书源原规则的前提下，修复换源分类的定向与状态、目录和图片内容的兼容解析，以及更新网络中断相关的重试与进度清理，并补齐对应回归测试。

## 交付范围

- **换源分类**：发现页按 `sourceKey` 精确进入目标书源（同址异名互不串台）；定向进入只保留目标书源、清空旧结果和筛选，目标超出可视区时自动定位；在途旧请求不得回写；缺少发现分类的目标给出明确提示。添加书源对话框的「看分类」「在此搜书」跟随当前选中的图片源。
- **目录和图片内容兼容**：默认规则引擎在无通用 JS 运行时下支持受限静态子集（`@js:` 常量字符串、按当前页面地址的纯 URL 变换、完整 `<js>` 表达式边界与真实字符串 `result` 语义）；图片源可从原 `@js:` 正文规则静态识别页面内联 JSON 字面量图片数组并输出图片块。
- **书源 JS 宿主桥接（受限）**：在既有 JS 解释器与 cookie 全局桥基础上，新增同步内存 `cache`（`getFromMemory`/`putMemory`/`deleteMemory`，进程内、按 `sourceKey` 分区、超限原子拒绝）、`source` 只读快照（`getKey`/`getVariable`/`bookSourceUrl`/`variable`/`baseUrl`/`sourceKey`/`header`，敏感头过滤）与 `java` 编码白名单（`base64Encode`/`base64Decode`/`encodeURI` 三个单参同步方法）；默认服务内规则 JS 与 header/bodyJs 共享同一内存 cache 与 CookieStore。
- **更新网络中断**：TLS 握手期间连接被切断按既有退避重试（证书校验失败等其它 TLS 错误不重试，不放宽信任链）；首个失败后整批中止，在途 worker 不再发起新请求或回写进度；失败或结束后清理残留进度与下载字节。
- **按平台构建**：GitHub Actions 在 `main` 分支推送时按改动选择 Android APK 和 Windows x64 ZIP。平台专属构建输入只触发对应平台，共享构建输入触发双端，纯文档改动跳过打包。在 `main` 上手动运行时可选择 Android、Windows 或双端。

明确排除：不新增通用 JavaScript 运行时，不开放任意宿主/JVM/异步能力（`java.ajax` 等异步/网络成员、`java.webView`、`source.*` 写回、磁盘/文件 `cache` 均不实现，`replaceCookie`/`setWebCookie` 未实现；未实现成员不静默成功，默认 JS 解释器下返回 `E_JS_EXCEPTION` 诊断或不注入）；不为任何站点或书源写特例，不改书源数据格式；不更新下载入口与发布链接；提交、推送按用户授权执行；发布仍按授权与流程另行执行（当前无安装包，最终验收未完成）。

## 功能与行为

### 换源分类

- 发现页定向进入（如从书源管理或添加书源对话框的「看分类」进入）按 `sourceKey` 在新读到的目录里精确匹配目标书源，同址异名书源互不串台；找不到目标时给出「目标书源没有可用的发现分类」提示，并提供「刷新目录」。
- 定向进入时只展开目标书源并收起其余书源（含同址异名兄弟源），清空旧结果、查询与分类筛选并回到分类视图；同源重复进入保留该源的分类选择。
- 目标书源不在当前可视区时，归位焦点后自动滚动到目标，并确保其分类入口可直接点击（窄屏长目录同样适用）。
- 显式目标切换后旧的在途目录请求作废，迟到结果不得覆盖当前目标的书单；「看分类」从甲切到乙再回甲时，甲的迟到旧结果不覆盖新书单。
- 添加书源对话框：「看分类」只指向当前下拉选中的图片源（未选中或所选不是图片源时不提供，也不回退到首个图片源）；「在此搜书」优先当前选中的图片源，否则退回已保存列表的首个图片源。

### 目录和图片内容兼容

- **目录**：`ruleToc.chapterName` / `chapterUrl` 的 `@js:` 子规则在无通用 JS 运行时时走受限静态子集——常量字符串字面量（可带结尾分号）直接静态求值；「按当前页面地址或当前结果、字面前缀 + 数字捕获、按脚本自身声明的分段重建地址」的纯 URL 变换子集静态求值，未命中时保留源串原值；超出子集时精确报出字段、阶段与 `E_CAPABILITY_UNSUPPORTED` 诊断，不退化为含糊的「目录未匹配到章节」。
- **静态求值边界**：`String(result)` 只接受真实字符串内容，Map/List 等对象不再经 JSON 序列化成文本参与匹配；`<js>...</js>` 必须完整消费整个表达式（前置未消费代码、非空尾随代码或多个 `<js>` 标签报能力不支持）；`StaticPureJs` 支持常量字符串字面量，`\x` / `\u` 转义必须是严格十六进制。
- **图片内容**：图片书源（`bookSourceType == 2`）`ruleContent.content` 的原 `@js:` / `<js>` 脚本若为「按字面量键读取页面内联 JSON 字符串数组并构造 `<img>`」的受限形态，改由受限静态字面量数组提取：只认明确键、按原顺序返回 http(s) 绝对地址条目，不执行 JS、不读脚本变量、不扫描页面其它位置图片；非法条目丢弃并记录诊断，超限报资源限制诊断。不改书源原规则，不引入私有语法或站点常量。
- 提取诊断（丢弃条数、超限、键名非法等）汇入 `ContentResult.diagnostics`，不静默吞掉。

### 更新网络中断

- 元数据请求在 TLS 握手期间连接被切断（`HandshakeException('Connection terminated during handshake')`）属瞬时断连，沿用既有 150ms/400ms 退避与最多 2 次重试；证书校验失败与其它 TLS/握手错误不重试，也不改信任链或自定义 `SecurityContext`。
- 批量解析元数据时，首个失败会把整批标记为 aborted：在途 worker 不再发起新请求（含重试），晚到的成功也不再回写进度或结果。
- 运行时更新失败或结束后清理残留进度（如「核对依赖 33/56」）与下载字节，界面不再把上一次的进度当作当前状态显示。

### 书源 JS 宿主桥（受限）

- 默认装配的 `JsInterpreterEvaluator` 提供既有 `java.log`、`cookie` 三方法（`getCookie`/`setCookie`/`removeCookie`）与本次新增的 `java` 三同步方法（`base64Encode`/`base64Decode`/`encodeURI`，仅单参 String）、`cache` 三内存方法（`getFromMemory`/`putMemory`/`deleteMemory`）和 `source` 只读快照（`getKey`/`getVariable`/`bookSourceUrl`/`variable`/`baseUrl`/`sourceKey`/`header`）。
- `cache` 值限字符串/布尔/有限数字，键长、值长、条目数、分区数与分区总量超限时原子拒绝并上报 `E_RESOURCE_LIMIT`，不驱逐已有分区；`source.header` 只暴露过滤敏感头后的公开请求头，敏感头静默剔除；`source` 无写回成员。
- 未实现的宿主成员（`java.ajax`/`ajaxAll`/`connect`/`get`/`post`/`head` 等异步/网络成员、`java.webView`、`source.*` 写回、磁盘/文件 `cache`）返回 `E_JS_EXCEPTION` 诊断或不提供，不发起网络、不静默成功。
- `encodeURI` 采用 JS encodeURI 语义（空格 `%20`、保留 `+`），与 Java URLEncoder 不同；以上宿主边界均为当前实现策略，非官方文档明文。

## 阶段成果

（以下为各阶段快照，均为阶段结果，不代表最终候选验收）

### 1.0.8+9 发布记录（2026-12-30）

- 本次改动已合并入 `main`，CI run `52738316796` 成功（success），并发布 pre-release `preview-3362b4f`（Release 503836082，「墨读 1.0.8 试用版」）。
- 已核对发布资产：`legado-cross-android.apk` sha256 `9db247a9…`、`legado-cross-windows-x64.zip` sha256 `e8385b15…`、`SHA256SUMS.txt`（sha256 `356890cb…`）均校验一致。
- 本次含自动 await 注入修复：`java.connect(...).getBody()` 与 `java.startBrowserAwait` 的同步写法现在会自动注入 await，解决动态发现源解析失败的问题。
- 已同步 `updates/preview.json`、README 下载入口与 Windows 安装文档；验收标准中未验证项保持未勾选，真机验收与第三个漫画源动态分类仍待完成。

### 1.0.7+8 发布记录（2026-12-30）

- 本次改动已合并入 `main`，CI run `52728924989` 成功（success），并发布 pre-release `preview-903a8de`（Release 503770692，「墨读 1.0.7 试用版」）。
- 已核对发布资产：`legado-cross-android.apk` sha256 `08a5fd67…`、`legado-cross-windows-x64.zip` sha256 `07d90bed…`、`SHA256SUMS.txt`（sha256 `43f56464…`）均校验一致。
- 本次含 JS 运行时扩展：动态 `exploreUrl` 执行（`<js>`/`@js:`/`javascript:`）、`org.jsoup.Jsoup` 最小子集、`java.connect(url).getBody()`、`java.toast`/`longToast`、`java.startBrowserAwait(url, title)`、`ruleExplore` 为空时整条回退 `ruleSearch`。
- 已同步 `updates/preview.json`、README 下载入口与 Windows 安装文档；真机验收与第三个漫画源动态分类仍待完成。

### 2026-12-31 JS 运行时扩展（文档补录）

- 提交链：`6907e49`（发现书单在 `ruleExplore.bookList` 为空时整条回退 `ruleSearch`，与 Legado 一致）→ `f2bcc07`（`java.connect(url)` 响应保留 `url`/`statusCode`/`body`/`headers`/`contentType`/`charset` 属性并补 `getBody()` 等方法；`java.toast`/`longToast` 受控回调或显式启用）→ `50b2599`（`org.jsoup.Jsoup` 最小子集：`parse`/`select`/`selectFirst`/`text`/`attr`/`nextElementSibling`/`hasClass`/`equals`/`size`/`get`，受 `package:html` 选择器限制，HTML 2 MiB 截断、选择结果上限 5000）→ `732ebd7`（动态 `exploreUrl` 支持 `<js>`/`@js:`/`javascript:` 异步执行 JS 并解析分类（JSON 数组或文本行），失败/空回退旧静态 G/B/W 提取）→ `2c4be11`（`java.startBrowserAwait(url, title)`：Android WebView 弹窗验证，用户完成/取消/超时，验证 Cookie 回写共享 `CookieStore`；非 Android 固定返回 `E_CAPABILITY_UNSUPPORTED`）。
- 各提交附带定向测试文件（`explore_rule_fallback_test.dart`、`js_connect_toast_bridge_test.dart`、`js_jsoup_bridge_test.dart`、`explore_async_test.dart`、`js_browser_await_bridge_test.dart`），但本次仅做文档补录，**未运行任何测试、构建或真机验收**，不代表真机和真实站点验收通过。
- 剩余待办：真机验收、第三个漫画源动态分类、`LEGADO_ANDROID_MIGRATION_FROM` 撤下。

- 已核实：分支基点 `c3972a4` 与 `origin/main` 同点（0/0 提交差）；未改动基线 `flutter test --no-pub test/core` 36 个文件 590 条全部通过、0 失败。
- 已核实：换源分类定向回归 33 项通过（发现页 25 项 + 外壳流程 8 项），覆盖迟到请求不覆盖、定向展开与清旧结果、缺分类提示、窄屏长目录定位及添加书源对话框 2 例。
- 已核实：受限静态求值与目录、图片内容相关定向测试通过（`static_url_transform_test.dart` 13/13、核心静态语义 5 个文件合计 90 项、`context-clean` 后 `flutter test --no-pub test/core/engine` 190 项全部通过、`literal_image_array_rule_test.dart` 与 `content_source_blocks_test.dart` 新增用例通过）；`flutter analyze --no-pub` 仅有 2 条与本改动无关的既有 info。
- 已核实：更新网络中断定向测试通过（`android_dsh_upgrade_test.dart` 41 项、`android_dsh_catalog_test.dart` 56 项、2 项公开元数据 smoke 默认跳过、`agent_integration_controller_test.dart` 定向 1 项）；公开元数据联网探针 rc.4 → rc.5 解析 56/56 通过（约 31.6 秒，仅元数据 GET，无凭据、未安装）。
- 历史快照：完整 Flutter 检查当时未在本机最终候选完成，真实网站换源分类的书单与阅读正文联网复验未通过；该快照已被后续候选取代。
- 说明：以上两项为 2026-12-26 收敛前的定向快照，不代表当前候选的线上结果。
- 本次 JS 宿主桥候选（`java` 编码白名单、内存 `cache`、`source` 只读快照）：**最终修复后已运行 `dart analyze lib`（apps/reader，Dart SDK 3.14.4，退出码 0，输出 `No issues found!`）**；**最终修复后未运行 `flutter test`**，真机与真实站点验收未进行。`js_host_cache_test.dart` 12 项、`js_sync_java_bridge_test.dart` 8 项、`js_source_bridge_test.dart` 7 项、`js_host_bridge_integration_test.dart` 11 项、`js_cookie_bridge_test.dart` 11 项均为修复前的历史阶段记录，不代表本次最终修复通过，也不构成全套全绿。

### 2026-12-30 外部 runner 真实站点 UI 流程验收记录

- 本次验收由外部 runner 执行，证据保存在仓库外的 handoff 目录，不在本仓；本仓无代码改动。
- 真实站点 discover 流程 index 95（编号 096）六项闭环 `detailVisible → tocVisible → readTapped → contentVisible → chapterTapped → chapterContentVisible` 全部为 true。
- 切章复验：`chapterTitleChanged`、`chapterContentChanged`、`chapterSwitched` 全部为 true；正文长度 248 → 277。
- `flowCompleted=true`，`readingStatus=verified`。
- 证据：`live/log-ui/history/096-20261230T100301019.json`（仓库外），sha256 前缀 `1fc29333…`。
- 搜索流程（同候选 096，`UI_RUN_FLOW=search`）：index 95（编号 096）六项闭环也全部为 true；切章 `chapterTitleChanged`、`chapterContentChanged`、`chapterSwitched` 全为 true，正文长度 248 → 277；`flowCompleted=true`、`readingStatus=verified`、`tocState=ok`。
- 搜索流程 UI 阶段：`search → detail → directory → logSheet → tocExpand → reader → content → chapter`；7 次请求全部完成。
- 搜索流程证据：`live/log-ui/history/096-20261230T110959403.json`（仓库外），sha256 前缀 `1fc29333…`。
- 候选 192（index 191）换关键词「我的」仍为 `search/noResult`，不重试。
- 外部 runner 测试侧修复 `log_ui_test.dart` 目录行 finder（排除头部 IconButton、点击非当前章），新 SHA 前缀 `898a2d2d…`，属外部 runner 目录，不在本仓。
- 本次未在本仓重跑 `flutter test` 或静态分析；其他验收项仍未完成。

### 1.0.6+7 发布记录（2026-12-30）

- 本次改动已合并入 `main`，CI run `52686976157` 成功（success），并发布 pre-release `preview-6f1b942`（Release 503522642，「墨读 1.0.6 试用版」）。
- 已核对发布资产：`legado-cross-android.apk` sha256 `397455f3…`、`legado-cross-windows-x64.zip` sha256 `b2b99852…`、`SHA256SUMS.txt`（sha256 `f7aced63…`）均校验一致。
- 已同步 `updates/preview.json`、README 下载入口与 Windows 安装文档；真机验收待用户完成。

### 1.0.4+5 本地验收记录

- Flutter 静态分析通过。全量测试覆盖 158 个套件，2817 项通过、8 项跳过、0 项失败。
- 生产无头阅读组件完成小说联网抽验。73 个候选中取得 36 本，目录两页分别取得 18 章和 0 章。保留已取得的 18 章，将目录标记为不完整且不做持久缓存。正文抽验取得 300 个有效字符，并翻到第 2 页。
- 生产无头阅读组件完成两个漫画源的联网抽验，分别有 45/45 张和 3/3 张图片进入阅读视口。第三个漫画源的动态分类依赖外部脚本，尚未验收。
- GitHub Actions PR run `52016474822` 已通过：静态检查与全量 Flutter 测试、Android/Windows/Linux/macOS/iOS 调试构建均成功；PR 场景按条件跳过 release 附件和正式签名，未发布，也未进行真机验收。

## 验收标准

- [ ] 发现页和添加书源对话框的「看分类」「在此搜书」按 `sourceKey` 精确对应所选书源，同址异名不串台；定向进入只展开目标书源并清空旧结果；旧请求迟到不覆盖当前结果。
- [ ] 窄屏长目录定向到屏外目标时自动滚到目标且分类入口可直接点击；无可用发现分类的目标给出明确提示，不显示上一个源的书单。
- [ ] 目录 `@js:` 的受限静态子集（常量字符串、纯 URL 变换）可解析章节；超出子集给出字段级 `E_CAPABILITY_UNSUPPORTED` 诊断；`String(result)` 仅真实字符串，`<js>` 必须完整消费。
- [ ] 图片源原 `@js:` 正文规则可静态提取页面内联 JSON 字面量图片数组并生成图片块（只认 http(s)、只认该键、不执行 JS），非法或超限条目有诊断。
- [ ] 元数据请求 TLS 握手被切断按既有退避重试，证书校验失败等不重试；首个失败后不再发新请求或回写进度；失败后无残留进度与下载字节。
- [x] `1.0.4+5` 历史候选（修复前快照）通过 Flutter 静态分析与全量测试，详见上方本地验收记录；该结果不代表本次最终修复，最终修复后未重新运行 `flutter test`，仅运行 `dart analyze lib`（退出码 0）。
- [ ] 默认装配的 JS 解释器提供受限同步 `java` 编码白名单、内存 `cache` 与 `source` 只读快照，未实现宿主成员有明确诊断；最终修复后未运行 `flutter test`（`dart analyze lib` 退出码 0），待验收。
- [ ] 完成真实站点的换源分类与阅读链路复验，补验第三个漫画源的动态分类，完成候选真机验收。真实站点 discover/search 流程六项闭环与切章复验已通过；第三个漫画源动态分类与真机验收仍待验。
- [ ] JS 运行时扩展：`ruleExplore.bookList` 为空时整条回退 `ruleSearch`；动态 `exploreUrl` 异步执行 `<js>`/`@js:`/`javascript:` 并解析分类（JSON 数组或文本行），失败/空回退旧静态 G/B/W 提取；`java.connect(url).getBody()`、`java.toast`/`longToast`、`org.jsoup.Jsoup` 最小子集、`java.startBrowserAwait(url, title)`（Android WebView 验证，非 Android 固定不支持）按记录行为可用；未运行测试与真机验证。
- [x] 在 `main` 上实跑按改动与手动选择的 release 打包，核对实际 Android APK、Windows x64 ZIP 产物；PR 基础构建已由 run `52016474822` 验证。证据：CI run `52686976157` success，APK sha256 `397455f3…`、Windows ZIP sha256 `b2b99852…` 与发布资产核对一致。
- [x] 提交前确认改动不含真实书源、用户附件、样本内容与抓取数据；历史候选的提交与推送已完成，本次修复随本次提交推送，发布仍按授权与发布流程另行执行。

## 依赖与待确认事项

- 第三个漫画源的动态分类依赖外部脚本，相关链路待补验。小说目录抽验仅取得第一页的 18 章，已按不完整目录处理。
- `1.0.6+7` 试用版已发布 `preview-6f1b942`，`updates/preview.json`、下载入口与发布链接已同步；仍待：真机验收（用户自做）、第三个漫画源动态分类、`LEGADO_ANDROID_MIGRATION_FROM` 撤下（待 workflow 权限）。
- 发布按 [app-self-update 发布与维护说明](../app-self-update/README.md) 的每版试用版检查项，验收后由有权执行者处理。

## 关联文档

- [版本与功能分支规范](../README.md)
- [需求文档模板](../_template.md)
- [Git 工作流规范](../../standards/git-workflow.md)
- [app-self-update 发布与维护说明](../app-self-update/README.md)

## 变更记录

| 日期 | 来源或原因 | 原要求与新要求的差异 | 受影响范围 | 处理结果 |
| --- | --- | --- | --- | --- |
| 2026-12-26 | 用户授权修复后提交推送发版（不带测试书源），要求补齐该修复分支的绑定需求文档与版本号 | 原无该分支绑定的需求文档 → 新建唯一绑定主文档；应用版本 `1.0.3+4` → 按常规修复版递增 `1.0.4+5` | 本文档、`docs/versions/README.md` 需求索引、`apps/reader/pubspec.yaml` | 新建本文件并登记索引；只改 `pubspec.yaml` 的 `version`；未改 lock 与其它代码，未更新下载入口，未提交、未推送、未发布 |
| 2026-12-27 | 补录候选验收及按平台构建要求 | 从定向验证补录全量 Flutter 和生产无头联网抽验结果，新增 `main` 按改动和手动选择打包的要求 | [本地验收记录](#1045-本地验收记录)、验收标准、[需求索引](../README.md#需求索引) | 已记录本地验证结果，第三个漫画源、远端打包、正式签名及真机验收仍待完成 |
| 2026-12-27 | 提交前文档一致性修正 | 将「不新增通用 JavaScript 支持」明确为不开放任意宿主/JVM/异步能力，补录受限同步 `cache` 内存、`source` 只读快照、`java` 编码白名单与既有 `cookie` 桥的交付范围；标明最终修复后未运行测试，历史通过记录不作为本次通过证据 | 交付范围、功能与行为、阶段成果、验收标准 | 已同步文档；未改生产/测试/版本文件，未提交、未联网、未运行测试 |
| 2026-12-29 | 提交前同步真实验证事实 | 将「最终修复后未运行测试或静态分析」更新为真实结果：apps/reader `dart analyze lib` 退出码 0（`No issues found!`）；仍**未运行 `flutter test`**，真机与真实站点验收未完成，相关验收项保持未勾选 | 阶段成果、验收标准、更新日期 | 已同步文档并随本次提交纳入；未改代码与版本号，未发版 |
| 2026-12-30 | 补录外部 runner 真实站点 discover 流程验收结果与测试侧目录行 finder 修复 | 从「真实站点验收未完成」更新为记录 096 六项闭环、切章复验、正文长度 248→277 与 `readingStatus=verified`；本仓无代码/版本号改动；外部证据与 runner 修复不在本仓；真机、release、正式签名、第三个漫画源动态分类与搜索流程仍待验 | 阶段成果、验收标准、更新日期 | 已同步文档并随本次提交纳入；未改代码与版本号，未发版 |
| 2026-12-30 | 补录外部 runner 真实站点 search 流程验收结果 | 记录 096 以 `UI_RUN_FLOW=search` 完成六项闭环与切章复验，候选 192（index 191）换关键词仍 `search/noResult`（不重试）；本仓无代码/版本号改动 | 阶段成果、更新日期 | 已同步文档并随本次提交纳入；未改代码与版本号，未发版 |
| 2026-12-30 | 1.0.6+7 试用版发布后同步发布信息与下载入口 | 需求状态由「开发中」更新为已合并并发布 `1.0.6+7` pre-release `preview-6f1b942`；补录 CI run `52686976157` success 与三项发布资产 sha256 核对；将 main 实跑 release 打包验收项改为已勾选并注证据；真实站点 discover/search 流程六项闭环与切章复验已通过，第三个漫画源动态分类与真机验收仍待验 | 需求状态、阶段成果、验收标准、变更记录、更新日期 | 已同步文档并纳入本次提交；未改代码与版本号；真机验收待用户完成 |
| 2026-12-31 | 补录 JS 运行时扩展（提交 6907e49、f2bcc07、50b2599、732ebd7、2c4be11）能力与验收记录 | 阶段成果新增 2026-12-31 条目（ruleExplore 回退、动态 exploreUrl 异步 JS、java.connect().getBody()、toast/longToast、org.jsoup.Jsoup 子集、startBrowserAwait）；验收标准新增未勾选项；依赖与待确认事项不变（真机、第三个漫画源仍待验）；未改代码/版本/pubspec | 阶段成果、验收标准、变更记录、更新日期 | 已同步文档并纳入本次提交；未改代码与版本号；仅静态文档补录，未运行测试/构建/真机验收，不声称真机验收通过 |
| 2026-12-30 | 1.0.7+8 试用版发布后同步发布信息与下载入口 | 需求状态由「已合并，1.0.6+7 试用版已发布」更新为已合并并发布 `1.0.7+8` pre-release `preview-903a8de`；补录 CI run `52728924989` success 与三项发布资产 sha256 核对；记录本次发布含 JS 运行时扩展（动态 exploreUrl 执行、`org.jsoup.Jsoup` 子集、`java.connect(url).getBody()`、toast/longToast、`startBrowserAwait`、`ruleExplore` 回退 `ruleSearch`）；真实站点 discover/search 流程六项闭环与切章复验已通过，第三个漫画源动态分类与真机验收仍待验 | 需求状态、阶段成果、验收标准、变更记录、更新日期 | 已同步文档并纳入本次提交；未改代码与版本号；真机验收待用户完成 |
| 2026-12-30 | 1.0.8+9 试用版发布后同步发布信息与下载入口 | 需求状态由「已合并，1.0.7+8 试用版已发布」更新为已合并并发布 `1.0.8+9` pre-release `preview-3362b4f`；补录 CI run `52738316796` success 与三项发布资产 sha256 核对；记录本次含自动 await 注入修复（`java.connect(...).getBody()` 与 `java.startBrowserAwait` 同步写法自动注入 await）；验收未验证项保持不勾，真机验收待用户完成 | 需求状态、阶段成果、变更记录 | 已同步文档并纳入本次提交；未改代码与版本号；真机验收待用户完成 |
