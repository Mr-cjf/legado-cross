/// JS worker isolate 入口与宿主 RPC 代理（方案 C 的 worker 侧）。
///
/// 契约（当前实现策略）：
/// - [jsWorkerEntryPoint] 是顶层 isolate 入口：`args[0]` 为回主 isolate 的
///   [SendPort]，`args[1]` 为 [JsWorkerConfig] 的编码 Map（求值器选项、宿主
///   能力布尔与 worker 侧额外开关）。worker 启动后先发一条 `ready`。
/// - worker 内不持有真实宿主资源：`java.ajax` / `java.connect`、`java.webView`
///   与 `java.startBrowserAwait` 经 RPC 代理到主 isolate 执行；Cookie、磁盘
///   缓存、规则临时变量、内存缓存与书源变量在 worker 内以影子存储运行，初值
///   由请求快照播种，写操作在求值结束时以**分区差量**（`partitions` 中的
///   `set` / `delete`，见 `JsPartitionDelta`）回传，由主 isolate 校验后按
///   差量回放（见 `isolate_js_evaluator.dart`）；播种失败（容量超限等）时
///   本次求值直接失败（`error: 'seed'`），绝不沿用残留的旧分区。
/// - 宿主桥回调类能力（`java.copyText` / `java.startBrowserDp` /
///   `java.refreshBookInfo` 等刷新目标 / `java.reGetBook` /
///   `java.refreshTocUrl`）经无回复 RPC（`copyText` / `startBrowserDp` /
///   `refresh` / `refreshCallback`）通知主 isolate 执行；只读配置投影
///   （`readBookConfig` / `themeConfig` / `themeMode`）、`deviceId` 与本地
///   文件白名单根目录随请求上下文快照进入 worker，由 worker 内求值器直接重建
///   对应桥（文件 / 归档桥复用同一受限路径沙盒）。
/// - 消息信封（均为可跨 isolate 发送的 Map，字段用 [jsWorkerMessageMap] 读取）：
///   - 主 → worker：`eval`（`evalId` / `request` / `diskCache` / `sourceVariable`）、
///     `rpcResult`（`rpcId` / `value`）、`rpcError`（`rpcId` / `kind` / `code`）、
///     `cancel`（`evalId`）、`shutdown`；
///   - worker → 主：`ready`（携带 worker 自己的接收端口 `port`，主 isolate 据此
///     发送 `eval` / `cancel` / `shutdown`）；`rpc`（`rpcId` / `method` /
///     `payload`；Cookie 写与 toast 为无回复消息，不带 `rpcId`）；`done`
///     （`evalId` / `ok` / `result` / `partitions` / `error`）。
/// - 求值与结果本体用 `js_worker_protocol.dart` 的纯函数编解码，信封只承载
///   协议之外的传输控制字段（当前源分区的磁盘缓存快照（含剩余 TTL）、
///   书源变量覆盖初值）。
/// - 串行：同一时刻只处理一个 `eval`；并发请求直接回 `ok: false`，不排队。
/// - 取消：收到 `cancel` 时只取消当前求值的 `JsExecutionContext`（配合主
///   isolate 的超时宽限）；主 isolate 之后可直接 kill 本 isolate。
/// - 失败不外传原文：协议解码失败回 `ok: false` + 固定 `error` 码；未预期异常
///   同样只回固定码，不携带脚本、URL、Cookie 或异常文本。
/// - JS 解释器复用：worker 持有一份 `JsInterpreterCache` 并传给每次求值新建的
///   `JsInterpreterEvaluator`，同一书源的多次求值复用同一个 `JSInterpreter`
///   （BytecodeVM、内建 globals 与 jsLib 只准备一次）；worker 串行求值，缓存
///   条目不会并发使用。宿主桥、异步宿主、诊断收集与 cleanup 仍按每次求值重建。
library;

import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import '../contracts/rule_engine.dart';
import '../contracts/source_http_client.dart';
import '../contracts/source_web_view.dart';
import 'in_memory_cookie_store.dart';
import 'in_memory_js_host_cache.dart';
import 'js_book_variable_store.dart';
import 'js_disk_cache.dart';
import 'js_evaluator.dart';
import 'js_execution_context.dart';
import 'js_interpreter_cache.dart';
import 'js_interpreter_evaluator.dart';
import 'js_rule_variables.dart';
import 'js_source_login_store.dart';
import 'js_source_variable_store.dart';
import 'js_worker_protocol.dart';

// ------------------------------------------------------------------ 信封常量

/// worker → 主：worker 已就绪，可以接收 `eval`。
const String jsWorkerMsgReady = 'ready';

/// 主 → worker：一次求值请求。
const String jsWorkerMsgEval = 'eval';

/// 主 → worker：取消当前求值（只取消 execution，不杀 isolate）。
const String jsWorkerMsgCancel = 'cancel';

/// 主 → worker：结束 worker。
const String jsWorkerMsgShutdown = 'shutdown';

/// worker → 主：宿主 RPC（请求/通知）。
const String jsWorkerMsgRpc = 'rpc';

/// 主 → worker：RPC 成功结果。
const String jsWorkerMsgRpcResult = 'rpcResult';

/// 主 → worker：RPC 失败。
const String jsWorkerMsgRpcError = 'rpcError';

/// worker → 主：求值结束（成功携带 `result` / `partitions`，失败携带 `error`）。
const String jsWorkerMsgDone = 'done';

/// RPC 方法名：`java.ajax` / `java.connect` / `java.get` / `java.post` 的请求。
const String jsWorkerRpcHttp = 'http';

/// RPC 方法名：`java.webView` 渲染。
const String jsWorkerRpcWebView = 'webView';

/// RPC 方法名：`java.webView(null, url, ...)` / `java.webViewGetSource` /
/// `java.webViewGetOverrideUrl` 的联网加载。
const String jsWorkerRpcWebViewLoad = 'webViewLoad';

/// RPC 方法名：`java.startBrowserAwait`。
const String jsWorkerRpcBrowserAwait = 'browserAwait';

/// RPC 方法名：`java.showBrowser` / `java.openUrl` / `java.openVideoPlayer`。
const String jsWorkerRpcBrowserUi = 'browserUi';

/// RPC 方法名（无回复）：Cookie 写入（`cookie.setCookie` / 响应 Set-Cookie）。
const String jsWorkerRpcCookieWrite = 'cookieWrite';

/// RPC 方法名（无回复）：Cookie 同名覆盖写入（`cookie.replaceCookie`）。
const String jsWorkerRpcCookieReplace = 'cookieReplace';

/// RPC 方法名（无回复）：Cookie 清理（`cookie.removeCookie`）。
const String jsWorkerRpcCookieClear = 'cookieClear';

/// RPC 方法名（无回复）：`java.toast` / `java.longToast` / 表单会话 toast。
const String jsWorkerRpcToast = 'toast';

/// RPC 方法名（无回复）：`java.copyText(text)`。
const String jsWorkerRpcCopyText = 'copyText';

/// RPC 方法名（无回复）：`java.startBrowserDp(url[, title])`。
const String jsWorkerRpcStartBrowserDp = 'startBrowserDp';

/// RPC 方法名（无回复）：`java.refreshBookInfo` / `refreshToc` /
/// `refreshContent` / `refreshBookUrl`（payload 只带固定目标名）。
const String jsWorkerRpcRefresh = 'refresh';

/// RPC 方法名（无回复）：`java.reGetBook()` / `java.refreshTocUrl()`。
const String jsWorkerRpcRefreshCallback = 'refreshCallback';

// ---------------------------------------------------------------- 消息与配置

/// 把任意 Map 视图归一化为 `Map<String, Object?>`；非 String 键用 `toString()`
/// 收敛。非 Map 输入返回空映射（信封字段容错读取）。
Map<String, Object?> jsWorkerMessageMap(Object? raw) {
  if (raw is! Map) return const <String, Object?>{};
  final result = <String, Object?>{};
  for (final entry in raw.entries) {
    final key = entry.key;
    result[key is String ? key : '$key'] = entry.value;
  }
  return result;
}

/// worker 求值器配置：求值器选项 + 宿主能力 + worker 侧额外开关。
///
/// 在 `Isolate.spawn` 时固定传入，整个 worker 生命周期不变。
class JsWorkerConfig {
  const JsWorkerConfig({
    this.options = const JsWorkerOptions(),
    this.capabilities = const JsHostCapabilities(),
    this.toast = false,
    this.formToast = false,
    this.browserAwait = false,
    this.variableMaxLength,
    this.variableMaxSources,
    this.bookVariableMaxLength,
    this.bookVariableMaxBooks,
  });

  /// 求值器选项（`enableToast` / `enableJsoup`）。
  final JsWorkerOptions options;

  /// 宿主注入能力：决定 worker 注入哪些宿主桥以及是否与主 isolate 同步。
  final JsHostCapabilities capabilities;

  /// 主 isolate 是否注入通用 `java.toast` / `java.longToast`（有 `onToast`
  /// 回调或 `enableToast` 为 true）。
  final bool toast;

  /// 主 isolate 是否注入表单本地求值会话的受限 `java.toast`。
  final bool formToast;

  /// 主 isolate 的 WebView 适配器是否支持 `java.startBrowserAwait`。
  final bool browserAwait;

  /// 书源变量存储的单值长度上限（与主 isolate 的 `JsSourceVariableStore`
  /// 一致；null 表示用默认值）。
  final int? variableMaxLength;

  /// 书源变量存储的分区数上限（与主 isolate 的 `JsSourceVariableStore`
  /// 一致；null 表示用默认值）。
  final int? variableMaxSources;

  /// 书级变量存储的单值长度上限（与主 isolate 的 `JsBookVariableStore`
  /// 一致；null 表示用默认值）。
  final int? bookVariableMaxLength;

  /// 书级变量存储的书籍分区数上限（与主 isolate 的 `JsBookVariableStore`
  /// 一致；null 表示用默认值）。
  final int? bookVariableMaxBooks;

  /// 编码为可发送的 Map。
  Map<String, Object?> encode() => <String, Object?>{
    'options': options.encode(),
    'capabilities': capabilities.encode(),
    'toast': toast,
    'formToast': formToast,
    'browserAwait': browserAwait,
    if (variableMaxLength != null) 'variableMaxLength': variableMaxLength,
    if (variableMaxSources != null) 'variableMaxSources': variableMaxSources,
    if (bookVariableMaxLength != null)
      'bookVariableMaxLength': bookVariableMaxLength,
    if (bookVariableMaxBooks != null)
      'bookVariableMaxBooks': bookVariableMaxBooks,
  };

  /// 解码；字段缺失按 false / 默认值处理。
  factory JsWorkerConfig.fromMap(Map<String, Object?> map) {
    final optionsRaw = map['options'];
    final capabilitiesRaw = map['capabilities'];
    final maxLength = map['variableMaxLength'];
    final maxSources = map['variableMaxSources'];
    final bookMaxLength = map['bookVariableMaxLength'];
    final bookMaxBooks = map['bookVariableMaxBooks'];
    return JsWorkerConfig(
      options: optionsRaw is Map
          ? JsWorkerOptions.fromMap(jsWorkerMessageMap(optionsRaw))
          : const JsWorkerOptions(),
      capabilities: capabilitiesRaw is Map
          ? JsHostCapabilities.fromMap(jsWorkerMessageMap(capabilitiesRaw))
          : const JsHostCapabilities(),
      toast: map['toast'] == true,
      formToast: map['formToast'] == true,
      browserAwait: map['browserAwait'] == true,
      variableMaxLength: maxLength is int && maxLength > 0 ? maxLength : null,
      variableMaxSources: maxSources is int && maxSources > 0
          ? maxSources
          : null,
      bookVariableMaxLength: bookMaxLength is int && bookMaxLength > 0
          ? bookMaxLength
          : null,
      bookVariableMaxBooks: bookMaxBooks is int && bookMaxBooks > 0
          ? bookMaxBooks
          : null,
    );
  }
}

// ------------------------------------------------------------------ isolate 入口

/// worker isolate 顶层入口。
///
/// `args[0]`：回主 isolate 的 [SendPort]；`args[1]`：[JsWorkerConfig] 的编码
/// Map。参数缺失或类型非法时直接返回（不创建端口、不发消息）。
void jsWorkerEntryPoint(List<Object?> args) {
  if (args.isEmpty) return;
  final mainPortRaw = args[0];
  if (mainPortRaw is! SendPort) return;
  var config = const JsWorkerConfig();
  if (args.length > 1) {
    final configRaw = args[1];
    if (configRaw is Map) {
      try {
        config = JsWorkerConfig.fromMap(jsWorkerMessageMap(configRaw));
      } on JsWorkerProtocolException {
        // 配置解码失败：以默认（无宿主能力）继续。主 isolate 会从结果观察到
        // 能力缺失，绝不静默放开任何能力。
        config = const JsWorkerConfig();
      }
    }
  }
  _JsWorker(mainPortRaw, config).start();
}

// ------------------------------------------------------------ 影子差分记录

/// 单个磁盘缓存键的写入记录：写入的值与生效的过期时刻（毫秒；null 表示不过期）。
class _DiskPutRecord {
  const _DiskPutRecord({required this.value, required this.expiresAtMs});

  final Object value;
  final int? expiresAtMs;
}

/// 本次求值期间脚本对影子分区做的删除/写入记录（差分回放用）。
///
/// 只记录「求值期间」（[recording] 为 true）的操作：播种阶段一律直接调用
/// 影子存储，不会被当成脚本写入回放给主 isolate。
class _ShadowTracking {
  bool recording = false;

  /// `cache.deleteMemory`（内存缓存）真正删除掉的键。
  final Set<String> hostCacheDeletes = <String>{};

  /// `cache.put`（磁盘缓存）生效写入的键（值 + 生效过期时刻）。
  final Map<String, _DiskPutRecord> diskPuts = <String, _DiskPutRecord>{};

  /// `cache.delete`（磁盘缓存）真正删除掉的键。
  final Set<String> diskDeletes = <String>{};

  void reset() {
    recording = false;
    hostCacheDeletes.clear();
    diskPuts.clear();
    diskDeletes.clear();
  }
}

/// 记录脚本删除操作的内存缓存影子桥（其余行为与 [InMemoryJsHostCache] 一致）。
class _RecordingHostCache extends InMemoryJsHostCache {
  _RecordingHostCache(this.tracking);

  /// 共享的本次求值写入记录。
  final _ShadowTracking tracking;

  @override
  Map<String, dynamic> bridgeFor(
    String? sourceKey, {
    required void Function(String code, String member) onError,
  }) {
    final base = super.bridgeFor(sourceKey, onError: onError);
    final normalized = sourceKey?.trim() ?? '';
    final dynamic baseDelete = base['deleteMemory'];
    dynamic deleteMemory([dynamic key]) {
      if (key is! String) return baseDelete(key);
      final existed = snapshotFor(normalized).containsKey(key);
      final result = baseDelete(key);
      if (tracking.recording &&
          existed &&
          !snapshotFor(normalized).containsKey(key)) {
        tracking.hostCacheDeletes.add(key);
      }
      return result;
    }

    return <String, dynamic>{
      'getFromMemory': base['getFromMemory'],
      'putMemory': base['putMemory'],
      'deleteMemory': deleteMemory,
    };
  }
}

/// 记录脚本写入 TTL 与删除操作的磁盘缓存影子桥。
///
/// worker 影子未 open，`put` / `delete` 只改内存、不落盘，因此这里的包装不
/// 引入任何 IO；记录下来的「值 + 生效过期时刻」用于差量回放时还原 TTL
/// （避免 `cache.put(k, v, 60)` 在主 isolation 侧变成永不过期）。
class _RecordingDiskCache extends JsDiskCache {
  _RecordingDiskCache({required super.directory, required this.tracking});

  /// 共享的本次求值写入记录。
  final _ShadowTracking tracking;

  @override
  Map<String, dynamic> bridgeFor(
    String? sourceKey, {
    required void Function(String code, String member) onError,
  }) {
    final base = super.bridgeFor(sourceKey, onError: onError);
    final normalized = sourceKey?.trim() ?? '';
    final dynamic basePut = base['put'];
    final dynamic baseDelete = base['delete'];
    dynamic put([dynamic key, dynamic value, dynamic ttlSeconds]) {
      final result = basePut(key, value, ttlSeconds);
      if (tracking.recording && key is String) {
        final stored = snapshotFor(normalized)[key];
        final resolved = _resolveExpiryMs(ttlSeconds);
        // 只有值确实落在影子里才记录；被容量/类型拒绝的写入不产生回放。
        if (stored != null && stored == value && resolved.$2) {
          tracking.diskPuts[key] = _DiskPutRecord(
            value: stored,
            expiresAtMs: resolved.$1,
          );
          tracking.diskDeletes.remove(key);
        }
      }
      return result;
    }

    dynamic delete([dynamic key]) {
      if (key is! String) return baseDelete(key);
      final existed = snapshotFor(normalized).containsKey(key);
      final result = baseDelete(key);
      if (tracking.recording &&
          existed &&
          !snapshotFor(normalized).containsKey(key)) {
        tracking.diskDeletes.add(key);
        tracking.diskPuts.remove(key);
      }
      return result;
    }

    return <String, dynamic>{'get': base['get'], 'put': put, 'delete': delete};
  }

  /// 解析生效的过期时刻（毫秒；null 表示不过期）与 ttl 是否合法。
  ///
  /// 与 [JsDiskCache] 的 ttl 解析保持一致：`null` 或 `<= 0` 回退默认 TTL
  /// （worker 影子未配置默认 TTL，因此视为不过期），类型非法时不生效。
  (int?, bool) _resolveExpiryMs(dynamic ttlSeconds) {
    if (ttlSeconds == null) return (null, true);
    if (ttlSeconds is! num || !ttlSeconds.isFinite) return (null, false);
    if (ttlSeconds <= 0) return (null, true);
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    return (nowMs + (ttlSeconds * 1000).round(), true);
  }
}

/// 播种后的分区基线：差分回放只回写相对基线真正改动的键。
class _ShadowSeed {
  const _ShadowSeed({
    required this.sourceKey,
    required this.ruleVariables,
    required this.hostCache,
    required this.diskCache,
    required this.sourceVariableOverride,
    required this.sourceVariableValue,
    required this.sourceLoginHeaderOverride,
    required this.sourceLoginHeaderValue,
    required this.sourceLoginInfoOverride,
    required this.sourceLoginInfoValue,
    required this.bookKey,
    required this.bookVariableValues,
  });

  const _ShadowSeed.empty()
    : sourceKey = '',
      ruleVariables = const <String, String>{},
      hostCache = const <String, Object>{},
      diskCache = const <String, Object>{},
      sourceVariableOverride = false,
      sourceVariableValue = null,
      sourceLoginHeaderOverride = false,
      sourceLoginHeaderValue = null,
      sourceLoginInfoOverride = false,
      sourceLoginInfoValue = null,
      bookKey = '',
      bookVariableValues = null;

  /// 归一化（trim）后的内部书源键。
  final String sourceKey;

  /// 播种后的规则临时变量分区。
  final Map<String, String> ruleVariables;

  /// 播种后的内存缓存分区。
  final Map<String, Object> hostCache;

  /// 播种后的磁盘缓存分区（值）。
  final Map<String, Object> diskCache;

  /// 主 isolate 是否播了书源变量覆盖条目。
  final bool sourceVariableOverride;

  /// 播种的书源变量覆盖值（无覆盖时为 null）。
  final String? sourceVariableValue;

  /// 主 isolate 是否播了登录请求头覆盖条目。
  final bool sourceLoginHeaderOverride;

  /// 播种的登录请求头覆盖值（无覆盖时为 null）。
  final String? sourceLoginHeaderValue;

  /// 主 isolate 是否播了登录信息覆盖条目。
  final bool sourceLoginInfoOverride;

  /// 播种的登录信息覆盖值（无覆盖时为 null）。
  final String? sourceLoginInfoValue;

  /// 归一化（trim）后的书级变量分区键。
  final String bookKey;

  /// 播种的书级变量映射（主 isolate 无覆盖时为 null）。
  final Map<String, String>? bookVariableValues;
}

/// 影子分区播种失败：本次求值必须失败，不得沿用残留的旧分区。
class _JsWorkerSeedException implements Exception {
  const _JsWorkerSeedException();

  @override
  String toString() => 'JsWorkerSeedException';
}

// ------------------------------------------------------------------- worker 主体

class _JsWorker {
  _JsWorker(this._mainPort, this._config);

  final SendPort _mainPort;
  final JsWorkerConfig _config;
  final ReceivePort _receivePort = ReceivePort('legado_js_worker');

  /// 在途 RPC（`rpcId` → 结果 Completer）。
  final Map<int, Completer<Object?>> _pendingRpc = <int, Completer<Object?>>{};
  int _nextRpcId = 1;

  /// 影子存储：跨求值保留，每次求值前按请求快照重新播种。
  final InMemoryCookieStore _cookies = InMemoryCookieStore();
  final JsRuleVariables _ruleVariables = JsRuleVariables();
  final _ShadowTracking _tracking = _ShadowTracking();
  late final _RecordingHostCache _hostCache = _RecordingHostCache(_tracking);
  _RecordingDiskCache? _diskCache;

  /// worker 级 JS 解释器复用缓存。
  ///
  /// worker 内每次求值都新建 [JsInterpreterEvaluator]（宿主桥与会话状态按求值
  /// 隔离），这里把缓存提升到 worker 级传进去，让同一书源的多次求值复用同一个
  /// `JSInterpreter`（BytecodeVM、内建 globals 与 jsLib 只需准备一次）——worker
  /// 串行求值（同一时刻只有一个在途 `eval`），缓存条目不会并发使用。
  final JsInterpreterCache _interpreterCache = JsInterpreterCache();

  /// 上一次求值使用的（trim 后）书源键，用于回收其它影子分区。
  String? _shadowSourceKey;
  String? _activeEvalId;
  JsExecutionContext? _activeExecution;
  bool _stopped = false;

  void start() {
    _receivePort.listen(_onMessage);
    // 主 isolate 需要 worker 的接收端口才能发送 `eval`；与 `ready` 一起回传。
    _mainPort.send(<String, Object?>{
      'type': jsWorkerMsgReady,
      'port': _receivePort.sendPort,
    });
  }

  // ------------------------------------------------------------ 消息分发

  void _onMessage(Object? raw) {
    if (raw is! Map) return;
    final message = jsWorkerMessageMap(raw);
    switch (message['type']) {
      case jsWorkerMsgRpcResult:
        final rpcId = message['rpcId'];
        if (rpcId is int) _pendingRpc.remove(rpcId)?.complete(message['value']);
      case jsWorkerMsgRpcError:
        _failRpc(message);
      case jsWorkerMsgEval:
        unawaited(_handleEval(message));
      case jsWorkerMsgCancel:
        _handleCancel(message['evalId']);
      case jsWorkerMsgShutdown:
        _handleShutdown();
      default:
        break;
    }
  }

  void _failRpc(Map<String, Object?> message) {
    final rpcId = message['rpcId'];
    if (rpcId is! int) return;
    final completer = _pendingRpc.remove(rpcId);
    if (completer == null) return;
    if (message['kind'] == 'timeout') {
      // 传输层超时按 TimeoutException 回抛，让宿主桥映射为可重试的超时诊断。
      completer.completeError(TimeoutException('js worker rpc timeout'));
      return;
    }
    final code = message['code'];
    completer.completeError(
      _JsWorkerRpcException(code is String ? code : null),
    );
  }

  void _handleCancel(Object? evalId) {
    final current = _activeEvalId;
    if (current == null) return;
    // 只取消匹配的求值；缺 evalId 时按当前求值处理。
    if (evalId is String && evalId != current) return;
    _activeExecution?.cancel(JsStopReason.cancelled);
  }

  void _handleShutdown() {
    if (_stopped) return;
    _stopped = true;
    _handleCancel(null);
    // 关闭时释放缓存的解释器（VM + 库函数），不再跨求值保留。
    _interpreterCache.clear();
    // 关闭接收端口：不再处理新消息。在途求值在 cancel 后由主 isolate 直接
    // kill，本 isolate 不再自行退出（退出句柄由主 isolate 持有）。
    _receivePort.close();
  }

  // ------------------------------------------------------------ RPC 通道

  Future<Object?> callRpc(String method, Object? payload) {
    final rpcId = _nextRpcId++;
    final completer = Completer<Object?>();
    _pendingRpc[rpcId] = completer;
    _mainPort.send(<String, Object?>{
      'type': jsWorkerMsgRpc,
      'evalId': _activeEvalId,
      'rpcId': rpcId,
      'method': method,
      'payload': payload,
    });
    return completer.future;
  }

  /// 无需回复的 RPC 通知（Cookie 写、toast）。同一端口上消息按发送顺序投递，
  /// 因此先发的通知一定先于随后的 `done` 到达主 isolate。
  void notifyRpc(String method, Object? payload) {
    _mainPort.send(<String, Object?>{
      'type': jsWorkerMsgRpc,
      'evalId': _activeEvalId,
      'method': method,
      'payload': payload,
    });
  }

  // ------------------------------------------------------------ 求值

  Future<void> _handleEval(Map<String, Object?> message) async {
    if (_stopped) return;
    final evalIdRaw = message['evalId'];
    if (evalIdRaw is! String || evalIdRaw.isEmpty) return;
    final evalId = evalIdRaw;
    if (_activeEvalId != null) {
      // 串行契约被破坏：不排队、不并发。
      _mainPort.send(<String, Object?>{
        'type': jsWorkerMsgDone,
        'evalId': evalId,
        'ok': false,
        'error': 'busy',
      });
      return;
    }
    _activeEvalId = evalId;
    try {
      final requestRaw = message['request'];
      if (requestRaw is! Map) {
        _sendDone(evalId, ok: false, error: 'protocol');
        return;
      }
      final JsEvalRequest request;
      try {
        request = JsEvalRequest.fromMap(jsWorkerMessageMap(requestRaw));
      } on JsWorkerProtocolException {
        _sendDone(evalId, ok: false, error: 'protocol');
        return;
      }
      final outcome = await _runEvaluation(request, message: message);
      _sendDone(
        evalId,
        ok: true,
        result: _protocolResult(outcome.result),
        partitions: outcome.partitions,
      );
    } on _JsWorkerSeedException {
      // 影子分区播种被拒绝：本次求值直接失败，绝不用残留的旧分区继续求值。
      _sendDone(evalId, ok: false, error: 'seed');
    } catch (_) {
      // 未预期异常一律脱敏：只回固定失败码，不回传原文。
      _sendDone(evalId, ok: false, error: 'worker');
    } finally {
      _activeExecution = null;
      _activeEvalId = null;
      // 在途 RPC 的 Completer 直接丢弃：迟到结果按 rpcId 找不到条目即忽略。
      _pendingRpc.clear();
    }
  }

  Future<_WorkerOutcome> _runEvaluation(
    JsEvalRequest request, {
    required Map<String, Object?> message,
  }) async {
    final context = _contextFrom(request.context);
    final sourceKey = context.sourceKey?.trim() ?? '';
    final seed = _seedShadows(sourceKey, request, message);
    final variableStore =
        _config.capabilities.variableStore && sourceKey.isNotEmpty
        ? JsSourceVariableStore(
            save: (_) async {},
            initial: _variableSeed(message['sourceVariable'], sourceKey),
            maxVariableLength:
                _config.variableMaxLength ?? defaultJsSourceVariableMaxLength,
            maxSources:
                _config.variableMaxSources ?? defaultJsSourceVariableMaxSources,
          )
        : null;
    final loginStore = _config.capabilities.loginStore && sourceKey.isNotEmpty
        ? JsSourceLoginStore(
            save: (_) async {},
            initial: JsSourceLoginSnapshot(
              loginHeaders: _loginSeed(message['sourceLoginHeader'], sourceKey),
              loginInfos: _loginSeed(message['sourceLoginInfo'], sourceKey),
            ),
          )
        : null;
    // 书级变量影子：按 `RuleContext.bookKey` 分区，跨求值保留；每次求值前按
    // 主 isolate 快照重新播种，差量在求值结束回放。
    final bookKey = context.bookKey?.trim() ?? '';
    final bookVariableStore =
        _config.capabilities.bookVariableStore && bookKey.isNotEmpty
        ? JsBookVariableStore(
            save: (_) async {},
            initial: _bookVariableSeedFor(message['bookVariable'], bookKey),
            maxVariableLength:
                _config.bookVariableMaxLength ?? defaultJsBookVariableMaxLength,
            maxBooks:
                _config.bookVariableMaxBooks ?? defaultJsBookVariableMaxBooks,
          )
        : null;
    // 浏览器人机验证宿主：主 isolate 声明支持时（即使没有 WebView 渲染适配器，
    // 例如桌面统一宿主）也注入经 RPC 转发的宿主；与 WebView 复用同一个适配器
    // 实例。主 isolate 未声明支持时保持 null，脚本得到固定的
    // `E_CAPABILITY_UNSUPPORTED`，不会发出无意义的验证 RPC。
    final _RpcSourceWebView? rpcWebView =
        _config.capabilities.webView ||
            _config.browserAwait ||
            _config.capabilities.webViewLoad
        ? _RpcSourceWebView(
            this,
            browserAwaitSupported: _config.browserAwait,
            urlLoadSupported: _config.capabilities.webViewLoad,
          )
        : null;
    // 浏览器界面类宿主：始终注入 RPC 代理（是否支持由主 isolate 的能力位
    // 决定），让脚本得到固定的 `E_CAPABILITY_UNSUPPORTED` 而不是成员缺失。
    final rpcBrowserUi = _RpcSourceBrowserUiHost(
      this,
      supported: _config.capabilities.browserUi,
    );
    final capabilities = _config.capabilities;
    // 宿主桥新参数：只读投影与白名单根目录随请求快照进入 worker，由求值器
    // 直接重建只读配置桥 / 文件桥；回调类能力没有返回值，经无回复 RPC 通知
    // 主 isolate 执行（与 toast / Cookie 写同一通道）。
    final localDirectories = capabilities.localFiles
        ? request.context.jsLocalDirectories
        : const <String>[];
    final evaluator = JsInterpreterEvaluator(
      cookieStore: _config.capabilities.cookieStore
          ? _RpcCookieStore(_cookies, this)
          : null,
      jsHostCache: _config.capabilities.hostCache ? _hostCache : null,
      diskCache: _config.capabilities.diskCache ? _diskCacheFor() : null,
      variableStore: variableStore,
      loginStore: loginStore,
      bookVariableStore: bookVariableStore,
      ruleVariables: _config.capabilities.ruleVariables ? _ruleVariables : null,
      httpClient: _config.capabilities.httpClient
          ? _RpcSourceHttpClient(this)
          : null,
      webView: _config.capabilities.webView ? rpcWebView : null,
      browserAwaitHost: _config.browserAwait ? rpcWebView : null,
      browserUiHost: rpcBrowserUi,
      sourceFormToast: _config.formToast
          ? (text) => _sendToast(text, long: false, form: true)
          : null,
      onToast: _config.toast
          ? (text, {bool? long}) =>
                _sendToast(text, long: long ?? false, form: false)
          : null,
      enableToast: request.options.enableToast,
      enableJsoup: request.options.enableJsoup,
      // worker 级缓存：每次求值新建的求值器共用它，同一书源跨求值复用同一个
      // JS 解释器；求值器的 cleanup（宿主桥、异步宿主）仍按本次求值重建。
      interpreterCache: _interpreterCache,
      jsLocalDirectories: localDirectories,
      readBookConfig: request.context.readBookConfig,
      themeConfig: request.context.themeConfig,
      themeMode: request.context.themeMode,
      deviceId: request.context.deviceId,
      onCopyText: capabilities.copyText
          ? (text) =>
                notifyRpc(jsWorkerRpcCopyText, <String, Object?>{'text': text})
          : null,
      onStartBrowserDp: capabilities.startBrowserDp
          ? (url, title) => notifyRpc(
              jsWorkerRpcStartBrowserDp,
              <String, Object?>{'url': url, 'title': title},
            )
          : null,
      refreshHost: capabilities.refreshHost
          ? (target) => notifyRpc(jsWorkerRpcRefresh, <String, Object?>{
              'target': target.name,
            })
          : null,
      onReGetBook: capabilities.reGetBook
          ? () => notifyRpc(jsWorkerRpcRefreshCallback, <String, Object?>{
              'callback': 'reGetBook',
            })
          : null,
      onRefreshTocUrl: capabilities.refreshTocUrl
          ? () => notifyRpc(jsWorkerRpcRefreshCallback, <String, Object?>{
              'callback': 'refreshTocUrl',
            })
          : null,
    );
    final budgetMs = request.budgetMs > 0 ? request.budgetMs : 1;
    final execution = evaluator.beginExecution(
      budget: Duration(milliseconds: budgetMs),
    );
    _activeExecution = execution;
    // 只记录本次求值期间脚本对影子分区的写入/删除。
    _tracking.reset();
    _tracking.recording = true;
    final JsEvaluationResult result;
    try {
      result = await evaluator.evaluateWithExecution(
        request.script,
        content: request.content,
        context: context,
        execution: execution,
        asTemplate: request.asTemplate,
      );
    } finally {
      _tracking.recording = false;
      _activeExecution = null;
      evaluator.close();
      execution.dispose();
    }
    return _WorkerOutcome(
      result: result,
      partitions: _collectDeltas(
        seed,
        variableStore,
        loginStore,
        bookVariableStore,
      ),
    );
  }

  void _sendToast(String message, {required bool long, required bool form}) {
    notifyRpc(jsWorkerRpcToast, <String, Object?>{
      'message': message,
      'long': long,
      'form': form,
    });
  }

  void _sendDone(
    String evalId, {
    required bool ok,
    JsEvalResult? result,
    Map<String, Object?> partitions = const <String, Object?>{},
    String? error,
  }) {
    final message = <String, Object?>{
      'type': jsWorkerMsgDone,
      'evalId': evalId,
      'ok': ok,
    };
    if (result != null) message['result'] = result.encode();
    if (ok) message['partitions'] = partitions;
    if (error != null) message['error'] = error;
    _mainPort.send(message);
  }

  static JsEvalResult _protocolResult(JsEvaluationResult result) =>
      JsEvalResult(
        values: result.values,
        logs: result.logs,
        diagnostics: result.diagnostics,
      );

  /// [JsWorkerContext] → 供 worker 内求值器使用的 [RuleContext]（只含可直接
  /// 还原的字段；`headers` / `charset` 等不参与 JS 求值）。
  ///
  /// `jsLib` 必须原样还原：worker 内 `JsInterpreterEvaluator` 只在
  /// `context.jsLib` 非空时把书源内联库注入全局作用域。
  ///
  /// `variables` 必须原样还原：搜索 / 发现阶段的 JS 全局 `key` / `page` 取自
  /// `RuleContext.variables` 的同名键，缺失只能回落到缺省值（空串 / "1"）。
  static RuleContext _contextFrom(JsWorkerContext source) => RuleContext(
    baseUrl: source.baseUrl,
    sourceKey: source.sourceKey,
    sourceUrl: source.sourceUrl,
    sourceVariable: source.sourceVariable,
    bookKey: source.bookKey,
    bookVariable: source.bookVariable,
    sourceName: source.sourceName,
    sourceLoginUrl: source.sourceLoginUrl,
    sourceLoginHeader: source.sourceLoginHeader,
    sourceLoginInfo: source.sourceLoginInfo,
    jsLib: source.jsLib,
    sourceHeaders: source.sourceHeaders,
    sourceEnabledCookieJar: source.sourceEnabledCookieJar,
    book: source.book,
    chapter: source.chapter,
    variables: source.variables,
    title: source.title,
    src: source.src,
    nextChapterUrl: source.nextChapterUrl,
    chapters: source.chapters,
    rssArticle: source.rssArticle,
    fromBookInfo: source.fromBookInfo,
    paraIndex: source.paraIndex,
    paraData: source.paraData,
  );

  /// 用请求快照播种影子存储：每次求值前对齐，避免跨求值残留与主 isolate 不一致。
  ///
  /// 返回播种后的基线（差分回放据此只回写本次求值真正改动的键）。任一分区
  /// 播种被拒绝（`replaceSource` / `replaceBucket` 返回 false、磁盘缓存写入
  /// 被容量上限拒绝或快照形状非法）时抛 [_JsWorkerSeedException]：本次求值
  /// 直接失败，绝不沿用上一次求值残留的旧分区。
  _ShadowSeed _seedShadows(
    String sourceKey,
    JsEvalRequest request,
    Map<String, Object?> message,
  ) {
    if (_config.capabilities.cookieStore) {
      // 快照为 null（调用方未提供快照）时同样清空镜像：绝不保留上一次求值
      // 残留的 Cookie。
      _cookies.restoreAll(request.snapshots.cookies ?? const <StoredCookie>[]);
    }
    if (sourceKey.isEmpty) return const _ShadowSeed.empty();
    _dropOtherShadowPartitions(sourceKey);
    final ruleVariables = <String, String>{};
    final hostCache = <String, Object>{};
    final diskCache = <String, Object>{};
    if (_config.capabilities.ruleVariables) {
      // 先清空当前分区再播种：播种被拒绝时绝不能让上一次求值的旧分区继续
      // 充当本分区。
      if (!_ruleVariables.replaceSource(sourceKey, const <String, String>{})) {
        throw const _JsWorkerSeedException();
      }
      final values =
          request.snapshots.ruleVariables ?? const <String, String>{};
      if (!_ruleVariables.replaceSource(sourceKey, values)) {
        throw const _JsWorkerSeedException();
      }
      ruleVariables.addAll(values);
    }
    if (_config.capabilities.hostCache) {
      if (!_hostCache.replaceBucket(sourceKey, const <String, Object?>{})) {
        throw const _JsWorkerSeedException();
      }
      final values = request.snapshots.hostCache ?? const <String, Object>{};
      if (!_hostCache.replaceBucket(sourceKey, values)) {
        throw const _JsWorkerSeedException();
      }
      hostCache.addAll(_hostCache.snapshotFor(sourceKey));
    }
    if (_config.capabilities.diskCache) {
      diskCache.addAll(_seedDiskCache(sourceKey, message['diskCache']));
    }
    final Object? sourceVariableSeed = message['sourceVariable'];
    final Object? sourceLoginHeaderSeed = message['sourceLoginHeader'];
    final Object? sourceLoginInfoSeed = message['sourceLoginInfo'];
    final bookKey = request.context.bookKey?.trim() ?? '';
    final bookVariableSeed = _bookVariableSeedFor(
      message['bookVariable'],
      bookKey,
    );
    return _ShadowSeed(
      sourceKey: sourceKey,
      ruleVariables: ruleVariables,
      hostCache: hostCache,
      diskCache: diskCache,
      sourceVariableOverride: sourceVariableSeed is String,
      sourceVariableValue: sourceVariableSeed is String
          ? sourceVariableSeed
          : null,
      sourceLoginHeaderOverride: sourceLoginHeaderSeed is String,
      sourceLoginHeaderValue: sourceLoginHeaderSeed is String
          ? sourceLoginHeaderSeed
          : null,
      sourceLoginInfoOverride: sourceLoginInfoSeed is String,
      sourceLoginInfoValue: sourceLoginInfoSeed is String
          ? sourceLoginInfoSeed
          : null,
      bookKey: bookKey,
      bookVariableValues: bookKey.isEmpty ? null : bookVariableSeed[bookKey],
    );
  }

  /// 清掉上一次求值留下的其它书源影子分区。
  ///
  /// worker 的影子存储跨求值保留，但只服务当前求值的一个分区；不回收会让
  /// 分区数/总量随书源切换累积，最终导致后续播种被容量上限拒绝。
  void _dropOtherShadowPartitions(String sourceKey) {
    final previous = _shadowSourceKey;
    _shadowSourceKey = sourceKey;
    if (previous == null || previous == sourceKey) return;
    if (_config.capabilities.ruleVariables) {
      _ruleVariables.replaceSource(previous, const <String, String>{});
    }
    if (_config.capabilities.hostCache) {
      _hostCache.replaceBucket(previous, const <String, Object?>{});
    }
    if (_config.capabilities.diskCache) {
      final disk = _diskCacheFor();
      final keys = disk.snapshotFor(previous).keys.toList(growable: false);
      if (keys.isEmpty) return;
      final bridge = disk.bridgeFor(previous, onError: (code, member) {});
      final dynamic deleteKey = bridge['delete'];
      for (final key in keys) {
        deleteKey(key);
      }
    }
  }

  /// 播种磁盘缓存影子：按快照（值 + 剩余 TTL）重建当前分区镜像，并返回基线值。
  ///
  /// 影子未 open，`put` / `delete` 只写内存、不落盘；播种写入不计入脚本写入
  /// 记录（此时 `_tracking.recording` 为 false）。
  Map<String, Object> _seedDiskCache(String sourceKey, Object? rawSeed) {
    final Map<String, JsDiskCacheEntry> entries;
    try {
      entries = decodeJsDiskCacheEntries(rawSeed);
    } on JsWorkerProtocolException {
      throw const _JsWorkerSeedException();
    }
    final disk = _diskCacheFor();
    final codes = <String>[];
    final Map<String, dynamic> bridge = disk.bridgeFor(
      sourceKey,
      onError: (code, member) => codes.add(code),
    );
    final dynamic putKey = bridge['put'];
    final dynamic deleteKey = bridge['delete'];
    final current = disk.snapshotFor(sourceKey);
    for (final key in current.keys) {
      if (!entries.containsKey(key)) deleteKey(key);
    }
    for (final entry in entries.entries) {
      final item = entry.value;
      final ttlMs = item.ttlMs;
      if (ttlMs != null && ttlMs <= 0) continue; // 已过期：不播种
      putKey(entry.key, item.value, ttlMs == null ? null : ttlMs / 1000);
    }
    if (codes.isNotEmpty) throw const _JsWorkerSeedException();
    return disk.snapshotFor(sourceKey);
  }

  /// 收集写回主 isolate 的分区差量：只含本次求值真正改写（`set`）与删除
  /// （`delete`）的键；没有变化的分区不出现在结果里。
  Map<String, Object?> _collectDeltas(
    _ShadowSeed seed,
    JsSourceVariableStore? variableStore,
    JsSourceLoginStore? loginStore,
    JsBookVariableStore? bookVariableStore,
  ) {
    final sourceKey = seed.sourceKey;
    if (sourceKey.isEmpty) return const <String, Object?>{};
    final deltas = <String, Object?>{};
    if (_config.capabilities.ruleVariables) {
      final delta = JsPartitionDelta(
        set: _changedValues(
          seed.ruleVariables,
          _ruleVariables.snapshotFor(sourceKey),
        ),
      );
      if (!delta.isEmpty) deltas['ruleVariables'] = delta.encode();
    }
    if (_config.capabilities.hostCache) {
      final current = _hostCache.snapshotFor(sourceKey);
      final delta = JsPartitionDelta(
        set: _changedValues(seed.hostCache, current),
        deleted: <String>[
          for (final key in _tracking.hostCacheDeletes)
            if (seed.hostCache.containsKey(key) && !current.containsKey(key))
              key,
        ],
      );
      if (!delta.isEmpty) deltas['hostCache'] = delta.encode();
    }
    if (_config.capabilities.diskCache) {
      final current = _diskCacheFor().snapshotFor(sourceKey);
      final setKeys = <String>{
        ..._changedValues(seed.diskCache, current).keys,
        for (final key in _tracking.diskPuts.keys)
          if (current.containsKey(key)) key,
      };
      final set = <String, Object?>{};
      for (final key in setKeys) {
        final value = current[key];
        if (value == null) continue;
        set[key] = JsDiskCacheEntry(
          value: value,
          ttlMs: _remainingTtlMs(_tracking.diskPuts[key]),
        ).encode();
      }
      final delta = JsPartitionDelta(
        set: set,
        deleted: <String>[
          for (final key in _tracking.diskDeletes)
            if (seed.diskCache.containsKey(key) &&
                !current.containsKey(key) &&
                !setKeys.contains(key))
              key,
        ],
      );
      if (!delta.isEmpty) deltas['diskCache'] = delta.encode();
    }
    final variables = variableStore;
    if (variables != null) {
      final override = variables.hasOverride(sourceKey);
      final value = variables.variableFor(sourceKey);
      final changed =
          override != seed.sourceVariableOverride ||
          (override && value != seed.sourceVariableValue);
      if (changed) {
        // 分区存在即表示「本次求值写过书源变量」：值为 null 表示清除覆盖。
        deltas['sourceVariable'] = <String, Object?>{
          'value': override ? value : null,
        };
      }
    }
    final logins = loginStore;
    if (logins != null) {
      final headerOverride = logins.hasLoginHeaderOverride(sourceKey);
      final headerValue = logins.getLoginHeader(sourceKey);
      final headerChanged =
          headerOverride != seed.sourceLoginHeaderOverride ||
          (headerOverride && headerValue != seed.sourceLoginHeaderValue);
      if (headerChanged) {
        // 分区存在即表示「本次求值写过登录请求头」：值为 null 表示清除覆盖。
        deltas['sourceLoginHeader'] = <String, Object?>{
          'value': headerOverride ? headerValue : null,
        };
      }
      final infoOverride = logins.hasLoginInfoOverride(sourceKey);
      final infoValue = logins.getLoginInfo(sourceKey);
      final infoChanged =
          infoOverride != seed.sourceLoginInfoOverride ||
          (infoOverride && infoValue != seed.sourceLoginInfoValue);
      if (infoChanged) {
        // 分区存在即表示「本次求值写过登录信息」：值为 null 表示清除覆盖。
        deltas['sourceLoginInfo'] = <String, Object?>{
          'value': infoOverride ? infoValue : null,
        };
      }
    }
    final bookVariables = bookVariableStore;
    if (bookVariables != null && seed.bookKey.isNotEmpty) {
      final override = bookVariables.hasBook(seed.bookKey);
      final values = bookVariables.variablesFor(seed.bookKey);
      final target = override ? values : null;
      final changed =
          (target != null) != (seed.bookVariableValues != null) ||
          (target != null && !_sameStringMap(target, seed.bookVariableValues));
      if (changed) {
        // 分区存在即表示「本次求值写过书级变量」：variables 为 null 表示该书
        // 的变量已全部删除（主侧回放时整书清空）。
        deltas['bookVariable'] = <String, Object?>{
          'bookKey': seed.bookKey,
          'variables': target == null
              ? null
              : <String, Object?>{
                  for (final entry in target.entries) entry.key: entry.value,
                },
        };
      }
    }
    return deltas;
  }

  /// 主 isolate 播种的书级变量映射（`bookKey` → 变量映射）；无覆盖或形状
  /// 非法时返回空映射（不播种，回放据此区分「无覆盖」与「变量全部删除」）。
  static Map<String, Map<String, String>> _bookVariableSeedFor(
    Object? raw,
    String bookKey,
  ) {
    if (bookKey.isEmpty) return const <String, Map<String, String>>{};
    final values = _bookVariableSeedValues(raw);
    if (values == null || values.isEmpty) {
      return const <String, Map<String, String>>{};
    }
    return <String, Map<String, String>>{bookKey: values};
  }

  /// 解析主 isolate 播种的变量映射；形状非法时返回 null。
  static Map<String, String>? _bookVariableSeedValues(Object? raw) {
    if (raw is! Map) return null;
    final values = <String, String>{};
    for (final entry in raw.entries) {
      final name = entry.key;
      final value = entry.value;
      if (name is String && name.trim().isNotEmpty && value is String) {
        values[name] = value;
      }
    }
    return values;
  }

  /// 两个字符串映射是否完全一致（null 与空映射不视为相同）。
  static bool _sameStringMap(Map<String, String>? a, Map<String, String>? b) {
    if (a == null || b == null) return false;
    if (a.length != b.length) return false;
    for (final entry in a.entries) {
      if (b[entry.key] != entry.value) return false;
    }
    return true;
  }

  static Map<String, Object?> _changedValues(
    Map<String, Object> base,
    Map<String, Object> current,
  ) {
    final changed = <String, Object?>{};
    current.forEach((key, value) {
      if (base[key] == value) return;
      changed[key] = value;
    });
    return changed;
  }

  /// 剩余 TTL（毫秒）；`put` 未记录或无过期时返回 null（表示不过期）。
  static int? _remainingTtlMs(_DiskPutRecord? record) {
    final expiresAtMs = record?.expiresAtMs;
    if (expiresAtMs == null) return null;
    final remaining = expiresAtMs - DateTime.now().millisecondsSinceEpoch;
    return remaining > 0 ? remaining : 1;
  }

  /// 书源变量初值：只有主 isolate 存在覆盖条目时才播种，避免把「无覆盖」误
  /// 当成覆盖写回（回放据此比较 override 与值）。
  static Map<String, String> _variableSeed(Object? raw, String sourceKey) {
    if (raw is! String) return const <String, String>{};
    return <String, String>{sourceKey: raw};
  }

  /// 登录态初值：只有主 isolate 存在覆盖条目时才播种，避免把「无覆盖」误
  /// 当成覆盖写回（回放据此比较 override 与值）。
  static Map<String, String> _loginSeed(Object? raw, String sourceKey) {
    if (raw is! String) return const <String, String>{};
    return <String, String>{sourceKey: raw};
  }

  JsDiskCache _diskCacheFor() => _diskCache ??= _RecordingDiskCache(
    directory: Directory(
      '${Directory.systemTemp.path}'
      '${Platform.pathSeparator}legado_cross_js_worker_cache',
    ),
    tracking: _tracking,
  );
}

/// worker 内的求值结果：字符串结果 + 待主 isolate 回放的分区快照。
class _WorkerOutcome {
  const _WorkerOutcome({required this.result, required this.partitions});

  final JsEvaluationResult result;
  final Map<String, Object?> partitions;
}

// ------------------------------------------------------------------ RPC 代理

/// worker 侧 RPC 失败（只携带可选固定错误码，不含任何输入原文）。
class _JsWorkerRpcException implements Exception {
  const _JsWorkerRpcException(this.code);

  /// 固定错误码（如 `SourceWebViewErrorCode` 常量）；未知时为 null。
  final String? code;

  @override
  String toString() => 'JsWorkerRpcException';
}

/// 经 RPC 转发到主 isolate 的 `SourceHttpClient`。
class _RpcSourceHttpClient implements SourceHttpClient {
  _RpcSourceHttpClient(this._worker);

  final _JsWorker _worker;

  @override
  Future<SourceResponse> send(SourceRequest request) async {
    final value = await _worker.callRpc(
      jsWorkerRpcHttp,
      encodeSourceRequest(request),
    );
    if (value is! Map) throw const _JsWorkerRpcException(null);
    return decodeSourceResponse(jsWorkerMessageMap(value));
  }

  @override
  void close() {} // RPC 代理不持有共享客户端。
}

/// Cookie 影子存储：读取走 worker 本地镜像，写入同时镜像到本地并发 RPC 通知
/// 主 isolate 的真实存储。
class _RpcCookieStore implements CookieStore {
  _RpcCookieStore(this._delegate, this._worker);

  final InMemoryCookieStore _delegate;
  final _JsWorker _worker;

  @override
  String? getCookieHeader(String url) => _delegate.getCookieHeader(url);

  @override
  void saveFromResponse(String url, List<String> setCookieHeaders) {
    _delegate.saveFromResponse(url, setCookieHeaders);
    _worker.notifyRpc(jsWorkerRpcCookieWrite, <String, Object?>{
      'url': url,
      'headers': List<Object?>.of(setCookieHeaders),
    });
  }

  @override
  void replaceCookies(String url, List<String> setCookieHeaders) {
    _delegate.replaceCookies(url, setCookieHeaders);
    _worker.notifyRpc(jsWorkerRpcCookieReplace, <String, Object?>{
      'url': url,
      'headers': List<Object?>.of(setCookieHeaders),
    });
  }

  @override
  void clear(String url) {
    _delegate.clear(url);
    _worker.notifyRpc(jsWorkerRpcCookieClear, <String, Object?>{'url': url});
  }
}

/// 经 RPC 转发到主 isolate 的 WebView 适配器（同时实现浏览器人机验证宿主）。
class _RpcSourceWebView
    implements SourceWebView, SourceBrowserAwaitHost, SourceWebViewUrlLoader {
  _RpcSourceWebView(
    this._worker, {
    required this.browserAwaitSupported,
    required this.urlLoadSupported,
  });

  final _JsWorker _worker;

  /// 主 isolate 适配器是否支持 `java.startBrowserAwait`。
  final bool browserAwaitSupported;

  /// 主 isolate 适配器是否支持联网加载（`webViewGetSource` 等）。
  final bool urlLoadSupported;

  @override
  bool get isSupported => true;

  @override
  bool get supportsBrowserAwait => browserAwaitSupported;

  @override
  bool get supportsUrlLoad => urlLoadSupported;

  @override
  Future<SourceWebViewResult> render(SourceWebViewRequest request) async {
    final Object? value;
    try {
      value = await _worker.callRpc(jsWorkerRpcWebView, <String, Object?>{
        'html': request.html,
        'baseUrl': request.baseUrl,
        'script': request.script,
        'timeoutMs': request.timeout.inMilliseconds,
      });
    } on _JsWorkerRpcException catch (error) {
      throw SourceWebViewException(
        error.code ?? SourceWebViewErrorCode.renderFailed,
        'worker rpc',
      );
    } on TimeoutException {
      // 主 isolate 侧 RPC 超时：按 WebView 超时错误降级（可重试），不落成
      // 普通脚本异常。
      throw const SourceWebViewException(
        SourceWebViewErrorCode.timeout,
        'worker rpc',
      );
    }
    final map = jsWorkerMessageMap(value);
    final html = map['html'];
    if (html is! String) {
      throw const SourceWebViewException(
        SourceWebViewErrorCode.invalidResponse,
        'worker rpc',
      );
    }
    final resultValue = map['result'];
    return SourceWebViewResult(
      html: html,
      result: resultValue is String ? resultValue : null,
    );
  }

  @override
  Future<SourceBrowserAwaitResult> openBrowserAwait(
    SourceBrowserAwaitRequest request,
  ) async {
    final Object? value;
    try {
      value = await _worker.callRpc(jsWorkerRpcBrowserAwait, <String, Object?>{
        'url': request.url,
        'title': request.title,
        'timeoutMs': request.timeout.inMilliseconds,
      });
    } on _JsWorkerRpcException catch (error) {
      throw SourceWebViewException(
        error.code ?? SourceWebViewErrorCode.browserUnavailable,
        'worker rpc',
      );
    } on TimeoutException {
      throw const SourceWebViewException(
        SourceWebViewErrorCode.timeout,
        'worker rpc',
      );
    }
    final map = jsWorkerMessageMap(value);
    final cookieHeader = map['cookieHeader'];
    return SourceBrowserAwaitResult(
      cookieHeader: cookieHeader is String ? cookieHeader : null,
    );
  }

  @override
  void cancelBrowserAwait() {}

  @override
  Future<SourceWebViewLoadResult> loadUrl(
    SourceWebViewLoadRequest request,
  ) async {
    final Object? value;
    try {
      value = await _worker.callRpc(jsWorkerRpcWebViewLoad, <String, Object?>{
        'url': request.url,
        'script': request.script,
        'cacheFirst': request.cacheFirst,
        'timeoutMs': request.timeout.inMilliseconds,
      });
    } on _JsWorkerRpcException catch (error) {
      throw SourceWebViewException(
        error.code ?? SourceWebViewErrorCode.renderFailed,
        'worker rpc',
      );
    } on TimeoutException {
      throw const SourceWebViewException(
        SourceWebViewErrorCode.timeout,
        'worker rpc',
      );
    }
    final map = jsWorkerMessageMap(value);
    final html = map['html'];
    if (html is! String) {
      throw const SourceWebViewException(
        SourceWebViewErrorCode.invalidResponse,
        'worker rpc',
      );
    }
    final overrideUrl = map['overrideUrl'];
    final resultValue = map['result'];
    return SourceWebViewLoadResult(
      html: html,
      overrideUrl: overrideUrl is String ? overrideUrl : null,
      result: resultValue is String ? resultValue : null,
    );
  }

  @override
  void close() {} // 共享适配器由主 isolate 持有，worker 不关闭它。
}

/// 经 RPC 转发到主 isolate 的浏览器界面类宿主。
class _RpcSourceBrowserUiHost implements SourceBrowserUiHost {
  _RpcSourceBrowserUiHost(this._worker, {required this.supported});

  final _JsWorker _worker;

  /// 主 isolate 是否声明接入浏览器界面类宿主。
  final bool supported;

  @override
  bool get supportsBrowserUi => supported;

  @override
  Future<void> showBrowser(SourceBrowserUiRequest request) =>
      _call(request.action, request.url, request.title);

  @override
  Future<void> openUrl(SourceBrowserUiRequest request) =>
      _call(request.action, request.url, request.title);

  @override
  Future<void> openVideoPlayer(SourceBrowserUiRequest request) =>
      _call(request.action, request.url, request.title);

  Future<void> _call(
    SourceBrowserUiAction action,
    String url,
    String title,
  ) async {
    try {
      await _worker.callRpc(jsWorkerRpcBrowserUi, <String, Object?>{
        'action': action.name,
        'url': url,
        'title': title,
      });
    } on _JsWorkerRpcException catch (error) {
      throw SourceWebViewException(
        error.code ?? SourceWebViewErrorCode.browserUnavailable,
        'worker rpc',
      );
    } on TimeoutException {
      throw const SourceWebViewException(
        SourceWebViewErrorCode.timeout,
        'worker rpc',
      );
    }
  }
}
