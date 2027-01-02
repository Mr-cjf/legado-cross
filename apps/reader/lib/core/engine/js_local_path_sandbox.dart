/// JS 宿主本地文件 / 解压桥共用的受限路径沙盒。
///
/// 契约（当前实现策略）：
/// - 只允许落在调用方给出的白名单根目录内的路径；相对路径按**第一个**
///   白名单根目录解析，绝对路径必须落在某个根目录（规范化文本）之内。
/// - 拒绝空路径、超长路径、NUL / 控制字符，以及任何含 `..` 段的路径
///   （不做“先规范化再判断”的回退，遇到 `..` 直接按 `E_PERMISSION_DENIED`
///   拒绝，避免路径穿越与歧义）。
/// - 符号链接防逃逸：解析路径最近存在祖先的真实路径（`resolveSymbolicLinks`），
///   其结果必须仍落在根目录真实路径之内；根目录不存在时（只可能是待创建的
///   写入目标）无法通过链接逃逸，按文本包含关系放行。
/// - 本类只做路径判定，不读不写文件；能力位不可用（无白名单根目录）时由
///   调用方在 `resolve` 内上报 `E_CAPABILITY_UNSUPPORTED`。
library;

import 'dart:io';

import '../contracts/rule_engine.dart';

/// 受限本地路径沙盒：白名单根目录 + 路径穿越 / 符号链接校验。
class JsLocalPathSandbox {
  JsLocalPathSandbox(
    Iterable<String> allowedDirectories, {
    this.maxPathLength = defaultMaxPathLength,
  }) : _roots = _normalizeRoots(allowedDirectories);

  /// 默认单条路径的最大字符数。
  static const int defaultMaxPathLength = 1024;

  final int maxPathLength;
  final List<String> _roots;

  /// 规范化后的白名单根目录（只读）。
  List<String> get roots => List<String>.unmodifiable(_roots);

  /// 是否具备可用能力位（至少一个合法白名单根目录）。
  bool get hasRoots => _roots.isNotEmpty;

  /// 解析并校验路径；被拒绝时通过 [onError] 上报 `(错误码, member)` 并返回 null。
  ///
  /// 只判定路径合法性与包含关系，不检查目标是否存在（由调用方按需判定）。
  String? resolve(
    String rawPath, {
    required String member,
    required void Function(String code, String member) onError,
  }) {
    if (!hasRoots) {
      onError(RuleDiagnosticCode.capabilityUnsupported, member);
      return null;
    }
    final text = rawPath.trim();
    if (text.isEmpty ||
        text.length > maxPathLength ||
        _containsControlChars(text)) {
      onError(RuleDiagnosticCode.jsException, member);
      return null;
    }
    final normalized = _normalize(text);
    if (normalized == null) {
      onError(RuleDiagnosticCode.permissionDenied, member);
      return null;
    }
    final candidate = _isAbsolute(normalized)
        ? normalized
        : '${_roots.first}/$normalized';
    String? matchedRoot;
    for (final root in _roots) {
      if (isWithinRoot(candidate, root)) {
        matchedRoot = root;
        break;
      }
    }
    if (matchedRoot == null) {
      onError(RuleDiagnosticCode.permissionDenied, member);
      return null;
    }
    if (!_passesRealPathCheck(candidate, matchedRoot)) {
      onError(RuleDiagnosticCode.permissionDenied, member);
      return null;
    }
    return candidate;
  }

  /// 目标是否位于 [root]（规范化文本）之内（含 [root] 本身）。
  static bool isWithinRoot(String candidate, String root) {
    if (candidate == root) return true;
    if (root == '/') return candidate.startsWith('/');
    return candidate.startsWith('$root/');
  }

  /// 校验归档条目名（相对路径）是否安全：拒绝绝对路径、盘符、`..` 段与控制字符。
  static bool isSafeEntryName(String rawName) {
    if (rawName.isEmpty || _containsControlChars(rawName)) return false;
    var name = rawName.replaceAll('\\', '/');
    while (name.startsWith('./')) {
      name = name.substring(2);
    }
    if (name.isEmpty || name.startsWith('/')) return false;
    if (RegExp(r'^[A-Za-z]:').hasMatch(name)) return false;
    for (final segment in name.split('/')) {
      if (segment.isEmpty || segment == '.' || segment == '..') return false;
    }
    return true;
  }

  /// 符号链接防逃逸：最近存在祖先的真实路径必须仍在根目录真实路径之内。
  bool _passesRealPathCheck(String candidate, String matchedRoot) {
    final nearest = _nearestExistingAncestor(candidate);
    if (nearest == null) return false;
    final realNearest = _realPath(nearest);
    if (realNearest == null) return false;
    final rootType = FileSystemEntity.typeSync(matchedRoot);
    if (rootType == FileSystemEntityType.notFound) {
      // 根目录尚未创建：无非法的已存在链接可用，放行文本包含关系。
      return true;
    }
    final realRoot = _realPath(matchedRoot);
    if (realRoot == null) return false;
    return isWithinRoot(realNearest, realRoot);
  }

  static String? _realPath(String path) {
    try {
      return File(path).resolveSymbolicLinksSync();
    } on Object {
      return null;
    }
  }

  static String? _nearestExistingAncestor(String path) {
    var current = path;
    while (true) {
      try {
        if (FileSystemEntity.typeSync(current) != FileSystemEntityType.notFound) {
          return current;
        }
      } on Object {
        return null;
      }
      final index = current.lastIndexOf('/');
      if (index <= 0) return current == '/' ? '/' : null;
      current = current.substring(0, index);
    }
  }

  /// 规范化路径文本：统一分隔符、折叠重复分隔符与 `.` 段；出现 `..` 返回 null。
  static String? _normalize(String input) {
    final replaced = input.replaceAll('\\', '/');
    final driveMatch = RegExp(r'^([A-Za-z]:)(/|$)').firstMatch(replaced);
    final drive = driveMatch?.group(1);
    var rest = replaced;
    if (drive != null) rest = replaced.substring(drive.length);
    final absolute = drive != null || rest.startsWith('/');
    final segments = <String>[];
    for (final part in rest.split('/')) {
      if (part.isEmpty || part == '.') continue;
      if (part == '..') return null;
      segments.add(part);
    }
    if (drive != null) {
      final body = segments.isEmpty ? '' : '/${segments.join('/')}';
      return '$drive$body';
    }
    if (absolute) {
      return segments.isEmpty ? '/' : '/${segments.join('/')}';
    }
    return segments.join('/');
  }

  static bool _isAbsolute(String normalized) =>
      normalized.startsWith('/') ||
      RegExp(r'^[A-Za-z]:').hasMatch(normalized);

  static List<String> _normalizeRoots(Iterable<String> allowedDirectories) {
    final roots = <String>[];
    for (final raw in allowedDirectories) {
      final text = raw.trim();
      if (text.isEmpty || text.length > defaultMaxPathLength) continue;
      if (_containsControlChars(text)) continue;
      final normalized = _normalize(text);
      if (normalized == null || !_isAbsolute(normalized)) continue;
      if (normalized.length > 1 && normalized.endsWith('/')) {
        continue;
      }
      if (!roots.contains(normalized)) roots.add(normalized);
    }
    return roots;
  }

  static bool _containsControlChars(String value) {
    for (var i = 0; i < value.length; i++) {
      final code = value.codeUnitAt(i);
      if (code < 0x20 || code == 0x7f) return true;
    }
    return false;
  }
}
