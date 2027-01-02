/// JS 宿主 `java.*` 受限本地文件桥。
///
/// 契约（当前实现策略，非上游源码复制；与 Legado 的差异在此记录）：
/// - 成员：`getFile(path)`、`readTxtFile(path[, charset])`、`readFile(path[,
///   charset])`、`deleteFile(path)` 四个同步成员（`dart:io` 同步文件 API），
///   以及异步成员 `downloadFile(url, path)`（由求值器经异步宿主绑定为
///   Promise，网络下载复用本次求值的受限 HTTP 桥）。
/// - 能力位：构造时传入白名单根目录（[allowedDirectories]）或显式 `enabled`；
///   无根目录 / 显式关闭时所有成员上报 `E_CAPABILITY_UNSUPPORTED` 并返回
///   null（`deleteFile` 返回 false，`downloadFile` 返回空串），不降级为任意
///   文件访问。`downloadFile` 另需注入本次求值的受限 HTTP 桥 [httpBridge]，
///   缺失（无安全上下文）时同样按 `E_CAPABILITY_UNSUPPORTED` 拒绝，不降级为
///   无校验网络访问。求值器默认注入关闭态桥，脚本调用不会抛 ReferenceError。
/// - 路径校验：见 [JsLocalPathSandbox]——只允许白名单根目录内路径（相对路径
///   按第一个根目录解析），拒绝空路径、超长路径、控制字符与任何 `..` 段
///   （`E_PERMISSION_DENIED`），并做最近存在祖先的真实路径包含校验防符号
///   链接逃逸。目标不存在时 `getFile` / `readTxtFile` / `readFile` 返回
///   null（不报诊断）；目录不能当文件读。
/// - 大小校验（原子拒绝、不截断）：读入字节数上限 [maxReadBytes]（默认
///   8 MiB）、文本字符数上限 [maxTextChars]（默认 2 MiB）、下载写入字节数
///   上限 [maxWriteBytes]（默认 8 MiB），超限上报 `E_RESOURCE_LIMIT`。
/// - `getFile(path)`：单参 String，返回 0–255 无符号字节的 JS 数组（与
///   `java.base64DecodeToByteArray` 同一表示口径，**不是 Java 有符号
///   `byte[]`**）。
/// - `readTxtFile(path[, charset])` / `readFile(path[, charset])`：单参或
///   两参，第二参为可选字符集名（`utf-8`、`gbk`、`gb2312`、`big5` 等，经
///   `CharsetDecoder` 解码；未提供时按 BOM / `<meta charset>` 自动检测，
///   默认 UTF-8）。两者采用同一读取与解码语义，保留两个名字以兼容书源。
/// - `deleteFile(path)`：单参，仅删除白名单内的普通文件（目录按
///   `E_PERMISSION_DENIED` 拒绝），成功返回 true；目标不存在返回 false。
/// - `downloadFile(url, path)`：两参 String，异步实现（返回 Promise）。`url`
///   经本次求值的 [JsHttpBridge] 校验并拉取：只允许公网 HTTP(S) 目标（私网 /
///   本机 / userinfo / 控制字符 / 畸形地址拒绝），逐跳重定向校验、桥默认超时、
///   单次求值请求预算与响应体大小上限全部沿用；目标 `path` 仍走同一白名单
///   校验，下载写入字节数另受 [maxWriteBytes] 限制（超限 `E_RESOURCE_LIMIT`）。
///   成功返回规范化后的本地绝对路径字符串，失败返回空串并只上报脱敏诊断
///   （不含 URL、路径与异常原文）；写入按「临时文件 + rename」原子替换（见
///   [writeDownloadedBytes]）。
/// - 所有拒绝只上报 `(错误码, 固定成员名)`，成员名为上面五个固定名，不含
///   路径、URL、文件内容或平台异常文本；多余实参按 `E_CAPABILITY_UNSUPPORTED`
///   拒绝。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../contracts/rule_engine.dart';
import '../contracts/source_http_client.dart';
import 'charset_decoder.dart';
import 'js_execution_context.dart';
import 'js_http_bridge.dart';
import 'js_local_path_sandbox.dart';

const Object _unset = Object();

/// 受限本地文件桥：白名单根目录 + 路径穿越 / 大小校验 + 能力位。
class JsFileBridge {
  JsFileBridge({
    Iterable<String> allowedDirectories = const <String>[],
    this.enabled = true,
    this.maxPathLength = JsLocalPathSandbox.defaultMaxPathLength,
    this.maxReadBytes = defaultMaxReadBytes,
    this.maxWriteBytes = defaultMaxWriteBytes,
    this.maxTextChars = defaultMaxTextChars,
    this.httpBridge,
    this.execution,
  }) : _sandbox = JsLocalPathSandbox(
         allowedDirectories,
         maxPathLength: maxPathLength,
       );

  /// 关闭态桥：所有成员按 `E_CAPABILITY_UNSUPPORTED` 拒绝。
  factory JsFileBridge.disabled() => JsFileBridge(enabled: false);

  /// 默认单次读取字节数上限（8 MiB）。
  static const int defaultMaxReadBytes = 8 * 1024 * 1024;

  /// 默认单次下载写入字节数上限（8 MiB）。
  static const int defaultMaxWriteBytes = 8 * 1024 * 1024;

  /// 默认单次文本输出字符数上限（2 MiB 字符）。
  static const int defaultMaxTextChars = 2 * 1024 * 1024;

  /// JS 侧成员名（诊断与错误文案只使用这些固定名）。
  static const String memberGetFile = 'getFile';
  static const String memberReadTxtFile = 'readTxtFile';
  static const String memberReadFile = 'readFile';
  static const String memberDeleteFile = 'deleteFile';
  static const String memberDownloadFile = 'downloadFile';

  final JsLocalPathSandbox _sandbox;
  final bool enabled;
  final int maxPathLength;
  final int maxReadBytes;
  final int maxWriteBytes;
  final int maxTextChars;

  /// 本次求值的受限 HTTP 桥（`downloadFile` 的网络能力来源）；为 null 时
  /// `downloadFile` 按 `E_CAPABILITY_UNSUPPORTED` 拒绝，不降级为无校验下载。
  final JsHttpBridge? httpBridge;

  /// 本次求值的共享执行预算；为 null 时不做执行停止检查。
  final JsExecutionContext? execution;

  /// 能力位是否可用：显式开启且至少有一个合法白名单根目录。
  bool get isEnabled => enabled && _sandbox.hasRoots;

  /// 白名单根目录（规范化，只读）。
  List<String> get allowedDirectories => _sandbox.roots;

  /// 构造 `java` 对象上的四个同步成员；[onError] 只收到 `(错误码, 成员名)`。
  ///
  /// 异步成员 `downloadFile` 不在此表内，由求值器经异步宿主绑定到
  /// [downloadFile]（返回 Promise），成员名仍为 [memberDownloadFile]。
  Map<String, dynamic> buildMembers({
    required void Function(String code, String member) onError,
  }) {
    dynamic getFileMember([
      dynamic path = _unset,
      dynamic b = _unset,
      dynamic c = _unset,
      dynamic d = _unset,
    ]) {
      const member = memberGetFile;
      if (!_ready(member, onError, <dynamic>[b, c, d])) return null;
      final resolved = _resolveStringArg(
        path,
        member: member,
        onError: onError,
      );
      if (resolved == null) return null;
      final file = File(resolved);
      if (_typeOf(resolved) != FileSystemEntityType.file) return null;
      try {
        final length = file.lengthSync();
        if (length > maxReadBytes) {
          onError(RuleDiagnosticCode.resourceLimit, member);
          return null;
        }
        final bytes = file.readAsBytesSync();
        if (bytes.length > maxReadBytes) {
          onError(RuleDiagnosticCode.resourceLimit, member);
          return null;
        }
        return List<int>.unmodifiable(bytes);
      } on Object {
        onError(RuleDiagnosticCode.storage, member);
        return null;
      }
    }

    dynamic readTextMember(
      String member,
      dynamic path,
      dynamic charsetArg,
      List<dynamic> trailing,
      void Function(String code, String member) onError,
    ) {
      if (!_ready(member, onError, trailing)) return null;
      final resolved = _resolveStringArg(
        path,
        member: member,
        onError: onError,
      );
      if (resolved == null) return null;
      if (_typeOf(resolved) != FileSystemEntityType.file) return null;
      String? charsetName;
      if (!identical(charsetArg, _unset)) {
        if (charsetArg is! String) {
          onError(RuleDiagnosticCode.jsException, member);
          return null;
        }
        final charsetText = charsetArg.trim();
        if (charsetText.length > 64) {
          onError(RuleDiagnosticCode.resourceLimit, member);
          return null;
        }
        if (charsetText.isNotEmpty) charsetName = charsetText;
      }
      final Uint8List bytes;
      try {
        final file = File(resolved);
        final length = file.lengthSync();
        if (length > maxReadBytes) {
          onError(RuleDiagnosticCode.resourceLimit, member);
          return null;
        }
        bytes = file.readAsBytesSync();
      } on Object {
        onError(RuleDiagnosticCode.storage, member);
        return null;
      }
      if (bytes.length > maxReadBytes) {
        onError(RuleDiagnosticCode.resourceLimit, member);
        return null;
      }
      final decoded = CharsetDecoder.decode(
        bytes,
        explicitCharset: charsetName,
      ).text;
      if (decoded.length > maxTextChars) {
        onError(RuleDiagnosticCode.resourceLimit, member);
        return null;
      }
      return decoded;
    }

    dynamic readTxtFileMember([
      dynamic path = _unset,
      dynamic charset = _unset,
      dynamic c = _unset,
      dynamic d = _unset,
    ]) {
      return readTextMember(
        memberReadTxtFile,
        path,
        charset,
        <dynamic>[c, d],
        onError,
      );
    }

    dynamic readFileMember([
      dynamic path = _unset,
      dynamic charset = _unset,
      dynamic c = _unset,
      dynamic d = _unset,
    ]) {
      return readTextMember(
        memberReadFile,
        path,
        charset,
        <dynamic>[c, d],
        onError,
      );
    }

    dynamic deleteFileMember([
      dynamic path = _unset,
      dynamic b = _unset,
      dynamic c = _unset,
      dynamic d = _unset,
    ]) {
      const member = memberDeleteFile;
      if (!_ready(member, onError, <dynamic>[b, c, d])) return false;
      final resolved = _resolveStringArg(
        path,
        member: member,
        onError: onError,
      );
      if (resolved == null) return false;
      final type = _typeOf(resolved);
      if (type == FileSystemEntityType.notFound) return false;
      if (type != FileSystemEntityType.file) {
        onError(RuleDiagnosticCode.permissionDenied, member);
        return false;
      }
      try {
        File(resolved).deleteSync();
        return true;
      } on Object {
        onError(RuleDiagnosticCode.storage, member);
        return false;
      }
    }

    return <String, dynamic>{
      memberGetFile: getFileMember,
      memberReadTxtFile: readTxtFileMember,
      memberReadFile: readFileMember,
      memberDeleteFile: deleteFileMember,
    };
  }

  /// `java.downloadFile(url, path)`：经受限 HTTP 桥下载到白名单内路径。
  ///
  /// 作为 `JsAsyncHandler` 由求值器经异步宿主绑定（JS 侧返回 Promise）：
  /// 成功返回规范化后的本地绝对路径字符串，任何失败都通过 [onError] 上报
  /// 脱敏诊断并返回空串。`url` 走 [JsHttpBridge.resolve] 的公网 / 无 userinfo /
  /// 长度与控制字符校验，响应经 [JsHttpBridge.fetch] 的逐跳重定向校验、默认
  /// 超时、请求预算与响应体大小上限；下载字节数另受 [maxWriteBytes] 限制。
  /// 目标路径在发起网络请求前先经白名单沙盒校验（越界立即拒绝、不出网），
  /// 写入复用 [writeDownloadedBytes] 的临时文件 + rename 原子替换。
  Future<String> downloadFile(
    List<Object?> args, {
    required void Function(String code, String member) onError,
  }) async {
    const member = memberDownloadFile;
    execution?.checkActive();
    if (!isEnabled) {
      onError(RuleDiagnosticCode.capabilityUnsupported, member);
      return '';
    }
    if (args.length > 2) {
      onError(RuleDiagnosticCode.capabilityUnsupported, member);
      return '';
    }
    if (args.length < 2) {
      onError(RuleDiagnosticCode.jsException, member);
      return '';
    }
    final rawUrl = args[0];
    final rawPath = args[1];
    if (rawUrl is! String || rawPath is! String) {
      onError(RuleDiagnosticCode.jsException, member);
      return '';
    }
    // 先校验目标路径：越界 / 非法路径直接拒绝，不发起任何网络请求。
    final resolvedPath = _resolveStringArg(
      rawPath,
      member: member,
      onError: onError,
    );
    if (resolvedPath == null) return '';
    final bridge = httpBridge;
    if (bridge == null) {
      onError(RuleDiagnosticCode.capabilityUnsupported, member);
      return '';
    }
    final Uri target;
    try {
      target = bridge.resolve(rawUrl);
    } on JsHttpBridgeException catch (error) {
      onError(error.diagnosticCode, member);
      return '';
    }
    final SourceResponse response;
    try {
      response = await bridge.fetch(target);
    } on JsHttpBridgeException catch (error) {
      onError(error.diagnosticCode, member);
      return '';
    } catch (_) {
      onError(RuleDiagnosticCode.http, member);
      return '';
    }
    if (!response.isSuccess) {
      onError(RuleDiagnosticCode.http, member);
      return '';
    }
    final List<int> bytes;
    try {
      bytes = response.bodyBytes ?? utf8.encode(response.body);
    } catch (_) {
      onError(RuleDiagnosticCode.http, member);
      return '';
    }
    final written = writeDownloadedBytes(
      resolvedPath,
      bytes,
      onError: onError,
      member: member,
    );
    return written ?? '';
  }

  /// 校验并写入下载结果（供求值器的异步 `downloadFile` 使用）。
  ///
  /// 返回规范化后的目标路径；失败通过 [onError] 上报并返回 null。写入按
  /// `先写临时文件再 rename` 进行，避免半截文件；父目录在沙盒内按需创建。
  String? writeDownloadedBytes(
    String rawPath,
    List<int> bytes, {
    required void Function(String code, String member) onError,
    String member = memberDownloadFile,
  }) {
    if (!isEnabled) {
      onError(RuleDiagnosticCode.capabilityUnsupported, member);
      return null;
    }
    final resolved = _sandbox.resolve(
      rawPath,
      member: member,
      onError: onError,
    );
    if (resolved == null) return null;
    if (bytes.length > maxWriteBytes) {
      onError(RuleDiagnosticCode.resourceLimit, member);
      return null;
    }
    if (_typeOf(resolved) == FileSystemEntityType.directory) {
      onError(RuleDiagnosticCode.permissionDenied, member);
      return null;
    }
    final tmpPath = '$resolved.legado_download.tmp';
    try {
      final target = File(resolved);
      target.parent.createSync(recursive: true);
      final tmp = File(tmpPath);
      tmp.writeAsBytesSync(bytes, flush: true);
      if (target.existsSync()) target.deleteSync();
      tmp.renameSync(resolved);
      return resolved;
    } on Object {
      try {
        final tmp = File(tmpPath);
        if (tmp.existsSync()) tmp.deleteSync();
      } on Object {
        // 清理临时文件失败不再上报，保留原始失败诊断。
      }
      onError(RuleDiagnosticCode.storage, member);
      return null;
    }
  }

  /// 解析路径实参并校验；类型非法上报 `E_JS_EXCEPTION`，超限上报
  /// `E_RESOURCE_LIMIT`，越界上报 `E_PERMISSION_DENIED`。
  String? _resolveStringArg(
    dynamic value, {
    required String member,
    required void Function(String code, String member) onError,
  }) {
    if (value is! String) {
      onError(RuleDiagnosticCode.jsException, member);
      return null;
    }
    if (value.trim().length > maxPathLength) {
      onError(RuleDiagnosticCode.resourceLimit, member);
      return null;
    }
    return _sandbox.resolve(value, member: member, onError: onError);
  }

  /// 能力位 / 多余实参检查。
  bool _ready(
    String member,
    void Function(String code, String member) onError,
    List<dynamic> trailing,
  ) {
    if (!isEnabled) {
      onError(RuleDiagnosticCode.capabilityUnsupported, member);
      return false;
    }
    for (final arg in trailing) {
      if (!identical(arg, _unset)) {
        onError(RuleDiagnosticCode.capabilityUnsupported, member);
        return false;
      }
    }
    return true;
  }

  static FileSystemEntityType _typeOf(String path) {
    try {
      return FileSystemEntity.typeSync(path, followLinks: true);
    } on Object {
      return FileSystemEntityType.notFound;
    }
  }
}
