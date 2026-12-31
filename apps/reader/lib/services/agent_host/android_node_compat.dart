import 'dart:convert';
import 'dart:io';

import 'agent_host_errors.dart';
import 'agent_host_layout.dart';

/// 安卓内嵌 Node 兼容预加载适配文件名（位于 [AgentHostLayout.patchesDirectory]）。
const String androidNodeCompatFileName = 'android-node-compat.cjs';

/// 上游 `dsh-app-boot` 的 `internalModules()` 固定引用的 5 个 Node 内置模块。
const List<String> androidNodeCompatInternalModules = <String>[
  'internal/modules/esm/loader',
  'internal/modules/cjs/loader',
  'internal/modules/helpers',
  'internal/modules/esm/utils',
  'internal/modules/esm/resolve',
];

/// 预加载适配模块源码。
///
/// 通过 `node --expose-internals --require <本文件>` 加载：
/// - 用 `node:module` 的 `registerHooks({resolve})` 仅将精确包名
///   `node-addon-require-builtin` 解析到本模块，其余一律交给 `nextResolve`；
/// - `module.exports.requireBuiltin(id)` 仅允许上述 5 个固定内置模块，由
///   `--expose-internals` 下的原生 `require` 提供，不接受任意路径或求值；
/// - 仅为官方会话持久化入口提供 flock ESM，委托 APK 固定引导器锁定继承 fd。
const String androidNodeCompatModuleSource =
    r'''// legado-cross Android Node preload adapter (v2).
// Loaded via: node --expose-internals --require <this file> <entry>
// Resolves only the exact bare package name "node-addon-require-builtin" to
// this module and exposes requireBuiltin() for five fixed Node internals.
'use strict';

const { registerHooks } = require('node:module');
const { pathToFileURL, fileURLToPath } = require('node:url');

const ADAPTER_PACKAGE = 'node-addon-require-builtin';
const ALLOWED_INTERNALS = new Set([
  'internal/modules/esm/loader',
  'internal/modules/cjs/loader',
  'internal/modules/helpers',
  'internal/modules/esm/utils',
  'internal/modules/esm/resolve',
]);

const nativeRequire = require;
const selfUrl = pathToFileURL(__filename).href;
const FLOCK_PACKAGE = '@deepseek-ai/node-addon-system/flock';
const flockUrl = 'legado:android-session-flock';

function isSessionPersistenceImporter(parentURL) {
  try {
    const url = new URL(parentURL);
    if (url.protocol !== 'file:' || url.host || url.search || url.hash) return false;
    const path = fileURLToPath(url);
    return pathToFileURL(path).href === parentURL &&
      path.endsWith('/node_modules/@deepseek-ai/dsh-session-persistence-jsonl/lib/index.js');
  } catch (_) {
    return false;
  }
}

// No shell, arbitrary executable, arguments, environment forwarding or empty lock.
async function tryLockExclusive(fd) {
  const { fstatSync, lstatSync, realpathSync } = require('node:fs');
  const { dirname } = require('node:path');
  const { spawn } = require('node:child_process');
  const failure = (code = 'ERR_LEGADO_FLOCK_FAILED') =>
    Object.assign(new Error('Android session lock failed'), { code });
  if (!Number.isInteger(fd) || fd < 0 || fd > 0x7fffffff) {
    throw failure('ERR_INVALID_ARG_VALUE');
  }
  // Check an open regular file before handing the descriptor to another process.
  if (!fstatSync(fd).isFile()) throw failure('ERR_INVALID_ARG_VALUE');
  const executable = process.execPath;
  // A desktop/debug Node may exit 1 for an unknown flag: that is NOT contention.
  // Only the APK-installed, non-symlink native launcher implements this protocol.
  if (process.platform !== 'android' ||
      !/^\/data\/app\/(?:[A-Za-z0-9_+=.~\-]+\/)+lib\/(?:arm64|arm|x86_64|x86)\/liblegado_node\.so$/.test(executable) ||
      realpathSync(executable) !== executable ||
      !lstatSync(executable).isFile()) {
    throw failure('ERR_LEGADO_FLOCK_RUNTIME');
  }
  await new Promise((resolve, reject) => {
    let child;
    let timer;
    let settled = false;
    const finish = (error) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      if (error) reject(error); else resolve();
    };
    try {
      child = spawn(executable, ['--legado-lock-fd'], {
        stdio: ['ignore', 'ignore', 'ignore', fd],
        shell: false,
        env: { LD_LIBRARY_PATH: dirname(executable) },
      });
      child.once('error', () => finish(failure()));
      child.once('exit', (code, signal) => {
        if (signal || (code !== 0 && code !== 1)) finish(failure());
        else finish(code === 1 ? failure('EAGAIN') : null);
      });
      timer = setTimeout(() => {
        // Mark failure before killing so an exit race can never report success.
        finish(failure('ERR_LEGADO_FLOCK_TIMEOUT'));
        try { child.kill('SIGKILL'); } catch (_) { /* Already rejected. */ }
      }, 3000);
    } catch (_) {
      finish(failure());
    }
  });
}

// The ESM wrapper has only the official async named export; implementation stays
// in this preload rather than modifying any upstream package.
const flockSource = 'import compat from ' + JSON.stringify(selfUrl) + ';\n' +
  'export async function tryLockExclusive(fd) { await compat.tryLockExclusive(fd); }\n';

registerHooks({
  resolve(specifier, context, nextResolve) {
    if (specifier === ADAPTER_PACKAGE) {
      return { url: selfUrl, shortCircuit: true };
    }
    if (specifier === FLOCK_PACKAGE && isSessionPersistenceImporter(context.parentURL)) {
      return { url: flockUrl, shortCircuit: true };
    }
    if (specifier === flockUrl) {
      throw Object.assign(new Error('Unsupported lock import'), {
        code: 'ERR_LEGADO_FLOCK_IMPORTER',
      });
    }
    return nextResolve(specifier, context);
  },
  load(url, context, nextLoad) {
    if (url === flockUrl) {
      return { format: 'module', source: flockSource, shortCircuit: true };
    }
    return nextLoad(url, context);
  },
});

module.exports = {
  tryLockExclusive,
  requireBuiltin(id) {
    if (typeof id !== 'string' || !ALLOWED_INTERNALS.has(id)) {
      const error = new Error('unsupported internal module: ' + String(id));
      error.code = 'ERR_LEGADO_UNSUPPORTED_INTERNAL_MODULE';
      throw error;
    }
    return nativeRequire(id);
  },
};
''';

final RegExp _controlCharPattern = RegExp(r'[\x00-\x1F\x7F]');
final List<int> _sourceBytes = utf8.encode(androidNodeCompatModuleSource);
int _tempCounter = 0;

/// 准备安卓内嵌 Node 的兼容预加载适配文件并返回其绝对路径。
///
/// 只写入 [AgentHostLayout.patchesDirectory] 下的固定独立文件
/// [androidNodeCompatFileName]，不修改官方 npm 包目录：
/// - 根目录、补丁目录或目标位置为符号链接时拒绝（不跟随链接）；
/// - 目标已是内容一致的普通文件时直接复用，不重写；
/// - 否则在同目录独占创建临时文件，写入并回读确认后原子替换目标；
/// - 失败抛 [AgentHostException]（`runtimeEnvironmentPathInvalid`），消息不含路径。
///
/// [onWritePhase] 仅测试使用：临时文件写入并确认后、替换目标前回调
/// `'prepared'`，可抛错模拟中断。
Future<String> prepareAndroidNodeCompat(
  AgentHostLayout layout, {
  void Function(String phase)? onWritePhase,
}) async {
  final rootPath = _normalizeAbsolute(layout.rootDirectory);
  final patchesPath = _normalizeAbsolute(layout.patchesDirectory);
  if (rootPath == null ||
      patchesPath == null ||
      !_isWithin(patchesPath, rootPath)) {
    throw _compatPathError();
  }
  try {
    await _ensurePrivateDirectories(rootPath, patchesPath);
    final targetPath = '$patchesPath/$androidNodeCompatFileName';
    final targetType = await FileSystemEntity.type(
      targetPath,
      followLinks: false,
    );
    if (targetType == FileSystemEntityType.file) {
      final existing = await File(targetPath).readAsBytes();
      if (_equalsBytes(existing, _sourceBytes)) return targetPath;
    } else if (targetType != FileSystemEntityType.notFound) {
      throw _compatPathError();
    }
    await _writeAtomically(
      patchesPath: patchesPath,
      targetPath: targetPath,
      bytes: _sourceBytes,
      onWritePhase: onWritePhase,
    );
    return targetPath;
  } on AgentHostException {
    rethrow;
  } catch (_) {
    throw _compatPathError();
  }
}

Future<void> _ensurePrivateDirectories(
  String rootPath,
  String patchesPath,
) async {
  final rootType = await FileSystemEntity.type(rootPath, followLinks: false);
  if (rootType == FileSystemEntityType.link) throw _compatPathError();
  if (rootType == FileSystemEntityType.notFound) {
    await Directory(rootPath).create(recursive: true);
  } else if (rootType != FileSystemEntityType.directory) {
    throw _compatPathError();
  }
  final patchesType = await FileSystemEntity.type(
    patchesPath,
    followLinks: false,
  );
  if (patchesType == FileSystemEntityType.link) throw _compatPathError();
  if (patchesType == FileSystemEntityType.notFound) {
    await Directory(patchesPath).create();
  } else if (patchesType != FileSystemEntityType.directory) {
    throw _compatPathError();
  }
}

Future<void> _writeAtomically({
  required String patchesPath,
  required String targetPath,
  required List<int> bytes,
  void Function(String phase)? onWritePhase,
}) async {
  final suffix = '${DateTime.now().microsecondsSinceEpoch}_${_tempCounter++}';
  final tempPath = '$patchesPath/.$androidNodeCompatFileName.$suffix.tmp';
  final tempFile = File(tempPath);
  var tempCreated = false;
  try {
    // 独占创建：临时路径已存在（含链接）时失败，不跟随链接写入。
    await tempFile.create(exclusive: true);
    tempCreated = true;
    await tempFile.writeAsBytes(bytes, flush: true);
    if (!_equalsBytes(await tempFile.readAsBytes(), bytes)) {
      throw _compatPathError();
    }
    onWritePhase?.call('prepared');
    await _commitTemp(
      patchesPath: patchesPath,
      tempPath: tempPath,
      targetPath: targetPath,
      suffix: suffix,
    );
    final finalType = await FileSystemEntity.type(
      targetPath,
      followLinks: false,
    );
    if (finalType != FileSystemEntityType.file ||
        !_equalsBytes(await File(targetPath).readAsBytes(), bytes)) {
      throw _compatPathError();
    }
  } finally {
    if (tempCreated) {
      await _deleteQuietly(tempPath);
    }
  }
}

Future<void> _commitTemp({
  required String patchesPath,
  required String tempPath,
  required String targetPath,
  required String suffix,
}) async {
  final targetType = await FileSystemEntity.type(
    targetPath,
    followLinks: false,
  );
  if (targetType == FileSystemEntityType.notFound) {
    await File(tempPath).rename(targetPath);
    return;
  }
  if (targetType != FileSystemEntityType.file) throw _compatPathError();
  try {
    await File(tempPath).rename(targetPath);
    return;
  } on FileSystemException {
    // 部分平台（如 Windows）rename 不能直接覆盖已有文件：移开旧文件再替换。
  }
  final displacedPath = '$patchesPath/.$androidNodeCompatFileName.$suffix.old';
  if (await FileSystemEntity.type(displacedPath, followLinks: false) !=
      FileSystemEntityType.notFound) {
    throw _compatPathError();
  }
  await File(targetPath).rename(displacedPath);
  try {
    await File(tempPath).rename(targetPath);
  } catch (_) {
    if (await FileSystemEntity.type(targetPath, followLinks: false) ==
        FileSystemEntityType.notFound) {
      try {
        await File(displacedPath).rename(targetPath);
      } catch (_) {
        // 恢复失败时保留旧文件于 displacedPath，避免丢失唯一副本。
      }
    }
    rethrow;
  }
  await _deleteQuietly(displacedPath);
}

Future<void> _deleteQuietly(String path) async {
  try {
    if (await FileSystemEntity.type(path, followLinks: false) ==
        FileSystemEntityType.file) {
      await File(path).delete();
    }
  } catch (_) {
    // 清理失败不影响结果。
  }
}

String? _normalizeAbsolute(String raw) {
  if (raw.isEmpty || _controlCharPattern.hasMatch(raw)) return null;
  final slashed = raw.replaceAll('\\', '/');
  final String prefix;
  final String rest;
  if (RegExp(r'^[A-Za-z]:/').hasMatch(slashed)) {
    prefix = slashed.substring(0, 3);
    rest = slashed.substring(3);
  } else if (slashed.startsWith('//')) {
    prefix = '//';
    rest = slashed.substring(2);
  } else if (slashed.startsWith('/')) {
    prefix = '/';
    rest = slashed.substring(1);
  } else {
    return null;
  }
  final segments = <String>[];
  for (final segment in rest.split('/')) {
    if (segment.isEmpty || segment == '.') continue;
    if (segment == '..') {
      if (segments.isEmpty) return null;
      segments.removeLast();
      continue;
    }
    segments.add(segment);
  }
  return '$prefix${segments.join('/')}';
}

bool _isWithin(String candidate, String root) {
  final c = _comparisonKey(candidate);
  final r = _comparisonKey(root);
  if (c == r) return false;
  final prefix = r.endsWith('/') ? r : '$r/';
  return c.startsWith(prefix);
}

String _comparisonKey(String normalized) =>
    Platform.isWindows ? normalized.toLowerCase() : normalized;

bool _equalsBytes(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

AgentHostException _compatPathError() => AgentHostException(
  AgentHostErrorCode.runtimeEnvironmentPathInvalid,
  '无法准备安卓内嵌运行时 Node 兼容适配文件，请检查存储空间后重试',
);
