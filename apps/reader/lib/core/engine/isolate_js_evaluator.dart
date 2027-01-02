/// 在独立 worker isolate 内执行 JS 规则的 [JsExecutionEvaluator] 实现（方案 C）。
///
/// 契约（当前实现策略）：
/// - 公开语义与 `JsInterpreterEvaluator` 对齐：同一份构造依赖、同样的
///   [JsExecutionEvaluator] 接口、同样的失败诊断码（`deadlineExceeded` →
///   `E_TIMEOUT`，其余停止原因 → `E_CANCELLED`，普通 JS 异常 →
///   `E_JS_EXCEPTION`，固定脱敏文案）。差异只在执行位置：JS 解释器、宿主桥
///   与影子存储都在 worker isolate 内，主 isolate 只做 RPC 转发与回放。
/// - 懒启动 worker（首次求值才 `Isolate.spawn`），`onError` / `onExit` 都被
///   监听：worker 崩溃或退出会结算当前求值为失败并标记重建。
/// - 串行队列：同一时刻只允许一个在途 `eval`；排队期间的等待也受本次
///   `JsExecutionContext` 预算约束。
/// - 每次求值：检查 execution → 计算剩余预算 → 构造 [JsEvalRequest]（上下文
///   子集、宿主快照、能力开关）→ 发 `eval` → 处理 worker 的 `rpc` →
///   等 `done` → 回放 `partitions` → 返回 [JsEvaluationResult]。
/// - 取消/超时：监听 `execution.stopped`，到期先发 `cancel`，宽限
///   [cancelGrace] 后 `Isolate.kill(immediate)`，丢弃迟到消息并标记重建；
///   本次求值按停止原因返回对应诊断。
/// - 宿主能力缺失时不降级为无校验实现：对应依赖为 null 时能力布尔为 false，
///   worker 内不注入该宿主桥（与 `JsInterpreterEvaluator` 的注入表一致）。
/// - 回放（`partitions` 由 worker 在 `done` 中回传**分区差量**
///   [JsPartitionDelta]，主 isolate 校验后按差量应用）：
///   - 差量只含本次求值真正改写（`set`）与删除（`delete`）的键，绝不整体
///     覆盖分区：求值/排队期间主侧在同一分区的新写入不会被旧快照回滚，
///     磁盘缓存也不会删除主侧新增的键；
///   - 规则临时变量 → 逐键 `bind(sourceKey).put`，删除键按主侧当前快照移除
///     后 [JsRuleVariables.replaceSource]；
///   - 内存缓存 → 经 `bridgeFor` 的 `putMemory` / `deleteMemory` 逐键应用；
///   - 磁盘缓存 → 经 `bridgeFor` 的 `put` / `delete` 应用，写入携带**剩余
///     TTL**（[JsDiskCacheEntry.ttlMs]），已打开时等待 `flush`；
///   - 书源变量 → 差量里出现该分区即表示本次求值写过，
///     [JsSourceVariableStore.write] + `flush`；
///   - 回放被拒绝（容量/类型）或落盘失败都不静默：转成脱敏诊断附在结果里
///     （`E_RESOURCE_LIMIT` / `E_STORAGE` / `E_JS_EXCEPTION`），但不回滚
///     worker 结果；
///   - Cookie 写不经过回放：worker 在写入时立刻发无回复 RPC（同一端口上的
///     消息先于 `done` 到达），由主 isolate 直接应用到真实 [CookieStore]。
/// - 主 isolate 对 worker 的 RPC 做二次校验：非当前求值/已取消求值的 RPC
///   一律丢弃（有 `rpcId` 的回 `rpcError`）；HTTP RPC 允许公网跨源，但目标
///   必须是静态公网主机，并拒绝传入 `proxy` / `dnsIp` / `dnsIps`。
/// - 宿主桥新参数（P2）的透传：
///   - 数据类（`jsLocalDirectories` / `readBookConfig` / `themeConfig` /
///     `themeMode` / `deviceId`）随 [`JsWorkerContext`] 请求快照进入 worker，
///     由 worker 内求值器重建只读配置桥与文件 / 解压桥（worker 与主 isolate
///     共享文件系统，文件操作不逐次 RPC；白名单根目录由能力位 `localFiles`
///     与快照共同决定）；
///   - 回调类（`onCopyText` / `onStartBrowserDp` / `refreshHost` /
///     `onReGetBook` / `onRefreshTocUrl`）由对应能力位声明，worker 侧经无回复
///     RPC 通知本侧执行；本侧再做二次校验（`copyText` 文本长度、
///     `startBrowserDp` 的 http(s) url 与标题长度、刷新目标名白名单），不合法
///     一律丢弃，回调异常不改写求值结果；
///   - `fontLayer` 仅作构造签名对齐：三个字体层方法都是同步返回值，跨 isolate
///     无法同步等待主 isolate 结果，worker 内字体桥保持关闭态（成员存在，
///     调用按 `E_CAPABILITY_UNSUPPORTED` 拒绝），不伪造字体名。
/// - 已知限制（M5 前）：worker 内的影子存储读到的只是本次求值前的主 isolate
///   快照；`java.ajax` 等在 worker 内进行期间，主 isolate 侧由 HTTP 客户端写入
///   的 Cookie 不会回灌 worker 镜像。
library;

import 'dart:async';
import 'dart:isolate';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../contracts/rule_engine.dart';
import '../contracts/source_http_client.dart';
import '../contracts/source_web_view.dart';
import '../parser/browser_await_target.dart';
import '../persistence/file_cookie_store.dart';
import 'in_memory_cookie_store.dart';
import 'in_memory_js_host_cache.dart';
import 'isolate_js_worker.dart';
import 'js_book_variable_store.dart';
import 'js_disk_cache.dart';
import 'js_evaluator.dart';
import 'js_execution_context.dart';
import 'js_execution_evaluator.dart';
import 'js_font_bridge.dart';
import 'js_http_bridge.dart';
import 'js_readori_bridge.dart'
    show maxJsCopyTextLength, maxJsStartBrowserTitleLength;
import 'js_refresh_bridge.dart';
import 'js_rule_variables.dart';
import 'js_source_login_store.dart';
import 'js_source_variable_store.dart';
import 'js_worker_protocol.dart';

class IsolateJsEvaluator implements JsExecutionEvaluator {
  IsolateJsEvaluator({
    this.cookieStore,
    this.jsHostCache,
    this.diskCache,
    this.variableStore,
    this.loginStore,
    this.bookVariableStore,
    this.ruleVariables,
    this.httpClient,
    this.webView,
    this.browserAwaitHost,
    this.browserUiHost,
    this.sourceFormToast,
    this.onToast,
    this.enableToast = false,
    this.enableJsoup = false,
    this.jsLocalDirectories = const <String>[],
    this.fontLayer,
    this.readBookConfig,
    this.themeConfig,
    this.themeMode,
    this.deviceId = '',
    this.onCopyText,
    this.onStartBrowserDp,
    this.refreshHost,
    this.onReGetBook,
    this.onRefreshTocUrl,
  });

  /// `cookie.*` 桥使用的 Cookie 存储（主 isolate 的真实存储）。
  final CookieStore? cookieStore;

  /// `cache.*` 内存桥使用的缓存。
  final InMemoryJsHostCache? jsHostCache;

  /// `cache.*` 磁盘桥使用的缓存。
  final JsDiskCache? diskCache;

  /// `source.setVariable` 写回使用的书源变量存储。
  final JsSourceVariableStore? variableStore;

  /// `source` 登录态写回使用的书源登录态存储（主 isolate 的真实存储）。
  final JsSourceLoginStore? loginStore;

  /// `book.putVariable` 写回使用的书级变量持久存储（主 isolate 的真实存储）。
  ///
  /// 为 null 时 worker 内 `book.putVariable` 只改本次求值的内存映射，不写回
  /// 主机；注入时按 `RuleContext.bookKey` 分区播种影子存储并回放差量。
  final JsBookVariableStore? bookVariableStore;

  /// `java.get` / `java.put` 使用的规则临时变量表。
  final JsRuleVariables? ruleVariables;

  /// 异步 HTTP 宿主（`java.ajax` / `java.connect` 等）使用的书源 HTTP 客户端。
  final SourceHttpClient? httpClient;

  /// `java.webView` 使用的 WebView 适配器。
  final SourceWebView? webView;

  /// `java.startBrowserAwait` 使用的浏览器人机验证宿主。
  ///
  /// 优先于 [webView] 自带的验证能力：统一宿主（如 `AppRuntime` 装配的
  /// InAppWebView 宿主）在这里注入时，即使未注入 [webView] 或 [webView] 不
  /// 实现 [SourceBrowserAwaitHost]，`java.startBrowserAwait` 也经
  /// [openBrowserAwait] 走该宿主；为 null 时回退 [webView]。该宿主同时
  /// 决定 worker 的 `browserAwait` 能力位（见 [_config]）。
  final SourceBrowserAwaitHost? browserAwaitHost;

  /// `java.showBrowser` / `java.openUrl` / `java.openVideoPlayer` 使用的
  /// 浏览器界面类宿主（主 isolate 的真实宿主）。
  final SourceBrowserUiHost? browserUiHost;

  /// 表单本地求值会话的受限 `java.toast` 消息回调。
  final void Function(String message)? sourceFormToast;

  /// 通用 `java.toast` / `java.longToast` 消息回调。
  final void Function(String message, {bool? long})? onToast;

  /// 未提供 [onToast] 时是否仍注入 no-op toast 桥。
  final bool enableToast;

  /// 是否注入 `org.jsoup.Jsoup` 桥。
  final bool enableJsoup;

  /// 本地文件 / 解压桥的白名单根目录（原样随请求快照传到 worker）。
  ///
  /// 默认空：文件 / 解压桥保持关闭态。非空时 worker 内求值器以同一组根目录
  /// 做受限路径沙盒校验（worker 与主 isolate 共享文件系统，不逐次 RPC）。
  final List<String> jsLocalDirectories;

  /// 阅读器字体层。
  ///
  /// **worker 模式限制**：`JsFontLayer` 的三个方法都是同步返回值，跨 isolate
  /// 无法同步等待主 isolate 结果，因此这里只作构造签名对齐，worker 内字体桥
  /// 仍为关闭态（成员存在，调用按 `E_CAPABILITY_UNSUPPORTED` 拒绝）。需要
  /// 真实字体层时用 [JsInterpreterEvaluator] 的 inProcess 路径。
  final JsFontLayer? fontLayer;

  /// `java.getReadBookConfig(Map)` 的只读投影快照（随请求快照传到 worker）。
  final Map<String, Object?>? readBookConfig;

  /// `java.getThemeConfig(Map)` 的只读投影快照（同 [readBookConfig]）。
  final Map<String, Object?>? themeConfig;

  /// `java.getThemeMode()` 的返回值快照；null 表示未提供。
  final Object? themeMode;

  /// `java.deviceID()` 的返回文本；默认空串（不伪造设备标识）。
  final String deviceId;

  /// `java.copyText(text)` 的宿主回调（主 isolate 执行）。
  ///
  /// 传入 worker 的能力位 `copyText` 决定 worker 是否注入该回调；worker 侧
  /// 经无回复 RPC 通知本侧执行，返回值与诊断口径与 inProcess 一致。
  final void Function(String text)? onCopyText;

  /// `java.startBrowserDp(url[, title])` 的宿主回调（主 isolate 执行，语义同
  /// [onCopyText]）。
  final void Function(String url, String? title)? onStartBrowserDp;

  /// `java.refreshBookInfo` / `refreshToc` / `refreshContent` /
  /// `refreshBookUrl` 的宿主刷新回调（主 isolate 执行）。
  final JsRefreshHost? refreshHost;

  /// `java.reGetBook()` 的宿主回调（主 isolate 执行）。
  final void Function()? onReGetBook;

  /// `java.refreshTocUrl()` 的宿主回调（主 isolate 执行）。
  final void Function()? onRefreshTocUrl;

  /// 取消后等待 worker 自行结束的宽限；超过即 `Isolate.kill(immediate)`。
  static const Duration cancelGrace = Duration(milliseconds: 100);

  final JsExecutionScope _scope = JsExecutionScope();
  final Map<JsExecutionContext, int> _active = <JsExecutionContext, int>{};

  /// 串行队列尾：同一时刻只允许一个在途求值。
  Future<void> _serial = Future<void>.value();

  Isolate? _worker;
  ReceivePort? _messagePort;
  ReceivePort? _errorPort;
  ReceivePort? _exitPort;
  SendPort? _workerPort;
  Completer<void>? _ready;
  int _nextEvalId = 1;
  int _workerGeneration = 0;
  _EvalChannel? _current;
  bool _closed = false;

  @override
  JsExecutionContext beginExecution({
    Duration budget = const Duration(seconds: 30),
  }) => _scope.begin(budget: budget);

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    // 先封闭 scope 并停止活跃上下文，再结束 worker 与端口。
    _scope.close();
    for (final execution in _active.keys.toList(growable: false)) {
      execution.cancel(JsStopReason.scopeClosed);
    }
    final current = _current;
    _current = null;
    _sendShutdown();
    _killWorker();
    // 在途求值的等待者由 stopped 事件结算，这里补一个终态避免串行队列悬挂。
    current?.complete(const _EvalFailed());
  }

  @override
  Future<JsEvaluationResult> evaluate(
    String script, {
    Object? content,
    required RuleContext context,
    bool asTemplate = false,
  }) async {
    JsExecutionContext? execution;
    try {
      execution = beginExecution();
      return await evaluateWithExecution(
        script,
        content: content,
        context: context,
        execution: execution,
        asTemplate: asTemplate,
      );
    } on JsExecutionStopped catch (error) {
      return _failure(
        const <String>[],
        Stopwatch()..start(),
        diagnosticCode: _diagnosticCodeForStopped(error),
      );
    } finally {
      execution?.dispose();
    }
  }

  @override
  Future<JsEvaluationResult> evaluateWithExecution(
    String script, {
    Object? content,
    required RuleContext context,
    required JsExecutionContext execution,
    bool asTemplate = false,
  }) async {
    final stopwatch = Stopwatch()..start();
    try {
      if (_closed) {
        throw const JsExecutionStopped(JsStopReason.scopeClosed);
      }
      execution.checkActive();
      _active.update(execution, (count) => count + 1, ifAbsent: () => 1);
      try {
        return await execution.guard(
          () => _evaluate(
            script,
            content: content,
            context: context,
            execution: execution,
            stopwatch: stopwatch,
            asTemplate: asTemplate,
          ),
        );
      } finally {
        final count = _active[execution] ?? 1;
        if (count <= 1) {
          _active.remove(execution);
        } else {
          _active[execution] = count - 1;
        }
      }
    } catch (error) {
      return _failure(
        const <String>[],
        stopwatch,
        diagnosticCode: _diagnosticCodeForStopped(error),
      );
    }
  }

  // -------------------------------------------------------------- 求值主流程

  Future<JsEvaluationResult> _evaluate(
    String script, {
    Object? content,
    required RuleContext context,
    required JsExecutionContext execution,
    required Stopwatch stopwatch,
    bool asTemplate = false,
  }) async {
    execution.checkActive();
    final request = _buildRequest(
      script,
      content: content,
      context: context,
      execution: execution,
      asTemplate: asTemplate,
    );
    final outcome = await _serialized(() => _runOnWorker(request, execution));
    switch (outcome) {
      case _EvalCompleted(:final result, :final partitions):
        final replayDiagnostics = await _replayPartitions(
          partitions,
          context,
          execution,
        );
        return JsEvaluationResult(
          values: result.values,
          logs: result.logs,
          diagnostics: <JsDiagnostic>[
            ...result.diagnostics,
            ...replayDiagnostics,
          ],
        );
      case _EvalStopped(:final reason):
        return _failure(
          const <String>[],
          stopwatch,
          diagnosticCode: _codeForStopReason(reason),
        );
      case _EvalFailed(:final code):
        // worker 侧的固定失败码（busy / protocol / worker / seed）尽力保留到
        // 诊断的 errorType，便于定位失败环节（仍不含脚本/URL 原文）。
        return _failure(const <String>[], stopwatch, errorType: code);
    }
  }

  /// 把 [action] 追加到串行队列尾；前一任务失败不阻断后续任务。
  Future<T> _serialized<T>(Future<T> Function() action) {
    final result = _serial.then((_) => action());
    _serial = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  JsEvalRequest _buildRequest(
    String script, {
    Object? content,
    required RuleContext context,
    required JsExecutionContext execution,
    bool asTemplate = false,
  }) {
    // 分区键统一 trim：seed（请求快照）与回放、worker 影子都使用同一个
    // trim 后的键，避免同一书源因空白差异落成两个分区。
    final sourceKey = context.sourceKey?.trim() ?? '';
    final remainingMs = execution.remaining.inMilliseconds;
    final contentIsString = content is String;
    return JsEvalRequest(
      evalId: 'js-eval-${_nextEvalId++}',
      script: script,
      asTemplate: asTemplate,
      // 规则内容：字符串走 contentText，其余类型（含 null）走 contentData。
      contentText: contentIsString ? content : null,
      contentData: contentIsString ? null : content,
      context: JsWorkerContext(
        baseUrl: context.baseUrl,
        sourceKey: sourceKey.isEmpty ? null : sourceKey,
        sourceUrl: context.sourceUrl,
        sourceVariable: context.sourceVariable,
        bookKey: context.bookKey,
        bookVariable: context.bookVariable,
        sourceName: context.sourceName,
        sourceLoginUrl: context.sourceLoginUrl,
        sourceLoginHeader: context.sourceLoginHeader,
        sourceLoginInfo: context.sourceLoginInfo,
        // 书源内联库必须随请求传到 worker：worker 内求值器只在 jsLib 非空
        // 时注入库函数，缺失会让依赖 jsLib 的规则（如字数格式化 towan）JS 失败。
        jsLib: context.jsLib,
        sourceHeaders: context.sourceHeaders,
        sourceEnabledCookieJar: context.sourceEnabledCookieJar,
        book: _normalizedDataMap(context.book),
        chapter: _normalizedDataMap(context.chapter),
        // 搜索关键词 / 页码等规则变量（`key` / `page`）随请求传到 worker，
        // worker 内求值器从 `RuleContext.variables` 同名键注入 JS 全局。
        variables: context.variables,
        // Legado 正文 / 目录隐式全局（`title` / `src` / `nextChapterUrl` /
        // `chapters`）同样随请求传给 worker，缺少时 worker 按空值注入。
        title: context.title,
        src: context.src,
        nextChapterUrl: context.nextChapterUrl,
        chapters: context.chapters,
        // Legado 分析上下文全局（`rssArticle` / `fromBookInfo` / `paraIndex` /
        // `paraData`）同样随请求传给 worker，缺少时 worker 按缺省值注入。
        rssArticle: context.rssArticle,
        fromBookInfo: context.fromBookInfo,
        paraIndex: context.paraIndex,
        paraData: context.paraData,
        // 宿主桥只读投影与白名单根目录同样随请求快照传到 worker：worker 内
        // 求值器按同一份快照重建文件 / 归档桥与只读配置桥，不回读主 isolate
        // 设置或存储。
        jsLocalDirectories: jsLocalDirectories,
        readBookConfig: readBookConfig,
        themeConfig: themeConfig,
        themeMode: themeMode,
        deviceId: deviceId,
      ),
      // 剩余预算不足 1ms 时给最小正值：让 worker 侧的 execution 立即到期，
      // 由主 isolate 的 execution 判定真正的超时/取消。
      budgetMs: remainingMs <= 0 ? 1 : remainingMs,
      options: JsWorkerOptions(
        enableToast: enableToast,
        enableJsoup: enableJsoup,
      ),
      snapshots: JsWorkerSnapshots(
        ruleVariables: ruleVariables?.snapshotFor(sourceKey),
        hostCache: jsHostCache?.snapshotFor(sourceKey),
        cookies: _cookieSnapshot(),
      ),
      capabilities: _capabilities(),
    );
  }

  JsHostCapabilities _capabilities() => JsHostCapabilities(
    cookieStore: cookieStore != null,
    hostCache: jsHostCache != null,
    diskCache: diskCache != null,
    ruleVariables: ruleVariables != null,
    variableStore: variableStore != null,
    loginStore: loginStore != null,
    bookVariableStore: bookVariableStore != null,
    httpClient: httpClient != null,
    webView: webView != null,
    webViewLoad: webView is SourceWebViewUrlLoader,
    browserUi: browserUiHost != null,
    sourceFormToast: sourceFormToast != null,
    localFiles: jsLocalDirectories.isNotEmpty,
    copyText: onCopyText != null,
    startBrowserDp: onStartBrowserDp != null,
    refreshHost: refreshHost != null,
    reGetBook: onReGetBook != null,
    refreshTocUrl: onRefreshTocUrl != null,
  );

  JsWorkerConfig _config() => JsWorkerConfig(
    options: JsWorkerOptions(
      enableToast: enableToast,
      enableJsoup: enableJsoup,
    ),
    capabilities: _capabilities(),
    toast: onToast != null || enableToast,
    formToast: sourceFormToast != null,
    browserAwait: _browserAwaitHost != null,
    variableMaxLength: variableStore?.maxVariableLength,
    variableMaxSources: variableStore?.maxSources,
    bookVariableMaxLength: bookVariableStore?.maxVariableLength,
    bookVariableMaxBooks: bookVariableStore?.maxBooks,
  );

  /// 浏览器人机验证宿主：优先统一宿主 [browserAwaitHost]，未注入时回退
  /// [webView]（若其实现 [SourceBrowserAwaitHost]）。
  ///
  /// worker 的 `browserAwait` 能力位按「是否接入宿主」声明（与原先
  /// `webView is SourceBrowserAwaitHost` 的接入语义一致）；平台是否真正支持
  /// 在每次验证 RPC 时按宿主的 `supportsBrowserAwait` 实时判定，不支持时回
  /// `browserUnavailable`，worker 侧映射为固定的 `E_CAPABILITY_UNSUPPORTED`。
  /// 这样统一宿主的 `supportsBrowserAwait`（依赖 Navigator 是否就绪）不受
  /// worker 启动时机的固化影响。
  SourceBrowserAwaitHost? get _browserAwaitHost {
    final host = browserAwaitHost;
    if (host != null) return host;
    final adapter = webView;
    return adapter is SourceBrowserAwaitHost
        ? adapter as SourceBrowserAwaitHost
        : null;
  }

  /// Cookie 快照：支持快照的存储（`FileCookieStore` / `InMemoryCookieStore`）
  /// 都把当前记录播进 worker 镜像；其它实现返回 null，worker 侧按空镜像
  /// 启动（读不到旧 Cookie，写入仍经 RPC 落到真实存储）。
  List<StoredCookie>? _cookieSnapshot() {
    final store = cookieStore;
    if (store is PersistableCookieStore) return store.snapshot();
    if (store is InMemoryCookieStore) return store.snapshot();
    return null;
  }

  Map<String, Object?>? _normalizedDataMap(Map<String, dynamic>? value) {
    if (value == null) return null;
    final normalized = normalizeJsWorkerData(value);
    if (normalized is! Map) return null;
    return jsWorkerMessageMap(normalized);
  }

  /// 主 isolate 当前源分区的磁盘缓存快照（播种 worker 影子用）。
  ///
  /// 每条带**剩余 TTL 毫秒**（null 表示不过期），避免 worker 影子把带过期的
  /// 条目当成永不过期。
  Map<String, Object?> _diskSeedFor(String? sourceKey) {
    final disk = diskCache;
    if (disk == null) return const <String, Object?>{};
    final entries = <String, JsDiskCacheEntry>{};
    disk.ttlSnapshotFor(sourceKey).forEach((key, entry) {
      entries[key] = JsDiskCacheEntry(
        value: entry.value,
        ttlMs: entry.remainingTtlMs,
      );
    });
    return encodeJsDiskCacheEntries(entries);
  }

  /// 主 isolate 已存在的书源变量覆盖值；无覆盖时返回 null（worker 侧不播种，
  /// 回放据此区分「清除覆盖」与「未写入」）。
  String? _sourceVariableSeed(String? sourceKey, String? initialVariable) {
    final store = variableStore;
    // 分区键统一 trim：worker 侧与回放路径都用 trim 后的键，避免同一书源
    // 因空白差异落成两个分区。
    final key = sourceKey?.trim() ?? '';
    if (store == null || key.isEmpty) return null;
    if (!store.hasOverride(key)) return null;
    return store.variableFor(key, initialSourceVariable: initialVariable);
  }

  /// 主 isolate 当前书的变量覆盖分区（无覆盖时返回 null；worker 侧不播种，
  /// 回放据此区分「无覆盖」与「变量全部删除」）。
  Map<String, Object?>? _bookVariableSeed(String? bookKey) {
    final store = bookVariableStore;
    final key = bookKey?.trim() ?? '';
    if (store == null || key.isEmpty) return null;
    if (!store.hasBook(key)) return null;
    final values = store.variablesFor(key);
    if (values == null) return null;
    return <String, Object?>{
      for (final entry in values.entries) entry.key: entry.value,
    };
  }

  /// 主 isolate 已存在的登录请求头覆盖值；无覆盖时返回 null（worker 侧不
  /// 播种，回放据此区分「清除覆盖」与「未写入」）。
  String? _sourceLoginHeaderSeed(String? sourceKey, String? initialHeader) {
    final store = loginStore;
    final key = sourceKey?.trim() ?? '';
    if (store == null || key.isEmpty) return null;
    if (!store.hasLoginHeaderOverride(key)) return null;
    return store.getLoginHeader(key, initialLoginHeader: initialHeader);
  }

  /// 主 isolate 已存在的登录信息覆盖值；无覆盖时返回 null。
  String? _sourceLoginInfoSeed(String? sourceKey, String? initialInfo) {
    final store = loginStore;
    final key = sourceKey?.trim() ?? '';
    if (store == null || key.isEmpty) return null;
    if (!store.hasLoginInfoOverride(key)) return null;
    return store.getLoginInfo(key, initialLoginInfo: initialInfo);
  }

  // ------------------------------------------------------------- worker 生命周期

  Future<_EvalOutcome> _runOnWorker(
    JsEvalRequest request,
    JsExecutionContext execution,
  ) async {
    execution.checkActive();
    await _ensureWorker(execution);
    execution.checkActive();
    final channel = _EvalChannel(
      evalId: request.evalId,
      execution: execution,
      generation: _workerGeneration,
      sourceUrl: request.context.sourceUrl,
    );
    _current = channel;
    unawaited(
      execution.stopped.then((reason) => _abortActive(channel, reason)),
    );
    final port = _workerPort;
    if (port == null) {
      if (identical(_current, channel)) _current = null;
      return const _EvalFailed();
    }
    try {
      port.send(<String, Object?>{
        'type': jsWorkerMsgEval,
        'evalId': request.evalId,
        'request': request.encode(),
        'diskCache': _diskSeedFor(request.context.sourceKey),
        'sourceVariable': _sourceVariableSeed(
          request.context.sourceKey,
          request.context.sourceVariable,
        ),
        'bookVariable': _bookVariableSeed(request.context.bookKey),
        'sourceLoginHeader': _sourceLoginHeaderSeed(
          request.context.sourceKey,
          request.context.sourceLoginHeader,
        ),
        'sourceLoginInfo': _sourceLoginInfoSeed(
          request.context.sourceKey,
          request.context.sourceLoginInfo,
        ),
      });
    } catch (_) {
      if (identical(_current, channel)) _current = null;
      return const _EvalFailed();
    }
    final outcome = await channel.done;
    if (identical(_current, channel)) _current = null;
    return outcome;
  }

  Future<void> _ensureWorker(JsExecutionContext execution) async {
    if (_worker != null && _workerPort != null) return;
    // 残留的旧 worker 或端口先清掉，避免新 worker 与旧端口并存。
    _killWorker();
    // 每次重建 worker 换一代代号：旧 worker 迟到的 onError / onExit 不得
    // 误杀新 worker 或新求值。
    final generation = ++_workerGeneration;
    final messagePort = ReceivePort('legado_js_evaluator');
    final errorPort = ReceivePort('legado_js_evaluator_error');
    final exitPort = ReceivePort('legado_js_evaluator_exit');
    final ready = Completer<void>();
    _messagePort = messagePort;
    _workerPort = null; // 等 worker 在 `ready` 中回传它自己的接收端口
    _errorPort = errorPort;
    _exitPort = exitPort;
    _ready = ready;
    messagePort.listen((Object? raw) => _onWorkerMessage(messagePort, raw));
    errorPort.listen(
      (Object? raw) => _onWorkerError(errorPort, generation, raw),
    );
    exitPort.listen((Object? raw) => _onWorkerExit(exitPort, generation, raw));
    try {
      _worker = await Isolate.spawn<List<Object?>>(
        jsWorkerEntryPoint,
        <Object?>[messagePort.sendPort, _config().encode()],
        debugName: 'legado_js_worker',
        onError: errorPort.sendPort,
        onExit: exitPort.sendPort,
        errorsAreFatal: false,
      );
    } catch (_) {
      _killWorker();
      rethrow;
    }
    // 等 `ready`（其中带 worker 接收端口）；execution 到期时立即醒来，避免
    // worker 未就绪时取消/超时永远挂住。
    await Future.any<void>(<Future<void>>[
      ready.future,
      execution.stopped.then<void>((_) {}),
    ]);
    if (_workerPort == null) _killWorker();
    execution.checkActive();
    if (_workerPort == null) {
      throw StateError('js worker unavailable');
    }
  }

  void _sendShutdown() {
    final port = _workerPort;
    if (port == null) return;
    try {
      port.send(<String, Object?>{'type': jsWorkerMsgShutdown});
    } catch (_) {
      // 端口已失效：忽略，后续直接 kill。
    }
  }

  void _sendCancel(String evalId) {
    final port = _workerPort;
    if (port == null) return;
    try {
      port.send(<String, Object?>{'type': jsWorkerMsgCancel, 'evalId': evalId});
    } catch (_) {
      // 同上：worker 已不可用时无需通知。
    }
  }

  /// 结束 worker 并关闭全部端口；幂等。调用方负责结算在途求值。
  void _killWorker() {
    final isolate = _worker;
    _worker = null;
    // 先唤醒等待 `ready` 的调用方，避免半成品 worker 让求值挂死。
    final ready = _ready;
    if (ready != null && !ready.isCompleted) ready.complete();
    if (isolate != null) {
      try {
        isolate.kill(priority: Isolate.immediate);
      } catch (_) {
        // 已退出的 isolate 再 kill 会抛：忽略。
      }
    }
    _closePorts();
  }

  void _closePorts() {
    _messagePort?.close();
    _messagePort = null;
    _errorPort?.close();
    _errorPort = null;
    _exitPort?.close();
    _exitPort = null;
    _workerPort = null;
    _ready = null;
  }

  /// 取消/超时：先发 `cancel`，宽限 [cancelGrace] 后杀 worker 并结算失败。
  void _abortActive(_EvalChannel channel, JsStopReason reason) {
    if (channel.finished || channel.abortScheduled) return;
    if (!identical(_current, channel)) return;
    channel.abortScheduled = true;
    _sendCancel(channel.evalId);
    channel.abortTimer = Timer(cancelGrace, () {
      if (channel.finished) return;
      _killWorker();
      channel.complete(_EvalStopped(reason));
    });
  }

  // ------------------------------------------------------------ worker 消息处理

  void _onWorkerMessage(ReceivePort source, Object? raw) {
    if (!identical(source, _messagePort)) return;
    if (raw is! Map) return;
    final message = jsWorkerMessageMap(raw);
    switch (message['type']) {
      case jsWorkerMsgReady:
        final port = message['port'];
        if (port is SendPort) _workerPort = port;
        final ready = _ready;
        if (ready != null && !ready.isCompleted) ready.complete();
      case jsWorkerMsgRpc:
        _handleWorkerRpc(message);
      case jsWorkerMsgDone:
        _handleWorkerDone(message);
      default:
        break;
    }
  }

  void _handleWorkerDone(Map<String, Object?> message) {
    final current = _current;
    if (current == null) return;
    if (message['evalId'] != current.evalId) return; // 迟到/未知求值：丢弃
    if (message['ok'] != true) {
      // 只透传已知固定失败码（busy / protocol / worker / seed）：未知或畸形
      // 一律归为 `worker`，绝不把任意文本写进诊断。
      current.complete(_EvalFailed(_workerFailureCode(message['error'])));
      return;
    }
    final resultRaw = message['result'];
    if (resultRaw is! Map) {
      // `ok` 却缺合法结果体：按协议失败记录固定码，便于定位而非并入 worker 码。
      current.complete(const _EvalFailed('protocol'));
      return;
    }
    try {
      final result = JsEvalResult.fromMap(jsWorkerMessageMap(resultRaw));
      final partitionsRaw = message['partitions'];
      final partitions = partitionsRaw is Map
          ? jsWorkerMessageMap(partitionsRaw)
          : const <String, Object?>{};
      current.complete(_EvalCompleted(result, partitions));
    } on JsWorkerProtocolException {
      current.complete(const _EvalFailed('protocol'));
    }
  }

  /// worker 回传的固定失败码白名单（不含脚本 / URL 原文）。
  static const Set<String> _workerFailureCodes = <String>{
    'busy',
    'protocol',
    'worker',
    'seed',
  };

  /// 规范化 worker 的失败码：不在白名单内的一律归为 `worker`。
  static String _workerFailureCode(Object? raw) =>
      raw is String && _workerFailureCodes.contains(raw) ? raw : 'worker';

  void _onWorkerError(ReceivePort source, int generation, Object? raw) {
    if (!identical(source, _errorPort)) return;
    // 旧一代 worker 的迟到错误：不得误杀当前 worker 与当前求值。
    if (generation != _workerGeneration) return;
    // worker 内未捕获错误：结算属于本代 worker 的当前求值为失败并重建。
    final current = _current;
    _killWorker();
    if (current != null && current.generation == generation) {
      current.complete(const _EvalFailed('worker'));
    }
  }

  void _onWorkerExit(ReceivePort source, int generation, Object? raw) {
    if (!identical(source, _exitPort)) return;
    if (generation != _workerGeneration) return;
    final current = _current;
    _killWorker();
    if (current != null && current.generation == generation) {
      current.complete(const _EvalFailed('worker'));
    }
  }

  // ---------------------------------------------------------------- RPC 转发

  void _handleWorkerRpc(Map<String, Object?> message) {
    final method = message['method'];
    final payloadRaw = message['payload'];
    final payload = payloadRaw is Map
        ? jsWorkerMessageMap(payloadRaw)
        : const <String, Object?>{};
    final rpcIdRaw = message['rpcId'];
    final rpcId = rpcIdRaw is int ? rpcIdRaw : null;
    final evalId = message['evalId'];
    // 只服务当前仍在进行的求值：非当前求值、已取消或已结算求值的 RPC 一律
    // 丢弃（有 rpcId 的回 rpcError，让 worker 侧的等待立即失败而不是挂住）。
    if (!_isActiveEval(evalId)) {
      if (rpcId != null) {
        _sendRpcError(rpcId, const <String, Object?>{'kind': 'stale'});
      }
      return;
    }
    switch (method) {
      case jsWorkerRpcHttp:
        _replyAsync(
          rpcId,
          _handleHttpRpc(payload, _current?.sourceUrl),
          evalId,
        );
      case jsWorkerRpcWebView:
        _replyAsync(rpcId, _handleWebViewRpc(payload), evalId);
      case jsWorkerRpcWebViewLoad:
        _replyAsync(
          rpcId,
          _handleWebViewLoadRpc(payload, _current?.sourceUrl),
          evalId,
        );
      case jsWorkerRpcBrowserAwait:
        _replyAsync(rpcId, _handleBrowserAwaitRpc(payload), evalId);
      case jsWorkerRpcBrowserUi:
        _replyAsync(
          rpcId,
          _handleBrowserUiRpc(payload, _current?.sourceUrl),
          evalId,
        );
      case jsWorkerRpcCookieWrite:
        _applyCookieWrite(payload, evalId);
      case jsWorkerRpcCookieReplace:
        _applyCookieReplace(payload, evalId);
      case jsWorkerRpcCookieClear:
        _applyCookieClear(payload, evalId);
      case jsWorkerRpcToast:
        _applyToast(payload, evalId);
      case jsWorkerRpcCopyText:
        _applyCopyTextRpc(payload, evalId);
      case jsWorkerRpcStartBrowserDp:
        _applyStartBrowserDpRpc(payload, evalId);
      case jsWorkerRpcRefresh:
        _applyRefreshRpc(payload, evalId);
      case jsWorkerRpcRefreshCallback:
        _applyRefreshCallbackRpc(payload, evalId);
      default:
        if (rpcId != null) _sendRpcError(rpcId, const <String, Object?>{});
    }
  }

  /// 是否仍是与 [evalId] 匹配、且尚未结算/停止的当前求值。
  bool _isActiveEval(Object? evalId) {
    if (_closed) return false;
    final current = _current;
    if (current == null || current.finished) return false;
    if (evalId is! String || evalId != current.evalId) return false;
    return current.execution.isActive;
  }

  /// 异步 RPC：完成后回复；失败只回脱敏描述（类别 + 可选固定错误码）。
  void _replyAsync(int? rpcId, Future<Object?> work, Object? evalId) {
    work.then(
      (value) {
        if (rpcId == null) return;
        // 求值已结束/已取消：迟到结果不再回传。
        if (!_isActiveEval(evalId)) return;
        final port = _workerPort;
        if (port == null) return;
        try {
          port.send(<String, Object?>{
            'type': jsWorkerMsgRpcResult,
            'rpcId': rpcId,
            'value': value,
          });
        } catch (_) {
          // worker 已结束：丢弃结果。
        }
      },
      onError: (Object error, StackTrace stack) {
        if (rpcId == null) return;
        if (!_isActiveEval(evalId)) return;
        _sendRpcError(rpcId, _rpcErrorDescriptor(error));
      },
    );
  }

  void _sendRpcError(int rpcId, Map<String, Object?> descriptor) {
    final port = _workerPort;
    if (port == null) return;
    try {
      port.send(<String, Object?>{
        'type': jsWorkerMsgRpcError,
        'rpcId': rpcId,
        ...descriptor,
      });
    } catch (_) {
      // worker 已结束：丢弃失败通知。
    }
  }

  /// 失败描述只含类别与固定错误码，不含 URL、Cookie 或异常原文。
  static Map<String, Object?> _rpcErrorDescriptor(Object error) {
    if (error is TimeoutException) {
      return const <String, Object?>{'kind': 'timeout'};
    }
    if (error is SourceWebViewException) {
      return <String, Object?>{'kind': 'webview', 'code': error.code};
    }
    return const <String, Object?>{'kind': 'other'};
  }

  /// 仅供测试：直接驱动 [_handleHttpRpc] 的主侧二次校验。
  ///
  /// 生产路径由 [_handleWorkerRpc] 在 `_isActiveEval` 判定通过后调用；畸形
  /// payload（`proxy` / `dnsIp` / `dnsIps`、私网/本机目标）在该路径上正常
  /// 不可达，测试用它精确覆盖这些校验分支。
  @visibleForTesting
  Future<Object?> debugHandleHttpRpc(
    Map<String, Object?> payload, {
    required String? originSourceUrl,
  }) => _handleHttpRpc(payload, originSourceUrl);

  /// 主侧 HTTP RPC 二次校验并发起请求。
  ///
  /// 除 worker 侧 `JsHttpBridge` 的校验外，主 isolate 再复验一次：目标必须与
  /// 本次求值的书源同源或为公网跨源（公网跨源允许），且通过静态公网主机
  /// 校验（私网/本机仍拒）；同时拒绝 RPC 传入的 `proxy` / `dnsIp` /
  /// `dnsIps`（禁止绕过出口约束或指定解析目的地）。
  Future<Object?> _handleHttpRpc(
    Map<String, Object?> payload,
    String? originSourceUrl,
  ) async {
    final client = httpClient;
    if (client == null) throw StateError('http unavailable');
    final request = decodeSourceRequest(payload);
    if (request.proxy != null ||
        request.dnsIp != null ||
        request.dnsIps != null) {
      throw const _RpcRejectedException();
    }
    _validateRpcHttpTarget(request.url, originSourceUrl);
    final response = await client.send(request);
    return encodeSourceResponse(response);
  }

  /// 复验 HTTP RPC 的目标 URL：与 worker 侧用同一套 [JsHttpBridge] 规则
  /// （公网跨源允许 + 静态公网主机，私网/本机拒绝），书源 `sourceUrl` 仅作
  /// 书源上下文基准。
  void _validateRpcHttpTarget(String url, String? originSourceUrl) {
    final client = httpClient;
    if (client == null) throw const _RpcRejectedException();
    final raw = (originSourceUrl ?? '').trim();
    if (raw.isEmpty) throw const _RpcRejectedException();
    final baseUri = Uri.tryParse(raw);
    if (baseUri == null) throw const _RpcRejectedException();
    final JsHttpBridge bridge;
    try {
      bridge = JsHttpBridge.forClient(
        client: client,
        baseUri: baseUri,
        sourceKey: '',
      );
    } on JsHttpBridgeException {
      throw const _RpcRejectedException();
    } catch (_) {
      throw const _RpcRejectedException();
    }
    try {
      bridge.resolve(url);
    } on JsHttpBridgeException {
      throw const _RpcRejectedException();
    } finally {
      bridge.close();
    }
  }

  Future<Object?> _handleWebViewRpc(Map<String, Object?> payload) async {
    final adapter = webView;
    if (adapter == null) {
      throw const SourceWebViewException(
        SourceWebViewErrorCode.capabilityUnavailable,
        'worker rpc',
      );
    }
    final timeoutMs = payload['timeoutMs'];
    final result = await adapter.render(
      SourceWebViewRequest(
        html: payload['html'] is String ? payload['html']! as String : '',
        baseUrl: payload['baseUrl'] is String
            ? payload['baseUrl']! as String
            : '',
        script: payload['script'] is String
            ? payload['script']! as String
            : null,
        timeout: Duration(
          milliseconds: timeoutMs is int
              ? timeoutMs
              : SourceWebViewLimits.defaultTimeout.inMilliseconds,
        ),
      ),
    );
    return <String, Object?>{'html': result.html, 'result': result.result};
  }

  Future<Object?> _handleBrowserAwaitRpc(Map<String, Object?> payload) async {
    final host = _browserAwaitHost;
    if (host == null || !host.supportsBrowserAwait) {
      throw const SourceWebViewException(
        SourceWebViewErrorCode.browserUnavailable,
        'worker rpc',
      );
    }
    final timeoutMs = payload['timeoutMs'];
    final result = await host.openBrowserAwait(
      SourceBrowserAwaitRequest(
        url: payload['url'] is String ? payload['url']! as String : '',
        title: payload['title'] is String ? payload['title']! as String : '',
        timeout: Duration(
          milliseconds: timeoutMs is int
              ? timeoutMs
              : SourceWebViewLimits.defaultTimeout.inMilliseconds,
        ),
      ),
    );
    return <String, Object?>{'cookieHeader': result.cookieHeader};
  }

  /// 主侧 WebView 联网加载 RPC：复验同源目标后转发给实现
  /// [SourceWebViewUrlLoader] 的适配器。
  Future<Object?> _handleWebViewLoadRpc(
    Map<String, Object?> payload,
    String? originSourceUrl,
  ) async {
    final adapter = webView;
    final loader = adapter is SourceWebViewUrlLoader
        ? adapter as SourceWebViewUrlLoader
        : null;
    if (loader == null || !loader.supportsUrlLoad) {
      throw const SourceWebViewException(
        SourceWebViewErrorCode.capabilityUnavailable,
        'worker rpc',
      );
    }
    final urlRaw = payload['url'];
    if (urlRaw is! String) {
      throw const SourceWebViewException(
        SourceWebViewErrorCode.invalidRequest,
        'worker rpc',
      );
    }
    final target = _validateRpcSameOriginUrl(urlRaw, originSourceUrl);
    final timeoutMs = payload['timeoutMs'];
    final cacheFirst = payload['cacheFirst'];
    final result = await loader.loadUrl(
      SourceWebViewLoadRequest(
        url: target.toString(),
        script: payload['script'] is String
            ? payload['script']! as String
            : null,
        cacheFirst: cacheFirst is bool ? cacheFirst : true,
        timeout: Duration(
          milliseconds: timeoutMs is int
              ? timeoutMs
              : SourceWebViewLimits.defaultTimeout.inMilliseconds,
        ),
      ),
    );
    return <String, Object?>{
      'html': result.html,
      'overrideUrl': result.overrideUrl,
      'result': result.result,
    };
  }

  /// 主侧浏览器界面类 RPC：复验目标地址后转发给 [SourceBrowserUiHost]。
  Future<Object?> _handleBrowserUiRpc(
    Map<String, Object?> payload,
    String? originSourceUrl,
  ) async {
    final host = browserUiHost;
    if (host == null || !host.supportsBrowserUi) {
      throw const SourceWebViewException(
        SourceWebViewErrorCode.capabilityUnavailable,
        'worker rpc',
      );
    }
    final actionRaw = payload['action'];
    final urlRaw = payload['url'];
    if (actionRaw is! String || urlRaw is! String) {
      throw const SourceWebViewException(
        SourceWebViewErrorCode.invalidRequest,
        'worker rpc',
      );
    }
    final titleRaw = payload['title'];
    final title = titleRaw is String ? titleRaw : '';
    final SourceBrowserUiAction action;
    switch (actionRaw) {
      case 'showBrowser':
        action = SourceBrowserUiAction.showBrowser;
      case 'openUrl':
        action = SourceBrowserUiAction.openUrl;
      case 'openVideoPlayer':
        action = SourceBrowserUiAction.openVideoPlayer;
      default:
        throw const SourceWebViewException(
          SourceWebViewErrorCode.invalidRequest,
          'worker rpc',
        );
    }
    final target = _validateRpcUiUrl(action, urlRaw, originSourceUrl);
    final request = SourceBrowserUiRequest(
      action: action,
      url: target.toString(),
      title: title,
    );
    switch (action) {
      case SourceBrowserUiAction.showBrowser:
        await host.showBrowser(request);
        break;
      case SourceBrowserUiAction.openUrl:
        await host.openUrl(request);
        break;
      case SourceBrowserUiAction.openVideoPlayer:
        await host.openVideoPlayer(request);
        break;
    }
    return null;
  }

  /// 复验同源目标地址：与书源来源同 scheme / host / 端口，禁止 userinfo。
  Uri _validateRpcSameOriginUrl(String raw, String? originSourceUrl) {
    final base = Uri.tryParse((originSourceUrl ?? '').trim());
    if (base == null) throw const _RpcRejectedException();
    final target = resolveBrowserAwaitUrl(raw: raw, sourceUri: base);
    if (target == null) throw const _RpcRejectedException();
    return target;
  }

  /// 复验浏览器界面类目标地址：`showBrowser` 要求同源，`openUrl` /
  /// `openVideoPlayer` 允许跨源但必须是公网 http(s) 地址。
  Uri _validateRpcUiUrl(
    SourceBrowserUiAction action,
    String raw,
    String? originSourceUrl,
  ) {
    final text = raw.trim();
    if (text.isEmpty) throw const _RpcRejectedException();
    final parsed = Uri.tryParse(text);
    if (parsed == null || parsed.userInfo.isNotEmpty) {
      throw const _RpcRejectedException();
    }
    if (action == SourceBrowserUiAction.showBrowser) {
      return _validateRpcSameOriginUrl(text, originSourceUrl);
    }
    if (!parsed.hasScheme || !isPublicBrowserAwaitHost(parsed)) {
      throw const _RpcRejectedException();
    }
    return parsed;
  }

  /// Cookie 写（同步应用：同一端口上先于 `done` 到达，且不改写 worker 结果）。
  void _applyCookieWrite(Map<String, Object?> payload, Object? evalId) {
    // 非当前求值/已取消求值发来的写入一律丢弃。
    if (!_isActiveEval(evalId)) return;
    final store = cookieStore;
    if (store == null) return;
    final url = payload['url'];
    final headers = payload['headers'];
    if (url is! String || headers is! List) return;
    final lines = <String>[];
    for (final item in headers) {
      if (item is String) lines.add(item);
    }
    if (lines.isEmpty) return;
    try {
      store.saveFromResponse(url, lines);
    } catch (_) {
      // 宿主存储异常不改写求值结果。
    }
  }

  void _applyCookieClear(Map<String, Object?> payload, Object? evalId) {
    if (!_isActiveEval(evalId)) return;
    final store = cookieStore;
    if (store == null) return;
    final url = payload['url'];
    if (url is! String) return;
    try {
      store.clear(url);
    } catch (_) {
      // 同上。
    }
  }

  /// Cookie 同名覆盖写（同步应用：语义同 [_applyCookieWrite] 的写入通道）。
  void _applyCookieReplace(Map<String, Object?> payload, Object? evalId) {
    if (!_isActiveEval(evalId)) return;
    final store = cookieStore;
    if (store == null) return;
    final url = payload['url'];
    final headers = payload['headers'];
    if (url is! String || headers is! List) return;
    final lines = <String>[];
    for (final item in headers) {
      if (item is String) lines.add(item);
    }
    if (lines.isEmpty) return;
    try {
      store.replaceCookies(url, lines);
    } catch (_) {
      // 宿主存储异常不改写求值结果。
    }
  }

  void _applyToast(Map<String, Object?> payload, Object? evalId) {
    if (!_isActiveEval(evalId)) return;
    final message = payload['message'];
    if (message is! String) return;
    final long = payload['long'] == true;
    if (payload['form'] == true) {
      final callback = sourceFormToast;
      if (callback == null) return;
      try {
        callback(message);
      } catch (_) {
        // 回调异常不改变求值结果。
      }
      return;
    }
    final callback = onToast;
    if (callback == null) return;
    try {
      callback(message, long: long);
    } catch (_) {
      // 同上。
    }
  }

  /// `java.copyText(text)` 的宿主回调（worker 侧无回复 RPC）。
  ///
  /// 主 isolate 做二次校验：只接受单字符串且不超过
  /// [maxJsCopyTextLength]（与 worker 侧 `JsHostExtBridge` 同一上限）。越界或
  /// 回调缺失一律丢弃，不回传任何文本。
  void _applyCopyTextRpc(Map<String, Object?> payload, Object? evalId) {
    if (!_isActiveEval(evalId)) return;
    final callback = onCopyText;
    if (callback == null) return;
    final text = payload['text'];
    if (text is! String || text.length > maxJsCopyTextLength) return;
    try {
      callback(text);
    } catch (_) {
      // 回调异常不改变求值结果。
    }
  }

  /// `java.startBrowserDp(url[, title])` 的宿主回调（worker 侧无回复 RPC）。
  ///
  /// 主 isolate 复验：`url` 须为无 userinfo 的 http(s) 绝对地址（与
  /// `JsHostExtBridge` 同口径），`title` 可为 null 或不超过
  /// [maxJsStartBrowserTitleLength] 字符的字符串。不合法一律丢弃。
  void _applyStartBrowserDpRpc(Map<String, Object?> payload, Object? evalId) {
    if (!_isActiveEval(evalId)) return;
    final callback = onStartBrowserDp;
    if (callback == null) return;
    final url = payload['url'];
    if (url is! String || !_isRpcHttpUrl(url)) return;
    final titleRaw = payload['title'];
    if (titleRaw != null && titleRaw is! String) return;
    if (titleRaw is String && titleRaw.length > maxJsStartBrowserTitleLength) {
      return;
    }
    try {
      callback(url, titleRaw as String?);
    } catch (_) {
      // 同上。
    }
  }

  /// `java.refreshBookInfo` / `refreshToc` / `refreshContent` /
  /// `refreshBookUrl` 的宿主刷新回调（worker 侧无回复 RPC）。
  ///
  /// 只接受四个固定目标名；宿主回调的同步异常与异步失败都被吞掉（与
  /// `buildJsRefreshBridge` 的契约一致：宿主刷新失败不影响脚本）。
  void _applyRefreshRpc(Map<String, Object?> payload, Object? evalId) {
    if (!_isActiveEval(evalId)) return;
    final host = refreshHost;
    if (host == null) return;
    final target = _refreshTargetFor(payload['target']);
    if (target == null) return;
    try {
      final result = host(target);
      if (result is Future<void>) {
        result.catchError((Object _) {});
      }
    } catch (_) {
      // 同上。
    }
  }

  /// `java.reGetBook()` / `java.refreshTocUrl()` 的宿主回调（worker 侧无回复
  /// RPC）。只接受两个固定回调名，回调异常被吞掉。
  void _applyRefreshCallbackRpc(Map<String, Object?> payload, Object? evalId) {
    if (!_isActiveEval(evalId)) return;
    final void Function()? callback = switch (payload['callback']) {
      'reGetBook' => onReGetBook,
      'refreshTocUrl' => onRefreshTocUrl,
      _ => null,
    };
    if (callback == null) return;
    try {
      callback();
    } catch (_) {
      // 同上。
    }
  }

  /// worker 刷新目标名 → 宿主刷新枚举；未知名返回 null。
  static JsRefreshTarget? _refreshTargetFor(Object? raw) => switch (raw) {
    'bookInfo' => JsRefreshTarget.bookInfo,
    'toc' => JsRefreshTarget.toc,
    'content' => JsRefreshTarget.content,
    'bookUrl' => JsRefreshTarget.bookUrl,
    _ => null,
  };

  /// 是否无 userinfo 的 http(s) 绝对地址（与 `JsHostExtBridge` 同口径）。
  static bool _isRpcHttpUrl(String raw) {
    if (raw.isEmpty) return false;
    final uri = Uri.tryParse(raw);
    if (uri == null) return false;
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') return false;
    if (uri.host.isEmpty || uri.userInfo.isNotEmpty) return false;
    if (uri.hasPort && (uri.port < 1 || uri.port > 65535)) return false;
    return true;
  }

  // ------------------------------------------------------------------ 回放

  /// 按分区差量回放 worker 侧的宿主写入：只应用本次求值真正改写/删除的键。
  ///
  /// 返回回放被拒绝或落盘失败产生的脱敏诊断（`E_RESOURCE_LIMIT` /
  /// `E_STORAGE` / `E_JS_EXCEPTION`），不静默丢弃；回放失败不回滚 worker
  /// 结果，也不覆盖主 isolate 在同一分区的其它键。
  Future<List<JsDiagnostic>> _replayPartitions(
    Map<String, Object?> partitions,
    RuleContext context,
    JsExecutionContext execution,
  ) async {
    final sourceKey = context.sourceKey?.trim() ?? '';
    if (sourceKey.isEmpty) return const <JsDiagnostic>[];
    final diagnostics = <JsDiagnostic>[];
    final ruleVars = ruleVariables;
    final ruleDelta = partitions['ruleVariables'];
    if (ruleVars != null && ruleDelta is Map) {
      _replayRuleVariables(ruleVars, sourceKey, ruleDelta, diagnostics);
    }
    final cache = jsHostCache;
    final cacheDelta = partitions['hostCache'];
    if (cache != null && cacheDelta is Map) {
      _replayHostCache(cache, sourceKey, cacheDelta, diagnostics);
    }
    final disk = diskCache;
    final diskDelta = partitions['diskCache'];
    if (disk != null && diskDelta is Map) {
      await _replayDiskCache(
        disk,
        sourceKey,
        diskDelta,
        execution,
        diagnostics,
      );
    }
    final variables = variableStore;
    final variableDelta = partitions['sourceVariable'];
    if (variables != null && variableDelta is Map) {
      await _replaySourceVariable(
        variables,
        sourceKey,
        jsWorkerMessageMap(variableDelta),
        execution,
        diagnostics,
      );
    }
    final logins = loginStore;
    final loginHeaderDelta = partitions['sourceLoginHeader'];
    if (logins != null && loginHeaderDelta is Map) {
      await _replaySourceLogin(
        logins,
        sourceKey,
        jsWorkerMessageMap(loginHeaderDelta),
        execution,
        diagnostics,
        header: true,
      );
    }
    final loginInfoDelta = partitions['sourceLoginInfo'];
    if (logins != null && loginInfoDelta is Map) {
      await _replaySourceLogin(
        logins,
        sourceKey,
        jsWorkerMessageMap(loginInfoDelta),
        execution,
        diagnostics,
        header: false,
      );
    }
    final bookVariables = bookVariableStore;
    final bookDelta = partitions['bookVariable'];
    if (bookVariables != null && bookDelta is Map) {
      await _replayBookVariable(
        bookVariables,
        jsWorkerMessageMap(bookDelta),
        execution,
        diagnostics,
      );
    }
    return diagnostics;
  }

  /// 解析分区差量；形状非法时记一条脱敏诊断并返回 null。
  static JsPartitionDelta? _decodeDelta(
    Map raw,
    List<JsDiagnostic> diagnostics,
  ) {
    try {
      return JsPartitionDelta.fromMap(jsWorkerMessageMap(raw));
    } on JsWorkerProtocolException {
      diagnostics.add(_replayDiagnostic(RuleDiagnosticCode.jsException));
      return null;
    }
  }

  /// 规则临时变量回放：逐键写入，删除键按主侧当前快照移除后整体替换。
  void _replayRuleVariables(
    JsRuleVariables store,
    String sourceKey,
    Map raw,
    List<JsDiagnostic> diagnostics,
  ) {
    final delta = _decodeDelta(raw, diagnostics);
    if (delta == null) return;
    final view = store.bind(sourceKey);
    delta.set.forEach((key, value) {
      if (value is! String) {
        diagnostics.add(_replayDiagnostic(RuleDiagnosticCode.jsException));
        return;
      }
      switch (view.put(key, value)) {
        case JsRuleVariableWriteResult.written:
          break;
        case JsRuleVariableWriteResult.resourceLimit:
          diagnostics.add(_replayDiagnostic(RuleDiagnosticCode.resourceLimit));
        case JsRuleVariableWriteResult.closed:
          diagnostics.add(_replayDiagnostic(RuleDiagnosticCode.cancelled));
        case JsRuleVariableWriteResult.invalidKey:
        case JsRuleVariableWriteResult.invalidValue:
          diagnostics.add(_replayDiagnostic(RuleDiagnosticCode.jsException));
      }
    });
    if (delta.deleted.isEmpty) return;
    // 删除只针对被删键：以主侧当前快照为基础移除，其它键（含求值期间主侧
    // 新增/更新的键）保持原样。
    final current = Map<String, String>.from(store.snapshotFor(sourceKey));
    var removed = false;
    for (final key in delta.deleted) {
      if (current.remove(key) != null) removed = true;
    }
    if (!removed) return;
    if (!store.replaceSource(sourceKey, current)) {
      diagnostics.add(_replayDiagnostic(RuleDiagnosticCode.resourceLimit));
    }
  }

  /// 内存缓存回放：经 `bridgeFor` 的 `putMemory` / `deleteMemory` 逐键应用。
  void _replayHostCache(
    InMemoryJsHostCache cache,
    String sourceKey,
    Map raw,
    List<JsDiagnostic> diagnostics,
  ) {
    final delta = _decodeDelta(raw, diagnostics);
    if (delta == null) return;
    final codes = <String>[];
    final Map<String, dynamic> bridge = cache.bridgeFor(
      sourceKey,
      onError: (code, member) => codes.add(code),
    );
    final dynamic putKey = bridge['putMemory'];
    final dynamic deleteKey = bridge['deleteMemory'];
    delta.set.forEach((key, value) {
      if (value == null) {
        diagnostics.add(_replayDiagnostic(RuleDiagnosticCode.jsException));
        return;
      }
      putKey(key, value);
    });
    for (final key in delta.deleted) {
      deleteKey(key);
    }
    for (final code in codes.toSet()) {
      diagnostics.add(_replayDiagnostic(code));
    }
  }

  /// 磁盘缓存回放：按差量写入/删除，写入携带剩余 TTL（避免 60s 过期变
  /// 永不过期），已打开时等待 `flush`；失败（含 `E_STORAGE` /
  /// `E_RESOURCE_LIMIT`）都转成脱敏诊断。
  Future<void> _replayDiskCache(
    JsDiskCache disk,
    String sourceKey,
    Map raw,
    JsExecutionContext execution,
    List<JsDiagnostic> diagnostics,
  ) async {
    final delta = _decodeDelta(raw, diagnostics);
    if (delta == null) return;
    final codes = <String>[];
    final Map<String, dynamic> bridge = disk.bridgeFor(
      sourceKey,
      onError: (code, member) => codes.add(code),
    );
    final dynamic putKey = bridge['put'];
    final dynamic deleteKey = bridge['delete'];
    var changed = false;
    delta.set.forEach((key, rawEntry) {
      final JsDiskCacheEntry entry;
      try {
        entry = JsDiskCacheEntry.fromMap(jsWorkerMessageMap(rawEntry));
      } on JsWorkerProtocolException {
        diagnostics.add(_replayDiagnostic(RuleDiagnosticCode.jsException));
        return;
      }
      final ttlMs = entry.ttlMs;
      // 已过期条目不再回写（主侧写入即等于写入一个过期值）。
      if (ttlMs != null && ttlMs <= 0) return;
      putKey(key, entry.value, ttlMs == null ? null : ttlMs / 1000);
      changed = true;
    });
    for (final key in delta.deleted) {
      deleteKey(key);
      changed = true;
    }
    for (final code in codes.toSet()) {
      diagnostics.add(_replayDiagnostic(code));
    }
    if (!changed || !disk.isOpened) return;
    try {
      await execution.guard(disk.flush);
    } catch (error) {
      // 求值已停止：不再追加诊断；其余落盘失败保留为 E_STORAGE 诊断。
      if (error is JsExecutionStopped) return;
      diagnostics.add(_replayDiagnostic(RuleDiagnosticCode.storage));
    }
  }

  /// 书源变量回放：差量里出现该分区即表示本次求值写过（值为 null 表示清除
  /// 覆盖）；与主侧当前状态比对后写回并等待落盘。
  Future<void> _replaySourceVariable(
    JsSourceVariableStore store,
    String sourceKey,
    Map<String, Object?> payload,
    JsExecutionContext execution,
    List<JsDiagnostic> diagnostics,
  ) async {
    final rawValue = payload['value'];
    if (rawValue != null && rawValue is! String) {
      diagnostics.add(_replayDiagnostic(RuleDiagnosticCode.jsException));
      return;
    }
    final target = rawValue as String?;
    final hasOverride = store.hasOverride(sourceKey);
    final current = hasOverride ? store.variableFor(sourceKey) : null;
    if (hasOverride == (target != null) && current == target) return;
    final result = store.write(sourceKey, target);
    switch (result) {
      case JsSourceVariableWriteResult.written:
        break;
      case JsSourceVariableWriteResult.tooLong:
      case JsSourceVariableWriteResult.tooManySources:
        diagnostics.add(_replayDiagnostic(RuleDiagnosticCode.resourceLimit));
        return;
      case JsSourceVariableWriteResult.invalidSourceKey:
        diagnostics.add(_replayDiagnostic(RuleDiagnosticCode.jsException));
        return;
    }
    try {
      await execution.guard(store.flush);
    } catch (error) {
      if (error is JsExecutionStopped) return;
      diagnostics.add(_replayDiagnostic(RuleDiagnosticCode.storage));
    }
  }

  /// 登录态回放：差量里出现该分区即表示本次求值写过对应字段（值为 null
  /// 表示清除覆盖）；与主侧当前状态比对后写回并等待落盘。
  Future<void> _replaySourceLogin(
    JsSourceLoginStore store,
    String sourceKey,
    Map<String, Object?> payload,
    JsExecutionContext execution,
    List<JsDiagnostic> diagnostics, {
    required bool header,
  }) async {
    final rawValue = payload['value'];
    if (rawValue != null && rawValue is! String) {
      diagnostics.add(_replayDiagnostic(RuleDiagnosticCode.jsException));
      return;
    }
    final target = rawValue as String?;
    final hasOverride = header
        ? store.hasLoginHeaderOverride(sourceKey)
        : store.hasLoginInfoOverride(sourceKey);
    final current = hasOverride
        ? (header
              ? store.getLoginHeader(sourceKey)
              : store.getLoginInfo(sourceKey))
        : null;
    if (hasOverride == (target != null) && current == target) return;
    final result = header
        ? store.putLoginHeader(sourceKey, target)
        : store.putLoginInfo(sourceKey, target);
    switch (result) {
      case JsSourceLoginWriteResult.written:
        break;
      case JsSourceLoginWriteResult.tooLong:
      case JsSourceLoginWriteResult.tooManySources:
        diagnostics.add(_replayDiagnostic(RuleDiagnosticCode.resourceLimit));
        return;
      case JsSourceLoginWriteResult.invalidSourceKey:
        diagnostics.add(_replayDiagnostic(RuleDiagnosticCode.jsException));
        return;
    }
    try {
      await execution.guard(store.flush);
    } catch (error) {
      if (error is JsExecutionStopped) return;
      diagnostics.add(_replayDiagnostic(RuleDiagnosticCode.storage));
    }
  }

  /// 书级变量回放：差量携带目标书的完整变量映射（`variables` 为 null 表示
  /// 该书的变量已全部删除）；与主侧当前状态一致时跳过，否则逐键对齐后等待
  /// 落盘。
  Future<void> _replayBookVariable(
    JsBookVariableStore store,
    Map<String, Object?> payload,
    JsExecutionContext execution,
    List<JsDiagnostic> diagnostics,
  ) async {
    final rawBookKey = payload['bookKey'];
    if (rawBookKey is! String || rawBookKey.trim().isEmpty) {
      diagnostics.add(_replayDiagnostic(RuleDiagnosticCode.jsException));
      return;
    }
    final bookKey = rawBookKey;
    final target = <String, String>{};
    final rawVariables = payload['variables'];
    if (rawVariables != null) {
      if (rawVariables is! Map) {
        diagnostics.add(_replayDiagnostic(RuleDiagnosticCode.jsException));
        return;
      }
      for (final entry in rawVariables.entries) {
        final name = entry.key;
        final value = entry.value;
        if (name is! String || name.trim().isEmpty || value is! String) {
          diagnostics.add(_replayDiagnostic(RuleDiagnosticCode.jsException));
          return;
        }
        target[name] = value;
      }
    }
    final current = store.variablesFor(bookKey);
    if (current == null && target.isEmpty) return;
    if (current != null &&
        current.length == target.length &&
        target.entries.every((entry) => current[entry.key] == entry.value)) {
      return;
    }
    var rejected = false;
    if (current != null) {
      for (final name in current.keys.toList(growable: false)) {
        if (target.containsKey(name)) continue;
        switch (store.putVariable(bookKey, name, null)) {
          case JsBookVariableWriteResult.written:
            break;
          case JsBookVariableWriteResult.tooLong:
          case JsBookVariableWriteResult.tooManyBooks:
          case JsBookVariableWriteResult.tooManyVariables:
            diagnostics.add(
              _replayDiagnostic(RuleDiagnosticCode.resourceLimit),
            );
            rejected = true;
          case JsBookVariableWriteResult.invalidKey:
            diagnostics.add(_replayDiagnostic(RuleDiagnosticCode.jsException));
            rejected = true;
        }
      }
    }
    target.forEach((name, value) {
      switch (store.putVariable(bookKey, name, value)) {
        case JsBookVariableWriteResult.written:
          break;
        case JsBookVariableWriteResult.tooLong:
        case JsBookVariableWriteResult.tooManyBooks:
        case JsBookVariableWriteResult.tooManyVariables:
          diagnostics.add(_replayDiagnostic(RuleDiagnosticCode.resourceLimit));
          rejected = true;
        case JsBookVariableWriteResult.invalidKey:
          diagnostics.add(_replayDiagnostic(RuleDiagnosticCode.jsException));
          rejected = true;
      }
    });
    if (rejected) return;
    try {
      await execution.guard(store.flush);
    } catch (error) {
      if (error is JsExecutionStopped) return;
      diagnostics.add(_replayDiagnostic(RuleDiagnosticCode.storage));
    }
  }

  /// 回放失败诊断：固定脱敏文案，只携带错误码与成员名，不含键名/值/路径。
  static JsDiagnostic _replayDiagnostic(String code) => JsDiagnostic(
    code: code,
    message: switch (code) {
      RuleDiagnosticCode.resourceLimit => '[js] 宿主写回被拒绝: 资源超限（详情已脱敏）',
      RuleDiagnosticCode.storage => '[js] 宿主写回落盘失败: 存储错误（详情已脱敏）',
      RuleDiagnosticCode.cancelled => '[js] 宿主写回已取消（详情已脱敏）',
      _ => '[js] 宿主写回被拒绝: 参数非法（详情已脱敏）',
    },
    capability: 'js',
    member: 'replay',
  );

  // ------------------------------------------------------------------ 失败结果

  static String _diagnosticCodeForStopped(Object error) {
    if (error is! JsExecutionStopped) return RuleDiagnosticCode.jsException;
    return _codeForStopReason(error.reason);
  }

  static String _codeForStopReason(JsStopReason reason) =>
      reason == JsStopReason.deadlineExceeded
      ? RuleDiagnosticCode.timeout
      : RuleDiagnosticCode.cancelled;

  /// 与 `JsInterpreterEvaluator` 同形的失败结果：固定脱敏文案 + 诊断码。
  static JsEvaluationResult _failure(
    List<String> logs,
    Stopwatch stopwatch, {
    String? errorType,
    String diagnosticCode = RuleDiagnosticCode.jsException,
  }) {
    final message = switch (diagnosticCode) {
      RuleDiagnosticCode.timeout => '[js] JS 执行超时: 执行预算已耗尽',
      RuleDiagnosticCode.cancelled => '[js] JS 执行已取消或中止',
      _ => '[js] JS 执行失败: 异常详情已脱敏',
    };
    return JsEvaluationResult(
      logs: <String>[...logs, message],
      diagnostics: <JsDiagnostic>[
        JsDiagnostic(
          code: diagnosticCode,
          message: message,
          capability: 'js',
          elapsedMs: stopwatch.elapsedMilliseconds,
          errorType: errorType,
        ),
      ],
    );
  }
}

// ------------------------------------------------------------------ 内部类型

/// 一次在途求值的结算通道。
class _EvalChannel {
  _EvalChannel({
    required this.evalId,
    required this.execution,
    required this.generation,
    required this.sourceUrl,
  });

  final String evalId;
  final JsExecutionContext execution;

  /// 本次求值所在 worker 的代号（用于识别迟到/串号的 onError / onExit）。
  final int generation;

  /// 本次求值的书源 URL（HTTP RPC 的书源上下文基准，与 worker 侧一致；目标
  /// 允许公网跨源）。
  final String? sourceUrl;
  final Completer<_EvalOutcome> _done = Completer<_EvalOutcome>();

  /// 取消宽限定时器；求值完成时取消它。
  Timer? abortTimer;

  /// 是否已经安排过取消流程（同一求值只安排一次）。
  bool abortScheduled = false;

  bool get finished => _done.isCompleted;

  Future<_EvalOutcome> get done => _done.future;

  void complete(_EvalOutcome outcome) {
    if (_done.isCompleted) return;
    abortTimer?.cancel();
    abortTimer = null;
    _done.complete(outcome);
  }
}

/// worker 求值的结果三态。
sealed class _EvalOutcome {
  const _EvalOutcome();
}

/// 正常结束（含 worker 侧产生的失败诊断）。
final class _EvalCompleted extends _EvalOutcome {
  const _EvalCompleted(this.result, this.partitions);

  final JsEvalResult result;
  final Map<String, Object?> partitions;
}

/// 被 execution 停止（取消/超时/scope 关闭/已释放）。
final class _EvalStopped extends _EvalOutcome {
  const _EvalStopped(this.reason);

  final JsStopReason reason;
}

/// worker 崩溃、退出、协议解码失败或未就绪。
final class _EvalFailed extends _EvalOutcome {
  const _EvalFailed([this.code]);

  /// 固定失败码（`busy` / `protocol` / `worker` / `seed`）：由 worker 回传，
  /// 或由主侧判定的 `done` 结果体畸形 / 解码失败（`protocol`）；
  /// 本地判定的失败（未就绪、端口失效等）为 null。
  final String? code;
}

/// 主 isolate 二次校验拒绝的 RPC（未发往真实宿主）。
class _RpcRejectedException implements Exception {
  const _RpcRejectedException();

  @override
  String toString() => 'RpcRejectedException';
}
