/// 系统文件选择器封装：只负责选择一个书源文件，便于测试注入替身。
library;

import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// 选择书源文件的回调：选中返回 [PlatformFile]，用户取消返回 `null`。
typedef SourceFilePicker = Future<PlatformFile?> Function();

/// 读取应用缓存目录的回调（测试可注入），默认使用 `path_provider`。
typedef AndroidCacheDirectoryProvider = Future<Directory?> Function();

/// 调用系统文件选择器选择一个 `.json` 或 `.txt` 文件。
///
/// 非 Android 平台用自定义扩展名过滤；Android 的 MIME 过滤依赖设备
/// `MimeTypeMap`，部分 ROM / 云盘会把 `.json` 识别成 octet-stream，
/// 开启过滤会隐藏有效书源文件，因此 Android 不传扩展名过滤，由导入前
/// 按文件名后缀兜底校验。文件内容是否为合法书源由调用方校验。
/// Android 上返回的文件可能是 `content://` URI，不应假设 `path` 可读。
Future<PlatformFile?> pickSourceFileFromSystem() {
  if (defaultTargetPlatform == TargetPlatform.android) {
    return FilePicker.pickFile(dialogTitle: '选择书源文件', type: FileType.any);
  }
  return FilePicker.pickFile(
    dialogTitle: '选择书源文件',
    type: FileType.custom,
    allowedExtensions: const <String>['json', 'txt'],
  );
}

/// 清理 Android 默认选择器为本次读取复制到应用缓存的临时副本。
///
/// `android_file_picker` 默认 `copyToCache: true`，会把选中的文档完整复制到
/// `<appCache>/file_picker/<UUID>/<displayName>`。这里仅在 Android 上尽力
/// 删除本次返回的副本：先确认应用缓存根、逐级确认路径（不跟随链接）、
/// UUID 目录名精确匹配，只做非递归删除，不碰原件、其它缓存或任意注入路径。
/// 任何不确定或失败都保留原样，且不影响导入结果。
Future<void> cleanupAndroidPickedFileCopy(
  PlatformFile file, {
  AndroidCacheDirectoryProvider? cacheDirectoryProvider,
}) async {
  if (defaultTargetPlatform != TargetPlatform.android) return;
  try {
    final candidate = file.path;
    if (candidate == null || candidate.isEmpty) return;
    final Directory? cacheDirectory = cacheDirectoryProvider != null
        ? await cacheDirectoryProvider()
        : await getTemporaryDirectory();
    if (cacheDirectory == null) return;
    await _deletePickerCacheCopy(cacheDirectory.path, candidate);
  } catch (_) {
    // 清理是尽力而为，异常不向上传递，也不删除不确定的路径。
  }
}

final RegExp _pickerCopyDirectoryPattern = RegExp(
  r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
);

Future<void> _deletePickerCacheCopy(String cacheRoot, String candidate) async {
  final root = _normalizePath(cacheRoot);
  final target = _normalizePath(candidate);
  if (root == null || target == null) return;
  if (!_sameRoot(root.root, target.root)) return;

  final rootLength = root.parts.length;
  // 至少还需要 file_picker/<UUID>/<file> 三级。
  if (target.parts.length <= rootLength + 2) return;
  for (var i = 0; i < rootLength; i++) {
    final expected = root.parts[i];
    final actual = target.parts[i];
    if (Platform.isWindows
        ? expected.toLowerCase() != actual.toLowerCase()
        : expected != actual) {
      return;
    }
  }
  if (target.parts[rootLength] != 'file_picker') return;
  if (!_pickerCopyDirectoryPattern.hasMatch(target.parts[rootLength + 1])) {
    return;
  }

  // 应用缓存根、file_picker、UUID 目录及中间目录都必须是真实目录，最终项
  // 必须是普通文件；逐级用 followLinks: false 检查，任一项是链接就放弃。
  final rootType = await FileSystemEntity.type(
    _pathAt(root, rootLength),
    followLinks: false,
  );
  if (rootType != FileSystemEntityType.directory) return;
  for (var n = rootLength + 1; n <= target.parts.length; n++) {
    final expectedType = n == target.parts.length
        ? FileSystemEntityType.file
        : FileSystemEntityType.directory;
    final type = await FileSystemEntity.type(
      _pathAt(target, n),
      followLinks: false,
    );
    if (type != expectedType) return;
  }

  await File(_pathAt(target, target.parts.length)).delete();
  // 只非递归删除本次副本留下的空目录（UUID 目录及以上），不删除其它缓存。
  for (var n = target.parts.length - 1; n >= rootLength + 2; n--) {
    try {
      await Directory(_pathAt(target, n)).delete();
    } catch (_) {
      break;
    }
  }
}

({String root, List<String> parts})? _normalizePath(String path) {
  if (path.isEmpty) return null;
  final separator = Platform.pathSeparator;
  var root = '';
  var rest = path;
  if (Platform.isWindows) {
    final drive = RegExp(r'^([A-Za-z]:)[\\/]').firstMatch(path);
    if (drive != null) {
      root = '${drive.group(1)}$separator';
      rest = path.substring(drive.end);
    } else if (path.startsWith('/') || path.startsWith(r'\')) {
      root = separator;
      rest = path.substring(1);
    }
  } else if (path.startsWith(separator)) {
    root = separator;
    rest = path.substring(1);
  }
  if (root.isEmpty) return null;
  final pieces = Platform.isWindows
      ? rest.split(RegExp(r'[\\/]'))
      : rest.split(separator);
  final parts = <String>[];
  for (final piece in pieces) {
    if (piece.isEmpty || piece == '.') continue;
    if (piece == '..') {
      if (parts.isEmpty) return null;
      parts.removeLast();
      continue;
    }
    parts.add(piece);
  }
  return (root: root, parts: parts);
}

bool _sameRoot(String a, String b) =>
    Platform.isWindows ? a.toLowerCase() == b.toLowerCase() : a == b;

String _pathAt(({String root, List<String> parts}) path, int count) =>
    '${path.root}${path.parts.take(count).join(Platform.pathSeparator)}';
