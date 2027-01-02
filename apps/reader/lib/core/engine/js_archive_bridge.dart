/// JS 宿主 `java.*` 受限解压 / 归档读取桥。
///
/// 契约（当前实现策略，非上游源码复制；与 Legado 的差异在此记录）：
/// - 成员：`unzipFile(archivePath, destPath)`、`un7zFile`、`unrarFile`、
///   `unArchiveFile`、`getTxtInFolder(folderPath)`、`getZipStringContent` /
///   `getZipByteArrayContent`、`getRarStringContent` / `getRarByteArrayContent`、
///   `get7zStringContent` / `get7zByteArrayContent`。
/// - 能力位：仅 ZIP 具备本机纯 Dart 解码能力（`package:archive`，MIT），
///   RAR / 7z 无解码依赖，调用固定返回 null / false 并上报
///   `E_CAPABILITY_UNSUPPORTED`，不降级为外部进程或未校验解压。白名单根目录
///   为空或显式关闭时所有成员同样按 `E_CAPABILITY_UNSUPPORTED` 拒绝。
/// - 路径校验：归档路径、目标目录与文件夹路径都走 [JsLocalPathSandbox]
///   （白名单根目录、`..` / 控制字符拒绝、符号链接防逃逸）。归档条目名单独
///   校验：拒绝绝对路径、盘符、`..` 段、符号链接条目与非法控制字符（按
///   `E_PERMISSION_DENIED` 拒绝），解压目标必须仍落在 `destPath` 之下。
/// - 大小 / 数量校验（原子拒绝、不截断）：归档文件 ≤ [maxArchiveBytes]
///   （默认 128 MiB）；单条目声明与实际字节 ≤ [maxEntryBytes]（默认 32 MiB）；
///   单次调用条目总数 ≤ [maxEntries]（默认 2048）；累计解压 / 读取字节 ≤
///   [maxTotalBytes]（默认 128 MiB）；文本输出字符数 ≤ [maxTextChars]
///   （默认 4 MiB）。任一超限上报 `E_RESOURCE_LIMIT`。
/// - `unzipFile(zipPath, destPath)`：把 ZIP 内普通文件解到 `destPath`
///   （按需创建目录），成功返回 true；目标已存在同名文件时覆盖；失败返回
///   false（同时上报脱敏诊断）。`unArchiveFile` 按扩展名分派（`.zip` 走
///   ZIP；`.7z` / `.rar` 走各自未接入路径；其它扩展名上报
///   `E_CAPABILITY_UNSUPPORTED` 并返回 false）。
/// - `getTxtInFolder(folderPath)`：递归收集 `folderPath` 下（不跟随符号链接）
///   所有 `.txt` 文件（忽略大小写），按相对路径升序解码（UTF-8 自动检测 / 默认
///   UTF-8），返回**文本内容字符串数组**；文件夹不存在返回 null，空文件夹返回
///   空数组。条目数 / 累计字节超限按 `E_RESOURCE_LIMIT` 拒绝。
/// - `getZipStringContent(zipPath, entryPath)` / `getZipByteArrayContent(...)`：
///   读取 ZIP 内指定条目的文本 / 0–255 无符号字节 JS 数组；条目不存在返回
///   null（不报诊断）；条目名非法按 `E_PERMISSION_DENIED` 拒绝。
/// - 所有拒绝只上报 `(错误码, 固定成员名)`，不回显归档路径、条目名、内容或
///   平台异常文本；多余实参按 `E_CAPABILITY_UNSUPPORTED` 拒绝。
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import '../contracts/rule_engine.dart';
import 'charset_decoder.dart';
import 'js_local_path_sandbox.dart';

const Object _unset = Object();

/// 受限解压 / 归档读取桥（ZIP 可用；RAR / 7z 固定能力未接入）。
class JsArchiveBridge {
  JsArchiveBridge({
    Iterable<String> allowedDirectories = const <String>[],
    this.enabled = true,
    this.maxPathLength = JsLocalPathSandbox.defaultMaxPathLength,
    this.maxArchiveBytes = defaultMaxArchiveBytes,
    this.maxEntryBytes = defaultMaxEntryBytes,
    this.maxTotalBytes = defaultMaxTotalBytes,
    this.maxEntries = defaultMaxEntries,
    this.maxTextChars = defaultMaxTextChars,
  }) : _sandbox = JsLocalPathSandbox(
         allowedDirectories,
         maxPathLength: maxPathLength,
       );

  /// 关闭态桥：所有成员按 `E_CAPABILITY_UNSUPPORTED` 拒绝。
  factory JsArchiveBridge.disabled() => JsArchiveBridge(enabled: false);

  /// 默认归档文件大小上限（128 MiB）。
  static const int defaultMaxArchiveBytes = 128 * 1024 * 1024;

  /// 默认单条目大小上限（32 MiB）。
  static const int defaultMaxEntryBytes = 32 * 1024 * 1024;

  /// 默认单次调用累计字节上限（128 MiB）。
  static const int defaultMaxTotalBytes = 128 * 1024 * 1024;

  /// 默认单次调用条目数上限。
  static const int defaultMaxEntries = 2048;

  /// 默认文本输出字符数上限（4 MiB 字符）。
  static const int defaultMaxTextChars = 4 * 1024 * 1024;

  /// JS 侧成员名（诊断与错误文案只使用这些固定名）。
  static const String memberUnzipFile = 'unzipFile';
  static const String memberUn7zFile = 'un7zFile';
  static const String memberUnrarFile = 'unrarFile';
  static const String memberUnArchiveFile = 'unArchiveFile';
  static const String memberGetTxtInFolder = 'getTxtInFolder';
  static const String memberGetZipStringContent = 'getZipStringContent';
  static const String memberGetZipByteArrayContent = 'getZipByteArrayContent';
  static const String memberGetRarStringContent = 'getRarStringContent';
  static const String memberGetRarByteArrayContent = 'getRarByteArrayContent';
  static const String memberGet7zStringContent = 'get7zStringContent';
  static const String memberGet7zByteArrayContent = 'get7zByteArrayContent';

  final JsLocalPathSandbox _sandbox;
  final bool enabled;
  final int maxPathLength;
  final int maxArchiveBytes;
  final int maxEntryBytes;
  final int maxTotalBytes;
  final int maxEntries;
  final int maxTextChars;

  /// 能力位是否可用：显式开启且至少有一个合法白名单根目录。
  bool get isEnabled => enabled && _sandbox.hasRoots;

  /// 白名单根目录（规范化，只读）。
  List<String> get allowedDirectories => _sandbox.roots;

  /// 构造 `java` 对象上的解压 / 归档成员；[onError] 只收到 `(错误码, 成员名)`。
  Map<String, dynamic> buildMembers({
    required void Function(String code, String member) onError,
  }) {
    bool ready(String member, List<dynamic> trailing) {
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

    dynamic unzipFileMember([
      dynamic archivePath = _unset,
      dynamic destPath = _unset,
      dynamic c = _unset,
      dynamic d = _unset,
    ]) {
      if (!ready(memberUnzipFile, <dynamic>[c, d])) return false;
      return _extractZip(
        archivePath,
        destPath,
        member: memberUnzipFile,
        onError: onError,
      );
    }

    dynamic un7zFileMember([
      dynamic archivePath = _unset,
      dynamic destPath = _unset,
      dynamic c = _unset,
      dynamic d = _unset,
    ]) {
      onError(RuleDiagnosticCode.capabilityUnsupported, memberUn7zFile);
      return false;
    }

    dynamic unrarFileMember([
      dynamic archivePath = _unset,
      dynamic destPath = _unset,
      dynamic c = _unset,
      dynamic d = _unset,
    ]) {
      onError(RuleDiagnosticCode.capabilityUnsupported, memberUnrarFile);
      return false;
    }

    dynamic unArchiveFileMember([
      dynamic archivePath = _unset,
      dynamic destPath = _unset,
      dynamic c = _unset,
      dynamic d = _unset,
    ]) {
      if (!ready(memberUnArchiveFile, <dynamic>[c, d])) return false;
      if (archivePath is! String) {
        onError(RuleDiagnosticCode.jsException, memberUnArchiveFile);
        return false;
      }
      final lower = archivePath.trim().toLowerCase();
      if (lower.endsWith('.zip')) {
        return _extractZip(
          archivePath,
          destPath,
          member: memberUnArchiveFile,
          onError: onError,
        );
      }
      if (lower.endsWith('.7z')) {
        onError(RuleDiagnosticCode.capabilityUnsupported, memberUnArchiveFile);
        return false;
      }
      if (lower.endsWith('.rar')) {
        onError(RuleDiagnosticCode.capabilityUnsupported, memberUnArchiveFile);
        return false;
      }
      onError(RuleDiagnosticCode.capabilityUnsupported, memberUnArchiveFile);
      return false;
    }

    dynamic getTxtInFolderMember([
      dynamic folderPath = _unset,
      dynamic b = _unset,
      dynamic c = _unset,
      dynamic d = _unset,
    ]) {
      const member = memberGetTxtInFolder;
      if (!ready(member, <dynamic>[b, c, d])) return null;
      final folder = _resolvePathArg(
        folderPath,
        member: member,
        onError: onError,
      );
      if (folder == null) return null;
      if (_typeOf(folder) != FileSystemEntityType.directory) return null;
      final files = <String>[];
      try {
        for (final entity in Directory(
          folder,
        ).listSync(recursive: true, followLinks: false)) {
          if (entity is! File) continue;
          if (!entity.path.toLowerCase().endsWith('.txt')) continue;
          if (!JsLocalPathSandbox.isWithinRoot(entity.path, folder)) continue;
          files.add(entity.path);
        }
      } on Object {
        onError(RuleDiagnosticCode.storage, member);
        return null;
      }
      files.sort();
      if (files.length > maxEntries) {
        onError(RuleDiagnosticCode.resourceLimit, member);
        return null;
      }
      var total = 0;
      final texts = <String>[];
      for (final path in files) {
        try {
          final file = File(path);
          final length = file.lengthSync();
          if (length > maxEntryBytes) {
            onError(RuleDiagnosticCode.resourceLimit, member);
            return null;
          }
          total += length;
          if (total > maxTotalBytes) {
            onError(RuleDiagnosticCode.resourceLimit, member);
            return null;
          }
          final text = CharsetDecoder.decode(file.readAsBytesSync()).text;
          if (text.length > maxTextChars) {
            onError(RuleDiagnosticCode.resourceLimit, member);
            return null;
          }
          texts.add(text);
        } on Object {
          onError(RuleDiagnosticCode.storage, member);
          return null;
        }
      }
      return texts;
    }

    dynamic getZipStringContentMember([
      dynamic archivePath = _unset,
      dynamic entryPath = _unset,
      dynamic c = _unset,
      dynamic d = _unset,
    ]) {
      const member = memberGetZipStringContent;
      if (!ready(member, <dynamic>[c, d])) return null;
      final bytes = _readZipEntry(
        archivePath,
        entryPath,
        member: member,
        onError: onError,
      );
      if (bytes == null) return null;
      final text = CharsetDecoder.decode(bytes).text;
      if (text.length > maxTextChars) {
        onError(RuleDiagnosticCode.resourceLimit, member);
        return null;
      }
      return text;
    }

    dynamic getZipByteArrayContentMember([
      dynamic archivePath = _unset,
      dynamic entryPath = _unset,
      dynamic c = _unset,
      dynamic d = _unset,
    ]) {
      const member = memberGetZipByteArrayContent;
      if (!ready(member, <dynamic>[c, d])) return null;
      final bytes = _readZipEntry(
        archivePath,
        entryPath,
        member: member,
        onError: onError,
      );
      if (bytes == null) return null;
      return List<int>.unmodifiable(bytes);
    }

    dynamic unsupportedContentMember(String member) {
      return ([
        dynamic archivePath = _unset,
        dynamic entryPath = _unset,
        dynamic c = _unset,
        dynamic d = _unset,
      ]) {
        onError(RuleDiagnosticCode.capabilityUnsupported, member);
        return null;
      };
    }

    return <String, dynamic>{
      memberUnzipFile: unzipFileMember,
      memberUn7zFile: un7zFileMember,
      memberUnrarFile: unrarFileMember,
      memberUnArchiveFile: unArchiveFileMember,
      memberGetTxtInFolder: getTxtInFolderMember,
      memberGetZipStringContent: getZipStringContentMember,
      memberGetZipByteArrayContent: getZipByteArrayContentMember,
      memberGetRarStringContent: unsupportedContentMember(
        memberGetRarStringContent,
      ),
      memberGetRarByteArrayContent: unsupportedContentMember(
        memberGetRarByteArrayContent,
      ),
      memberGet7zStringContent: unsupportedContentMember(
        memberGet7zStringContent,
      ),
      memberGet7zByteArrayContent: unsupportedContentMember(
        memberGet7zByteArrayContent,
      ),
    };
  }

  /// 解压 ZIP 到白名单目录内；成功 true，失败 false 并上报脱敏诊断。
  bool _extractZip(
    dynamic archivePath,
    dynamic destPath, {
    required String member,
    required void Function(String code, String member) onError,
  }) {
    final zipPath = _resolvePathArg(
      archivePath,
      member: member,
      onError: onError,
    );
    if (zipPath == null) return false;
    final dest = _resolvePathArg(destPath, member: member, onError: onError);
    if (dest == null) return false;
    if (_typeOf(zipPath) != FileSystemEntityType.file) return false;
    final destType = _typeOf(dest);
    if (destType == FileSystemEntityType.file) {
      onError(RuleDiagnosticCode.jsException, member);
      return false;
    }
    final archive = _decodeZip(zipPath, member: member, onError: onError);
    if (archive == null) return false;
    var count = 0;
    var declaredTotal = 0;
    var actualTotal = 0;
    for (final entry in archive.files) {
      if (!entry.isFile) continue;
      if (entry.isSymbolicLink) {
        onError(RuleDiagnosticCode.permissionDenied, member);
        return false;
      }
      count++;
      if (count > maxEntries) {
        onError(RuleDiagnosticCode.resourceLimit, member);
        return false;
      }
      final entryName = entry.name.replaceAll('\\', '/');
      if (!JsLocalPathSandbox.isSafeEntryName(entryName)) {
        onError(RuleDiagnosticCode.permissionDenied, member);
        return false;
      }
      final declared = entry.size;
      if (declared < 0 || declared > maxEntryBytes) {
        onError(RuleDiagnosticCode.resourceLimit, member);
        return false;
      }
      declaredTotal += declared;
      if (declaredTotal > maxTotalBytes) {
        onError(RuleDiagnosticCode.resourceLimit, member);
        return false;
      }
      final target = '$dest/$entryName';
      if (!JsLocalPathSandbox.isWithinRoot(target, dest)) {
        onError(RuleDiagnosticCode.permissionDenied, member);
        return false;
      }
      final List<int> content;
      try {
        content = _entryBytes(entry);
      } on Object {
        onError(RuleDiagnosticCode.jsException, member);
        return false;
      }
      if (content.length > maxEntryBytes) {
        onError(RuleDiagnosticCode.resourceLimit, member);
        return false;
      }
      actualTotal += content.length;
      if (actualTotal > maxTotalBytes) {
        onError(RuleDiagnosticCode.resourceLimit, member);
        return false;
      }
      try {
        final file = File(target);
        file.parent.createSync(recursive: true);
        file.writeAsBytesSync(content, flush: false);
      } on Object {
        onError(RuleDiagnosticCode.storage, member);
        return false;
      }
    }
    return true;
  }

  /// 读取 ZIP 内指定条目字节；条目不存在返回 null（不报诊断）。
  Uint8List? _readZipEntry(
    dynamic archivePath,
    dynamic entryPath, {
    required String member,
    required void Function(String code, String member) onError,
  }) {
    final zipPath = _resolvePathArg(
      archivePath,
      member: member,
      onError: onError,
    );
    if (zipPath == null) return null;
    if (entryPath is! String) {
      onError(RuleDiagnosticCode.jsException, member);
      return null;
    }
    final rawEntry = entryPath.trim();
    if (rawEntry.isEmpty || rawEntry.length > maxPathLength) {
      onError(RuleDiagnosticCode.jsException, member);
      return null;
    }
    if (!JsLocalPathSandbox.isSafeEntryName(rawEntry)) {
      onError(RuleDiagnosticCode.permissionDenied, member);
      return null;
    }
    final entryName = rawEntry.replaceAll('\\', '/');
    if (_typeOf(zipPath) != FileSystemEntityType.file) return null;
    final archive = _decodeZip(zipPath, member: member, onError: onError);
    if (archive == null) return null;
    var count = 0;
    for (final entry in archive.files) {
      if (!entry.isFile) continue;
      count++;
      if (count > maxEntries) {
        onError(RuleDiagnosticCode.resourceLimit, member);
        return null;
      }
      if (entry.name.replaceAll('\\', '/') != entryName) continue;
      if (entry.isSymbolicLink) {
        onError(RuleDiagnosticCode.permissionDenied, member);
        return null;
      }
      if (entry.size < 0 || entry.size > maxEntryBytes) {
        onError(RuleDiagnosticCode.resourceLimit, member);
        return null;
      }
      try {
        final content = _entryBytes(entry);
        if (content.length > maxEntryBytes) {
          onError(RuleDiagnosticCode.resourceLimit, member);
          return null;
        }
        return content is Uint8List ? content : Uint8List.fromList(content);
      } on Object {
        onError(RuleDiagnosticCode.jsException, member);
        return null;
      }
    }
    return null;
  }

  /// 读取归档文件并解码为 ZIP；IO 失败上报 `E_STORAGE`，格式非法上报
  /// `E_JS_EXCEPTION`，超限上报 `E_RESOURCE_LIMIT`。
  Archive? _decodeZip(
    String zipPath, {
    required String member,
    required void Function(String code, String member) onError,
  }) {
    final List<int> bytes;
    try {
      final file = File(zipPath);
      final length = file.lengthSync();
      if (length > maxArchiveBytes) {
        onError(RuleDiagnosticCode.resourceLimit, member);
        return null;
      }
      bytes = file.readAsBytesSync();
    } on Object {
      onError(RuleDiagnosticCode.storage, member);
      return null;
    }
    if (bytes.length > maxArchiveBytes) {
      onError(RuleDiagnosticCode.resourceLimit, member);
      return null;
    }
    try {
      return ZipDecoder().decodeBytes(bytes);
    } on Object {
      onError(RuleDiagnosticCode.jsException, member);
      return null;
    }
  }

  static List<int> _entryBytes(ArchiveFile entry) {
    final content = entry.content;
    if (content is List<int>) return content;
    final output = OutputStream();
    entry.writeContent(output, freeMemory: true);
    return output.getBytes();
  }

  String? _resolvePathArg(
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

  static FileSystemEntityType _typeOf(String path) {
    try {
      return FileSystemEntity.typeSync(path, followLinks: true);
    } on Object {
      return FileSystemEntityType.notFound;
    }
  }
}
