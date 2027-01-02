/// Legado `java.cacheFile(url, saveTime)` / `java.cacheContent(url, content)`。
///
/// 契约（当前实现策略，非上游源码复制）：
/// - 两个成员都只在显式注入 [JsDiskCache] 时可用：未注入时成员仍存在，
///   但上报 `E_CAPABILITY_UNSUPPORTED` 并返回空串 / null，不伪造本地路径。
/// - 文件落在 [JsDiskCache.directory] 目录下，文件名由 URL 的 64 位哈希生成
///   （固定前缀 + 哈希 + 固定后缀），不含路径分隔符与 URL 原文，无法越出缓存
///   目录；与 `cache.*` 分区文件（`js_cache_` 前缀）互不混淆。
/// - `cacheFile(url, saveTime)`：`saveTime` 单位为小时；省略、`0` 或负数表示
///   不过期，正数表示缓存文件自写入起在该小时数内有效（按文件 mtime 判断）。
///   命中时直接返回本地绝对路径；未命中时经 [JsHttpBridge] 的受限 GET
///   （公网 HTTP(S)、逐跳重定向校验、超时与响应大小上限）拉取并原子写入
///   （先写 `.tmp` 再 `rename`），返回本地路径。单文件超过 [maxFileBytes]
///   按 `E_RESOURCE_LIMIT` 拒绝并返回空串。
/// - `cacheContent(url, content)`：把文本内容同步写入与 `cacheFile` 相同的
///   缓存文件位置（原子替换），返回本地路径；`content` 必须是字符串且 UTF-8
///   字节数不超过 [maxContentBytes]，超限按 `E_RESOURCE_LIMIT` 拒绝并返回
///   null。
/// - 每次求值最多调用 [maxCallsPerEvaluation] 次（`cacheFile` 与
///   `cacheContent` 合计），超限按 `E_RESOURCE_LIMIT` 拒绝。
/// - 脱敏诊断：`onError` 只收到 `(错误码, 固定成员名)`，不含 URL、内容或
///   底层异常文本；网络失败映射为 HTTP 诊断码，写盘失败为 `E_STORAGE`。
/// - `cacheFile` 返回 Promise（异步下载）；模板 `{{...}}` 与旧式同步写法由
///   求值器自动 `await` 包装。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../contracts/rule_engine.dart';
import '../contracts/source_http_client.dart';
import 'js_disk_cache.dart';
import 'js_execution_context.dart';
import 'js_http_bridge.dart';

class JsJavaCacheBridge {
  JsJavaCacheBridge({
    required this.execution,
    required this.onError,
    this.diskCache,
    this.httpBridge,
    DateTime Function()? clock,
    this.maxFileBytes = defaultMaxFileBytes,
    this.maxContentBytes = defaultMaxContentBytes,
    this.maxCallsPerEvaluation = defaultMaxCallsPerEvaluation,
    this.maxUrlLength = defaultMaxUrlLength,
  }) : _clock = clock ?? DateTime.now;

  /// 单个缓存文件的最大字节数（与 HTTP 桥默认响应上限一致）。
  static const int defaultMaxFileBytes = 2 * 1024 * 1024;

  /// `cacheContent` 单个文本内容的最大 UTF-8 字节数。
  static const int defaultMaxContentBytes = 1024 * 1024;

  /// 每次求值允许的 `cacheFile` / `cacheContent` 调用总次数。
  static const int defaultMaxCallsPerEvaluation = 16;

  /// 单个 URL 的最大长度（字符）。
  static const int defaultMaxUrlLength = 8192;

  /// `saveTime` 允许的最大小时数（约一年）。
  static const int maxSaveTimeHours = 24 * 365;

  /// 本次求值的共享执行预算。
  final JsExecutionContext execution;

  /// 脱敏诊断回调：只收到 `(错误码, 固定成员名)`。
  final void Function(String code, String member) onError;

  /// 缓存文件所在目录来源；为 null 时两个成员按 `E_CAPABILITY_UNSUPPORTED` 拒绝。
  final JsDiskCache? diskCache;

  /// 本次求值的受限 HTTP 桥；为 null 时 `cacheFile` 无法下载新内容。
  final JsHttpBridge? httpBridge;
  final DateTime Function() _clock;
  final int maxFileBytes;
  final int maxContentBytes;
  final int maxCallsPerEvaluation;
  final int maxUrlLength;

  int _calls = 0;
  bool _closed = false;

  /// 是否已调用 [close]。
  bool get isClosed => _closed;

  /// 结束本次求值：之后调用按取消拒绝，不再发起下载。
  void close() {
    _closed = true;
  }

  /// 构造 `java` 对象上可合并的成员表：`cacheFile` / `cacheContent`。
  Map<String, dynamic> bridgeFor() => <String, dynamic>{
    'cacheFile': cacheFile,
    'cacheContent': cacheContent,
  };

  /// `java.cacheFile(url, saveTime)`：返回缓存文件本地路径（失败返回空串）。
  Future<String> cacheFile(List<Object?> args) async {
    execution.checkActive();
    if (_closed) return '';
    if (!_beginCall('cacheFile')) return '';
    final disk = diskCache;
    if (disk == null) {
      onError(RuleDiagnosticCode.capabilityUnsupported, 'cacheFile');
      return '';
    }
    final url = _validUrl(args.isNotEmpty ? args[0] : null);
    if (url == null) {
      onError(RuleDiagnosticCode.jsException, 'cacheFile');
      return '';
    }
    final Duration? ttl;
    if (args.length > 2) {
      onError(RuleDiagnosticCode.jsException, 'cacheFile');
      return '';
    }
    if (args.length == 2) {
      final resolved = _resolveSaveTime(args[1]);
      if (resolved == null) {
        onError(RuleDiagnosticCode.jsException, 'cacheFile');
        return '';
      }
      ttl = resolved;
    } else {
      ttl = null;
    }
    final file = _fileFor(disk.directory, url);
    try {
      if (await file.exists()) {
        if (ttl == null || ttl <= Duration.zero) return file.path;
        final modified = (await file.stat()).modified;
        if (_clock().difference(modified) < ttl) return file.path;
      }
    } catch (_) {
      onError(RuleDiagnosticCode.storage, 'cacheFile');
      return '';
    }
    final bridge = httpBridge;
    if (bridge == null) {
      onError(RuleDiagnosticCode.capabilityUnsupported, 'cacheFile');
      return '';
    }
    final Uri target;
    try {
      target = bridge.resolve(url);
    } on JsHttpBridgeException catch (error) {
      onError(error.diagnosticCode, 'cacheFile');
      return '';
    }
    final SourceResponse response;
    try {
      response = await bridge.fetch(target);
    } on JsHttpBridgeException catch (error) {
      onError(error.diagnosticCode, 'cacheFile');
      return '';
    } catch (_) {
      onError(RuleDiagnosticCode.http, 'cacheFile');
      return '';
    }
    if (!response.isSuccess) {
      onError(RuleDiagnosticCode.http, 'cacheFile');
      return '';
    }
    final List<int> bytes;
    try {
      bytes = response.bodyBytes ?? utf8.encode(response.body);
    } catch (_) {
      onError(RuleDiagnosticCode.http, 'cacheFile');
      return '';
    }
    if (bytes.length > maxFileBytes) {
      onError(RuleDiagnosticCode.resourceLimit, 'cacheFile');
      return '';
    }
    try {
      await disk.directory.create(recursive: true);
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(file.path);
      return file.path;
    } catch (_) {
      onError(RuleDiagnosticCode.storage, 'cacheFile');
      return '';
    }
  }

  /// `java.cacheContent(url, content)`：写入正文缓存，返回本地路径或 null。
  dynamic cacheContent([dynamic urlArg, dynamic contentArg]) {
    if (_closed) return null;
    if (!_beginCall('cacheContent')) return null;
    final disk = diskCache;
    if (disk == null) {
      onError(RuleDiagnosticCode.capabilityUnsupported, 'cacheContent');
      return null;
    }
    final url = _validUrl(urlArg);
    if (url == null || contentArg is! String) {
      onError(RuleDiagnosticCode.jsException, 'cacheContent');
      return null;
    }
    final content = contentArg;
    final bytes = utf8.encode(content);
    if (bytes.length > maxContentBytes) {
      onError(RuleDiagnosticCode.resourceLimit, 'cacheContent');
      return null;
    }
    try {
      final directory = disk.directory;
      directory.createSync(recursive: true);
      final file = _fileFor(directory, url);
      final tmp = File('${file.path}.tmp');
      tmp.writeAsBytesSync(bytes, flush: true);
      tmp.renameSync(file.path);
      return file.path;
    } catch (_) {
      onError(RuleDiagnosticCode.storage, 'cacheContent');
      return null;
    }
  }

  // ---------------------------------------------------------------- 工具

  bool _beginCall(String member) {
    if (_calls >= maxCallsPerEvaluation) {
      onError(RuleDiagnosticCode.resourceLimit, member);
      return false;
    }
    _calls++;
    return true;
  }

  String? _validUrl(dynamic raw) {
    if (raw is! String) return null;
    final url = raw.trim();
    if (url.isEmpty || url.length > maxUrlLength) return null;
    for (var index = 0; index < url.length; index++) {
      final code = url.codeUnitAt(index);
      if (code < 0x20 || code == 0x7f) return null;
    }
    return url;
  }

  /// 解析 `saveTime`（小时）：null/省略/0/负数表示不过期（返回零时长），
  /// 非法类型、非有限数或超出上限返回 null。
  Duration? _resolveSaveTime(dynamic raw) {
    if (raw == null) return Duration.zero;
    if (raw is! num || !raw.isFinite) return null;
    if (raw <= 0) return Duration.zero;
    if (raw > maxSaveTimeHours) return null;
    return Duration(milliseconds: (raw * 3600 * 1000).round());
  }

  File _fileFor(Directory directory, String url) {
    final name = JsDiskCache.cacheFileNameFor(url);
    return File('${directory.path}${Platform.pathSeparator}$name');
  }
}
