/// JS 宿主 `java.*` 受限本地文件桥。
///
/// 契约（当前实现策略，非上游源码复制；与 Legado 的差异在此记录）：
/// - 成员：`getFile(path)`、`readTxtFile(path[, charset])`、`readFile(path[,
///   charset])`、`deleteFile(path)` 与 `downloadFile(url, path)`。全部为同步
///   实现（`dart:io` 同步文件 API）；`downloadFile` 当前未绑定受限网络下载，
///   固定返回 null 并上报 `E_CAPABILITY_UNSUPPORTED`（调用方若后续接入受限
///   HTTP 桥，需在此明确实现下载字节的来源与大小上限校验后再生效）。
/// - 能力位：构造时传入白名单根目录（[allowedDirectories]）或显式 `enabled`；
///   无根目录 / 显式关闭时所有成员上报 `E_CAPABILITY_UNSUPPORTED` 并返回
///   null（`deleteFile` 返回 false），不降级为任意文件访问。求值器默认注入
///   关闭态桥，脚本调用不会抛 ReferenceError。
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
/// - `downloadFile(url, path)`：两参 String。当前未接入受限网络下载，固定返回
///   null 并上报 `E_CAPABILITY_UNSUPPORTED`，不发起任何网络请求。若后续接入：
///   `url` 必须通过受限 HTTP 桥的公开网络校验（私网 / 本机 / userinfo / 畸形
///   地址拒绝），下载字节数受 [maxWriteBytes] 限制，目标路径仍走同一白名单
///   校验，成功返回传入的 `path` 字符串，失败只上报脱敏诊断（不含 URL、路径
///   与异常原文）；写入实现（临时文件 + rename）见 [writeDownloadedBytes]。
/// - 所有拒绝只上报 `(错误码, 固定成员名)`，成员名为上面五个固定名，不含
///   路径、URL、文件内容或平台异常文本；多余实参按 `E_CAPABILITY_UNSUPPORTED`
///   拒绝。
library;

import 'dart:io';
import 'dart:typed_data';

import '../contracts/rule_engine.dart';
import 'charset_decoder.dart';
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

  /// 能力位是否可用：显式开启且至少有一个合法白名单根目录。
  bool get isEnabled => enabled && _sandbox.hasRoots;

  /// 白名单根目录（规范化，只读）。
  List<String> get allowedDirectories => _sandbox.roots;

  /// 构造 `java` 对象上的五个成员；[onError] 只收到 `(错误码, 成员名)`。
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

    dynamic downloadFileMember([
      dynamic url = _unset,
      dynamic path = _unset,
      dynamic c = _unset,
      dynamic d = _unset,
    ]) {
      // 同步桥无法执行受限网络下载：能力未接入，固定拒绝。目标路径校验与
      // 写入记忆体（writeDownloadedBytes）保留给后续接线使用。
      onError(RuleDiagnosticCode.capabilityUnsupported, memberDownloadFile);
      return null;
    }

    return <String, dynamic>{
      memberGetFile: getFileMember,
      memberReadTxtFile: readTxtFileMember,
      memberReadFile: readFileMember,
      memberDeleteFile: deleteFileMember,
      memberDownloadFile: downloadFileMember,
    };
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
