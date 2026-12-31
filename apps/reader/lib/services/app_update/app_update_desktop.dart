/// 桌面平台（Windows / macOS / Linux）应用内更新安装助手与版本读取。
///
/// 职责：
/// 1. 读取桌面平台当前应用版本（macOS 读 `.app/Contents/Info.plist`，Linux 读
///    `--dart-define=APP_VERSION`，Windows/iOS 走原生通道不在本模块）；
/// 2. 解压已下载的更新归档到暂存目录并校验目录布局；
///    解压后校验暂存目录内每个条目的真实路径都落在暂存目录内（拒绝路径穿越、
///    越界符号链接与硬链接），发现越界即删除暂存目录并报错；
/// 3. 生成「等应用退出 → 备份 → 替换 → 失败回滚 → 重启 → 写结果」替换脚本
///    （纯输入 → 脚本文本 + 启动参数，可单测）；
/// 4. 分离启动替换脚本，读取 / 清理 `<support>/app_updates/apply_result.json`，
///    清理暂存目录与备份目录。
///
/// 结果文件 JSON 为 `{status, error, warning, at}`（`warning` 仅 Windows 脚本
/// 写入，旧文件或 macOS/Linux 脚本可缺省）：
/// - `status`：`success`（已替换并启动新版本）或 `failed`（未替换或已回滚）；
/// - `error`：失败原因（成功时为空串）；回滚也失败时追加「回滚失败：…」；
/// - `warning`：成功后的非致命警告（如新版本已替换但启动失败），无警告为空串；
/// - `at`：UTC ISO-8601 时间。
///
/// 本模块只使用 `dart:io`，不依赖 Flutter 绑定与原生插件，可脱离 UI 测试。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'app_update_models.dart';

// ---------------------------------------------------------------------------
// 常量
// ---------------------------------------------------------------------------

/// 桌面平台主程序文件名（macOS 位于 `.app/Contents/MacOS/` 下）。
const String desktopPosixExecutableName = 'legado_cross';

/// Windows 主程序文件名。
const String desktopWindowsExecutableName = 'legado_cross.exe';

/// 更新工作目录名（`<supportDir>/app_updates`）。
const String desktopUpdateDirectoryName = 'app_updates';

/// 暂存目录名（`<supportDir>/app_updates/staging`）。
const String desktopUpdateStagingDirectoryName = 'staging';

/// 备份目录名（`<supportDir>/app_updates/backup`）。
const String desktopUpdateBackupDirectoryName = 'backup';

/// 替换结果文件名。
const String desktopApplyResultFileName = 'apply_result.json';

/// Windows 替换脚本文件名。
const String desktopApplyScriptFileNameWindows = 'apply_update.ps1';

/// macOS / Linux 替换脚本文件名。
const String desktopApplyScriptFileNamePosix = 'apply_update.sh';

/// 等待当前进程退出的上限（秒）。
const int desktopApplyWaitTimeoutSeconds = 60;

/// 等待当前进程退出的轮询间隔（毫秒）。
const int desktopApplyWaitIntervalMs = 250;

/// 结果状态：已替换并启动新版本。
const String desktopApplySuccessStatus = 'success';

/// 结果状态：失败（未替换或已回滚）。
const String desktopApplyFailedStatus = 'failed';

/// Linux 构建期注入的版本（`--dart-define=APP_VERSION=<pubspec 版本>`），默认 `0.0.0`。
const String desktopLinuxAppVersionDefine = String.fromEnvironment(
  'APP_VERSION',
  defaultValue: '0.0.0',
);

// ---------------------------------------------------------------------------
// 异常
// ---------------------------------------------------------------------------

/// 桌面平台更新安装异常；[message] 为简明中文，[details] 仅供日志排查。
class DesktopUpdateException implements Exception {
  const DesktopUpdateException(this.message, {this.details});

  final String message;

  /// 原始诊断信息（可能包含系统命令输出或路径），不要直接展示给用户。
  final String? details;

  @override
  String toString() =>
      details == null
      ? 'DesktopUpdateException: $message'
      : 'DesktopUpdateException: $message ($details)';
}

// ---------------------------------------------------------------------------
// 系统命令模型
// ---------------------------------------------------------------------------

/// 一条外部系统命令（可执行文件 + 参数列表，不经过 shell 解析）。
class DesktopCommand {
  const DesktopCommand(this.executable, this.arguments);

  final String executable;
  final List<String> arguments;

  @override
  String toString() => '$executable ${arguments.join(' ')}';
}

/// 执行外部系统命令的注入点（测试可替换）。
typedef DesktopProcessRunner =
    Future<ProcessResult> Function(String executable, List<String> arguments);

/// 分离启动进程的注入点（测试可替换）。
typedef DesktopProcessStarter =
    Future<void> Function(String executable, List<String> arguments);

Future<ProcessResult> _defaultProcessRunner(
  String executable,
  List<String> arguments,
) => Process.run(executable, arguments);

Future<void> _defaultProcessStarter(
  String executable,
  List<String> arguments,
) async {
  if (Platform.isWindows) {
    // Windows 上 detached 模式实测会让子进程立即退出；普通启动的独立进程在应用
    // 退出后仍会继续运行。这里必须消费子进程的 stdout/stderr，否则脚本输出较多
    // 时管道缓冲区写满会阻塞脚本；也不等待退出码，避免拖住当前进程退出。
    final process = await Process.start(executable, arguments);
    unawaited(process.stdout.drain<void>().catchError((_) {}));
    unawaited(process.stderr.drain<void>().catchError((_) {}));
    unawaited(process.exitCode.then<void>((_) {}).catchError((_) {}));
    return;
  }
  await Process.start(executable, arguments, mode: ProcessStartMode.detached);
}

// ---------------------------------------------------------------------------
// 路径工具
// ---------------------------------------------------------------------------

String _joinPath(String base, String name) {
  final separator = Platform.pathSeparator;
  var normalized = base;
  while (normalized.length > 1 &&
      (normalized.endsWith(separator) ||
          normalized.endsWith('/') ||
          normalized.endsWith('\\'))) {
    normalized = normalized.substring(0, normalized.length - 1);
  }
  if (normalized.isEmpty) return '$separator$name';
  return '$normalized$separator$name';
}

String _basename(String path) {
  var value = path.trim();
  while (value.length > 1 &&
      (value.endsWith('/') || value.endsWith('\\'))) {
    value = value.substring(0, value.length - 1);
  }
  final slash = value.lastIndexOf('/');
  final backslash = value.lastIndexOf('\\');
  final index = slash > backslash ? slash : backslash;
  return index < 0 ? value : value.substring(index + 1);
}

Future<bool> _isFile(String path) async {
  try {
    return await File(path).exists();
  } catch (_) {
    return false;
  }
}

Future<bool> _isDirectory(String path) async {
  try {
    return await FileSystemEntity.isDirectory(path);
  } catch (_) {
    return false;
  }
}

Future<bool> _directoryHasEntries(String path) async {
  try {
    final directory = Directory(path);
    if (!await directory.exists()) return false;
    await for (final _ in directory.list(followLinks: false)) {
      return true;
    }
    return false;
  } catch (_) {
    return false;
  }
}

/// 更新工作目录（`<supportDir>/app_updates`）。
String desktopUpdateRootPath(Directory supportDir) =>
    _joinPath(supportDir.path, desktopUpdateDirectoryName);

/// 暂存目录（`<supportDir>/app_updates/staging`）。
String desktopUpdateStagingPath(Directory supportDir) =>
    _joinPath(desktopUpdateRootPath(supportDir), desktopUpdateStagingDirectoryName);

/// 备份目录（`<supportDir>/app_updates/backup`）。
String desktopUpdateBackupPath(Directory supportDir) =>
    _joinPath(desktopUpdateRootPath(supportDir), desktopUpdateBackupDirectoryName);

/// 替换结果文件（`<supportDir>/app_updates/apply_result.json`）。
String desktopApplyResultPath(Directory supportDir) =>
    _joinPath(desktopUpdateRootPath(supportDir), desktopApplyResultFileName);

/// 替换脚本路径（Windows 为 `apply_update.ps1`，macOS/Linux 为 `apply_update.sh`）。
String desktopApplyScriptPath(
  Directory supportDir, {
  AppUpdatePlatform? platform,
}) {
  final target = platform ?? currentAppUpdatePlatform();
  final fileName = target == AppUpdatePlatform.windows
      ? desktopApplyScriptFileNameWindows
      : desktopApplyScriptFileNamePosix;
  return _joinPath(desktopUpdateRootPath(supportDir), fileName);
}

// ---------------------------------------------------------------------------
// 版本读取
// ---------------------------------------------------------------------------

final RegExp _versionTriplePattern = RegExp(r'(\d+)(?:\.(\d+))?(?:\.(\d+))?');

String? _normalizeVersionTriple(String raw) {
  final match = _versionTriplePattern.firstMatch(raw);
  if (match == null) return null;
  final major = int.tryParse(match.group(1)!);
  if (major == null) return null;
  final minor = int.tryParse(match.group(2) ?? '0') ?? 0;
  final patch = int.tryParse(match.group(3) ?? '0') ?? 0;
  return '$major.$minor.$patch';
}

int? _parseLeadingInt(String? raw) {
  if (raw == null) return null;
  final match = RegExp(r'\d+').firstMatch(raw);
  if (match == null) return null;
  return int.tryParse(match.group(0)!);
}

int? _parseBuildNumber(String? raw) {
  if (raw == null) return null;
  final text = raw.trim();
  if (text.isEmpty) return null;
  if (RegExp(r'^\d+$').hasMatch(text)) return int.tryParse(text);
  // 带点号的构建号（如把完整版本写进 CFBundleVersion）不当作整数构建号。
  if (text.contains('.')) return null;
  return _parseLeadingInt(text);
}

String _decodeXmlText(String text) {
  return text
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAll('&amp;', '&');
}

String? _readPlistStringValue(String plistContent, String key) {
  final pattern = RegExp(
    '<key>\\s*${RegExp.escape(key)}\\s*</key>\\s*<string>([^<]*)</string>',
  );
  final match = pattern.firstMatch(plistContent);
  if (match == null) return null;
  return _decodeXmlText(match.group(1) ?? '').trim();
}

/// 解析 macOS `Info.plist` 中的 `CFBundleShortVersionString` 与
/// `CFBundleVersion`，拼成 `x.y.z+build`。
///
/// 解析宽容：忽略空白/换行/BOM；版本号缺段时补 `0`；`CFBundleVersion` 缺失或
/// 非整数时 build 为 `null`；缺少可解析的版本主体时抛 [DesktopUpdateException]。
AppVersion parseMacOsBundleVersion(String plistContent) {
  var content = plistContent;
  if (content.startsWith('\uFEFF')) content = content.substring(1);
  final shortRaw = _readPlistStringValue(content, 'CFBundleShortVersionString');
  final buildRaw = _readPlistStringValue(content, 'CFBundleVersion');

  var version = shortRaw == null ? null : _normalizeVersionTriple(shortRaw);
  var build = _parseBuildNumber(buildRaw);
  if (version == null && buildRaw != null && buildRaw.contains('.')) {
    final fallback = _normalizeVersionTriple(buildRaw);
    if (fallback != null) {
      version = fallback;
      build = null;
    }
  }
  if (version == null) {
    throw const DesktopUpdateException('无法读取当前版本信息');
  }
  return AppVersion(version, build);
}

/// 从可执行文件路径推出 macOS `Info.plist` 路径；无法推出时返回 `null`。
///
/// 正常形态：`/Applications/legado_cross.app/Contents/MacOS/legado_cross`
/// → `/Applications/legado_cross.app/Contents/Info.plist`。
String? macOsInfoPlistPathFromExecutable(String executablePath) {
  final normalized = executablePath.trim().replaceAll('\\', '/');
  if (normalized.isEmpty) return null;
  final segments = normalized.split('/');
  for (var i = segments.length - 1; i >= 0; i--) {
    final segment = segments[i];
    if (segment.length > 4 && segment.toLowerCase().endsWith('.app')) {
      final appPath = segments.sublist(0, i + 1).join('/');
      return '$appPath/Contents/Info.plist';
    }
  }
  for (var i = segments.length - 2; i >= 0; i--) {
    if (segments[i] == 'Contents' && i > 0) {
      final appPath = segments.sublist(0, i).join('/');
      return '$appPath/Contents/Info.plist';
    }
  }
  return null;
}

/// 宽容解析版本文本（如 `1.0.14+15`、`v1.0.14`、`1.2`）。
///
/// 无法识别版本主体时返回 `0.0.0`（保留可解析的 build）；不抛异常。
AppVersion parseDesktopVersionText(String raw) {
  var text = raw.trim();
  if (text.isEmpty) return const AppVersion('0.0.0', null);
  if (text.startsWith('v') || text.startsWith('V')) {
    text = text.substring(1).trim();
  }
  int? build;
  var versionPart = text;
  final plusIndex = text.indexOf('+');
  if (plusIndex >= 0) {
    versionPart = text.substring(0, plusIndex).trim();
    build = _parseLeadingInt(text.substring(plusIndex + 1).trim());
  }
  final triple = _normalizeVersionTriple(versionPart);
  if (triple == null) return AppVersion('0.0.0', build);
  return AppVersion(triple, build);
}

/// 读取 macOS 应用版本（默认从 [Platform.resolvedExecutable] 推出的
/// `Info.plist` 读取）。
Future<AppVersion> readMacOsAppVersion({String? executablePath}) async {
  final resolved = executablePath ?? Platform.resolvedExecutable;
  final plistPath = macOsInfoPlistPathFromExecutable(resolved);
  if (plistPath == null) {
    throw const DesktopUpdateException('无法读取当前版本信息');
  }
  String content;
  try {
    final file = File(plistPath);
    if (!await file.exists()) {
      throw const DesktopUpdateException('无法读取当前版本信息');
    }
    content = await file.readAsString();
  } on DesktopUpdateException {
    rethrow;
  } catch (_) {
    throw const DesktopUpdateException('无法读取当前版本信息');
  }
  return parseMacOsBundleVersion(content);
}

/// 读取当前平台应用版本（桌面平台实现）。
///
/// - macOS：读取 `.app/Contents/Info.plist`；
/// - Linux：解析 `--dart-define=APP_VERSION`（默认 `0.0.0`）；
/// - Windows / iOS / 其它：走原生通道，本模块抛 [DesktopUpdateException]。
Future<AppVersion> readDesktopAppVersion({
  AppUpdatePlatform? platform,
  String? executablePath,
}) async {
  final target = platform ?? currentAppUpdatePlatform();
  switch (target) {
    case AppUpdatePlatform.macos:
      return readMacOsAppVersion(executablePath: executablePath);
    case AppUpdatePlatform.linux:
      return parseDesktopVersionText(desktopLinuxAppVersionDefine);
    case AppUpdatePlatform.windows:
    case AppUpdatePlatform.ios:
    case AppUpdatePlatform.android:
    case null:
      throw const DesktopUpdateException('当前平台不支持桌面更新版本读取');
  }
}

// ---------------------------------------------------------------------------
// 解压
// ---------------------------------------------------------------------------

String _psSingleQuote(String value) => "'${value.replaceAll("'", "''")}'";

/// 构造解压归档所需的系统命令（按顺序尝试；首个为主命令，其余为兜底）。
///
/// - Windows：`powershell Expand-Archive`，兜底 `tar -xf`；
/// - macOS：`ditto -x -k`，兜底 `unzip -o -q -d`；
/// - Linux：`tar -xzf`。
List<DesktopCommand> buildExtractCommands({
  required AppUpdatePlatform platform,
  required String archivePath,
  required String destinationDir,
}) {
  switch (platform) {
    case AppUpdatePlatform.windows:
      return <DesktopCommand>[
        DesktopCommand('powershell', <String>[
          '-NoProfile',
          '-NonInteractive',
          '-ExecutionPolicy',
          'Bypass',
          '-Command',
          "\$ErrorActionPreference = 'Stop'; "
              'Expand-Archive -LiteralPath ${_psSingleQuote(archivePath)} '
              '-DestinationPath ${_psSingleQuote(destinationDir)} -Force',
        ]),
        DesktopCommand('tar', <String>[
          '-xf',
          archivePath,
          '-C',
          destinationDir,
        ]),
      ];
    case AppUpdatePlatform.macos:
      return <DesktopCommand>[
        DesktopCommand('ditto', <String>[
          '-x',
          '-k',
          archivePath,
          destinationDir,
        ]),
        DesktopCommand('unzip', <String>[
          '-o',
          '-q',
          archivePath,
          '-d',
          destinationDir,
        ]),
      ];
    case AppUpdatePlatform.linux:
      return <DesktopCommand>[
        DesktopCommand('tar', <String>[
          '-xzf',
          archivePath,
          '-C',
          destinationDir,
        ]),
      ];
    case AppUpdatePlatform.android:
    case AppUpdatePlatform.ios:
      throw const DesktopUpdateException('当前平台不支持解压桌面更新包');
  }
}

/// 把已下载的归档解压到 [stagingDir]（先清空该目录），失败抛
/// [DesktopUpdateException]。
Future<void> extractDesktopUpdateArchive({
  required AppUpdatePlatform platform,
  required String archivePath,
  required Directory stagingDir,
  DesktopProcessRunner? runner,
}) async {
  final commands = buildExtractCommands(
    platform: platform,
    archivePath: archivePath,
    destinationDir: stagingDir.path,
  );
  if (!await _isFile(archivePath)) {
    throw const DesktopUpdateException('更新压缩包不存在，请重新下载');
  }
  try {
    if (await stagingDir.exists()) {
      await stagingDir.delete(recursive: true);
    }
    await stagingDir.create(recursive: true);
  } catch (_) {
    throw const DesktopUpdateException('无法准备更新暂存目录');
  }
  final run = runner ?? _defaultProcessRunner;
  // 解压前先校验归档成员名（zip 读中央目录，tar.gz 用 tar -tzf 列出）：解压工具
  // 可能把 `../` 或绝对路径成员写到暂存目录之外，事后遍历暂存目录看不到这些
  // 文件，因此必须在解压前拒绝；无法解析成员列表时交由解压命令报错。
  await _ensureArchiveMembersSafe(
    platform: platform,
    archivePath: archivePath,
    stagingDir: stagingDir,
    runner: run,
  );
  Object? lastFailure;
  for (final command in commands) {
    ProcessResult result;
    try {
      result = await run(command.executable, command.arguments);
    } catch (error) {
      lastFailure = error;
      continue;
    }
    if (result.exitCode == 0) {
      // PowerShell 在部分版本下 Expand-Archive 失败仍返回 0，因此再确认暂存目录
      // 确实有内容，否则继续尝试兜底命令。
      if (!await _directoryHasEntries(stagingDir.path)) {
        lastFailure = 'exit=0 但暂存目录为空';
        continue;
      }
      // 解压后校验暂存目录内所有条目都落在暂存目录内；发现越界条目会删除暂存
      // 目录并抛异常（不再尝试兜底命令：归档本身不可信）。
      await validateDesktopStagingContainment(stagingDir);
      return;
    }
    lastFailure = 'exit=${result.exitCode} stderr=${result.stderr}';
  }
  throw DesktopUpdateException(
    '无法解压更新包，请重新下载',
    details: lastFailure?.toString(),
  );
}

int _readUint16(List<int> bytes, int offset) =>
    bytes[offset] | (bytes[offset + 1] << 8);

int _readUint32(List<int> bytes, int offset) =>
    bytes[offset] |
    (bytes[offset + 1] << 8) |
    (bytes[offset + 2] << 16) |
    (bytes[offset + 3] << 24);

/// 读取 zip 归档中央目录中的全部成员名；非 zip / 结构异常 / zip64 时返回 `null`。
Future<List<String>?> _readZipMemberNames(String archivePath) async {
  RandomAccessFile? handle;
  try {
    final file = File(archivePath);
    final length = await file.length();
    if (length < 22) return null;
    handle = await file.open();
    final tailSize = length < 22 + 65535 ? length : 22 + 65535;
    await handle.setPosition(length - tailSize);
    final tail = await handle.read(tailSize);
    var eocd = -1;
    for (var i = tail.length - 22; i >= 0; i--) {
      if (tail[i] == 0x50 &&
          tail[i + 1] == 0x4B &&
          tail[i + 2] == 0x05 &&
          tail[i + 3] == 0x06) {
        eocd = i;
        break;
      }
    }
    if (eocd < 0) return null;
    final entryCount = _readUint16(tail, eocd + 10);
    final centralSize = _readUint32(tail, eocd + 12);
    final centralOffset = _readUint32(tail, eocd + 16);
    // zip64 扩展字段不在本解析器覆盖范围，交给解压命令与解压后校验处理。
    if (centralOffset == 0xFFFFFFFF || centralSize == 0xFFFFFFFF) return null;
    await handle.setPosition(centralOffset);
    final central = await handle.read(centralSize);
    final names = <String>[];
    var position = 0;
    for (var i = 0; i < entryCount; i++) {
      if (position + 46 > central.length) return null;
      if (central[position] != 0x50 ||
          central[position + 1] != 0x4B ||
          central[position + 2] != 0x01 ||
          central[position + 3] != 0x02) {
        return null;
      }
      final nameLength = _readUint16(central, position + 28);
      final extraLength = _readUint16(central, position + 30);
      final commentLength = _readUint16(central, position + 32);
      final nameStart = position + 46;
      if (nameStart + nameLength > central.length) return null;
      names.add(
        utf8.decode(
          central.sublist(nameStart, nameStart + nameLength),
          allowMalformed: true,
        ),
      );
      position = nameStart + nameLength + extraLength + commentLength;
    }
    return names;
  } catch (_) {
    return null;
  } finally {
    try {
      await handle?.close();
    } catch (_) {
      // 关闭失败不影响结果。
    }
  }
}

/// 通过 `tar -tzf` 列出 Linux tar.gz 归档的成员名；失败返回 `null`。
Future<List<String>?> _readTarMemberNames({
  required String archivePath,
  required DesktopProcessRunner runner,
}) async {
  try {
    final result = await runner('tar', <String>['-tzf', archivePath]);
    if (result.exitCode != 0) return null;
    final stdout = result.stdout;
    if (stdout is! String) return null;
    return stdout
        .split('\n')
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList();
  } catch (_) {
    return null;
  }
}

/// 解压前拒绝含 `..` 路径段或绝对路径的归档成员；发现即删除暂存目录并抛异常。
Future<void> _ensureArchiveMembersSafe({
  required AppUpdatePlatform platform,
  required String archivePath,
  required Directory stagingDir,
  required DesktopProcessRunner runner,
}) async {
  final List<String>? names;
  if (platform == AppUpdatePlatform.linux) {
    names = await _readTarMemberNames(
      archivePath: archivePath,
      runner: runner,
    );
  } else {
    names = await _readZipMemberNames(archivePath);
  }
  if (names == null) return;
  for (final name in names) {
    if (_containsParentTraversal(name) || _isAbsoluteArchivePath(name)) {
      try {
        if (await stagingDir.exists()) {
          await stagingDir.delete(recursive: true);
        }
      } catch (_) {
        // 清理失败不掩盖越界错误。
      }
      throw DesktopUpdateException('更新包包含越界条目，已拒绝安装', details: name);
    }
  }
}

/// 校验暂存目录内所有条目都位于暂存目录内（防止归档成员路径穿越 / 符号链接逃逸）。
///
/// 解压工具（Expand-Archive / ditto / unzip / tar）的默认行为可能把 `../` 成员、
/// 绝对路径成员或指向外部的符号链接带进暂存目录，因此解压后逐项检查：
/// - 符号链接目标为绝对路径、无法解析（悬空）或解析后落在暂存目录之外 → 拒绝；
/// - 普通文件 / 目录的真实路径落在暂存目录之外 → 拒绝；
/// - POSIX 上检测到硬链接（链接数 > 1，可能与外部文件共享内容）→ 拒绝。
///
/// 发现越界条目时删除整个 [stagingDir] 并抛 [DesktopUpdateException]；校验通过
/// 时返回 `null`。
Future<void> validateDesktopStagingContainment(Directory stagingDir) async {
  Future<Never> reject(String message, {String? details}) async {
    try {
      if (await stagingDir.exists()) {
        await stagingDir.delete(recursive: true);
      }
    } catch (_) {
      // 清理失败不掩盖原始越界错误。
    }
    throw DesktopUpdateException(message, details: details);
  }

  if (!await _isDirectory(stagingDir.path)) {
    throw const DesktopUpdateException('更新暂存目录不存在');
  }
  String root;
  try {
    root = await stagingDir.resolveSymbolicLinks();
  } catch (error) {
    await reject('无法校验更新包内容', details: error.toString());
  }

  final entries = <FileSystemEntity>[];
  try {
    await for (final entry in stagingDir.list(
      recursive: true,
      followLinks: false,
    )) {
      entries.add(entry);
    }
  } catch (error) {
    await reject('无法校验更新包内容', details: error.toString());
  }

  for (final entry in entries) {
    final relative = _relativePath(entry.path, stagingDir.path);
    if (_containsParentTraversal(relative) || _isAbsoluteArchivePath(relative)) {
      await reject('更新包包含越界条目，已拒绝安装', details: relative);
    }
    if (entry is Link) {
      String target;
      try {
        target = await entry.target();
      } catch (_) {
        await reject('更新包包含无法读取的符号链接', details: relative);
      }
      if (_isAbsoluteArchivePath(target)) {
        await reject(
          '更新包包含越界条目，已拒绝安装',
          details: '$relative -> $target',
        );
      }
    }
    String resolved;
    try {
      resolved = await entry.resolveSymbolicLinks();
    } catch (error) {
      // 悬空符号链接或无法解析的条目一律拒绝。
      await reject(
        '更新包包含无法解析的条目，已拒绝安装',
        details: '$relative ($error)',
      );
    }
    if (!_isPathWithin(root, resolved)) {
      await reject(
        '更新包包含越界条目，已拒绝安装',
        details: '$relative -> $resolved',
      );
    }
  }

  final hardLink = await _findHardLinkedEntry(root);
  if (hardLink != null) {
    await reject(
      '更新包包含硬链接条目，已拒绝安装',
      details: _relativePath(hardLink, root),
    );
  }
}

/// 取 [path] 相对 [base] 的部分；不在 [base] 下时原样返回。
String _relativePath(String path, String base) {
  var normalizedBase = base;
  while (normalizedBase.length > 1 &&
      (normalizedBase.endsWith('/') || normalizedBase.endsWith('\\'))) {
    normalizedBase = normalizedBase.substring(0, normalizedBase.length - 1);
  }
  if (path.length > normalizedBase.length &&
      path.startsWith(normalizedBase) &&
      (path[normalizedBase.length] == '/' ||
          path[normalizedBase.length] == '\\')) {
    return path.substring(normalizedBase.length + 1);
  }
  return path;
}

/// 归档成员 / 符号链接目标是否为绝对路径（`/`、`\\`、`C:` 开头）。
bool _isAbsoluteArchivePath(String path) {
  final value = path.trim();
  if (value.isEmpty) return false;
  if (value.startsWith('/') || value.startsWith('\\')) return true;
  return RegExp(r'^[A-Za-z]:').hasMatch(value);
}

/// 路径分段中是否含 `..`（归档成员路径穿越）。
bool _containsParentTraversal(String path) {
  for (final segment in path.split(RegExp(r'[/\\]'))) {
    if (segment == '..') return true;
  }
  return false;
}

/// [candidate] 是否位于 [root] 之内（含 root 自身）；Windows 下大小写不敏感。
bool _isPathWithin(String root, String candidate) {
  final sep = Platform.pathSeparator;
  String trimTrailing(String value) {
    var result = value;
    while (result.length > 1 &&
        (result.endsWith('/') || result.endsWith('\\'))) {
      result = result.substring(0, result.length - 1);
    }
    return result;
  }

  final normalizedRoot = trimTrailing(root);
  final normalizedCandidate = trimTrailing(candidate);
  if (Platform.isWindows) {
    final rootLower = normalizedRoot.toLowerCase();
    final candidateLower = normalizedCandidate.toLowerCase();
    return candidateLower == rootLower ||
        candidateLower.startsWith('$rootLower$sep');
  }
  return normalizedCandidate == normalizedRoot ||
      normalizedCandidate.startsWith('$normalizedRoot$sep');
}

/// POSIX 上查找暂存目录中的硬链接文件（链接数 > 1）；Windows 返回 `null`。
///
/// 硬链接不改变路径解析，但可能与外部文件共享 inode，解压阶段不应出现。
/// `find` 不可用时跳过检测，不阻塞更新流程。
Future<String?> _findHardLinkedEntry(String root) async {
  if (Platform.isWindows) return null;
  try {
    final result = await Process.run('find', <String>[
      root,
      '-type',
      'f',
      '-links',
      '+1',
      '-print',
    ]);
    if (result.exitCode != 0) return null;
    final stdout = result.stdout;
    if (stdout is! String) return null;
    for (final line in stdout.split('\n')) {
      final trimmed = line.trim();
      if (trimmed.isNotEmpty) return trimmed;
    }
  } catch (_) {
    // find 不可用时跳过。
  }
  return null;
}

// ---------------------------------------------------------------------------
// 布局校验
// ---------------------------------------------------------------------------

/// 通过布局校验的暂存更新内容。
class DesktopStagedUpdate {
  const DesktopStagedUpdate({
    required this.platform,
    required this.stagingDir,
    required this.executablePath,
    this.appBundleName,
  });

  final AppUpdatePlatform platform;

  /// 解压后的暂存目录。
  final Directory stagingDir;

  /// 暂存目录中新版本可执行文件路径。
  final String executablePath;

  /// macOS：暂存目录中唯一的 `*.app` 名称（如 `legado_cross.app`）。
  final String? appBundleName;

  @override
  String toString() =>
      'DesktopStagedUpdate($platform, $executablePath, $appBundleName)';
}

/// 校验解压后的目录布局；不合法抛 [DesktopUpdateException]（中文消息）。
///
/// - Windows：含 `legado_cross.exe` 与 `data/flutter_assets/AssetManifest.bin`；
/// - macOS：顶层恰含一个 `*.app`，且含 `Contents/MacOS/legado_cross` 与
///   `Contents/Info.plist`；
/// - Linux：含 `legado_cross`、`data/`、`lib/`。
Future<DesktopStagedUpdate> validateDesktopStagingLayout({
  required AppUpdatePlatform platform,
  required Directory stagingDir,
}) async {
  switch (platform) {
    case AppUpdatePlatform.windows:
      return _validateWindowsStaging(stagingDir);
    case AppUpdatePlatform.macos:
      return _validateMacOsStaging(stagingDir);
    case AppUpdatePlatform.linux:
      return _validateLinuxStaging(stagingDir);
    case AppUpdatePlatform.android:
    case AppUpdatePlatform.ios:
      throw const DesktopUpdateException('当前平台不支持桌面更新');
  }
}

Future<DesktopStagedUpdate> _validateWindowsStaging(Directory stagingDir) async {
  if (!await _isDirectory(stagingDir.path)) {
    throw const DesktopUpdateException('更新暂存目录不存在');
  }
  final executablePath = _joinPath(
    stagingDir.path,
    desktopWindowsExecutableName,
  );
  if (!await _isFile(executablePath)) {
    throw const DesktopUpdateException('更新包内容不完整：缺少 legado_cross.exe');
  }
  final manifestPath = _joinPath(
    _joinPath(_joinPath(stagingDir.path, 'data'), 'flutter_assets'),
    'AssetManifest.bin',
  );
  if (!await _isFile(manifestPath)) {
    throw const DesktopUpdateException('更新包内容不完整：缺少 Flutter 资源清单');
  }
  return DesktopStagedUpdate(
    platform: AppUpdatePlatform.windows,
    stagingDir: stagingDir,
    executablePath: executablePath,
  );
}

Future<DesktopStagedUpdate> _validateMacOsStaging(Directory stagingDir) async {
  if (!await _isDirectory(stagingDir.path)) {
    throw const DesktopUpdateException('更新暂存目录不存在');
  }
  final entries = await stagingDir.list(followLinks: false).toList();
  final appNames = <String>[];
  for (final entry in entries) {
    if (entry is! Directory) continue;
    final name = _basename(entry.path);
    if (name.length > 4 && name.toLowerCase().endsWith('.app')) {
      appNames.add(name);
    }
  }
  if (appNames.length != 1) {
    throw const DesktopUpdateException('更新包内容不完整：未找到唯一的 .app 应用包');
  }
  final appName = appNames.single;
  final appPath = _joinPath(stagingDir.path, appName);
  final contentsPath = _joinPath(appPath, 'Contents');
  final executablePath = _joinPath(
    _joinPath(contentsPath, 'MacOS'),
    desktopPosixExecutableName,
  );
  final plistPath = _joinPath(contentsPath, 'Info.plist');
  if (!await _isFile(executablePath) || !await _isFile(plistPath)) {
    throw const DesktopUpdateException('更新包内容不完整：macOS 应用包缺少可执行文件或 Info.plist');
  }
  return DesktopStagedUpdate(
    platform: AppUpdatePlatform.macos,
    stagingDir: stagingDir,
    executablePath: executablePath,
    appBundleName: appName,
  );
}

Future<DesktopStagedUpdate> _validateLinuxStaging(Directory stagingDir) async {
  if (!await _isDirectory(stagingDir.path)) {
    throw const DesktopUpdateException('更新暂存目录不存在');
  }
  final executablePath = _joinPath(stagingDir.path, desktopPosixExecutableName);
  if (!await _isFile(executablePath)) {
    throw const DesktopUpdateException('更新包内容不完整：缺少 legado_cross');
  }
  final hasData = await _isDirectory(_joinPath(stagingDir.path, 'data'));
  final hasLib = await _isDirectory(_joinPath(stagingDir.path, 'lib'));
  if (!hasData || !hasLib) {
    throw const DesktopUpdateException('更新包内容不完整：缺少 data 或 lib 目录');
  }
  return DesktopStagedUpdate(
    platform: AppUpdatePlatform.linux,
    stagingDir: stagingDir,
    executablePath: executablePath,
  );
}

// ---------------------------------------------------------------------------
// 替换脚本生成（纯输入 → 脚本文本 + 启动参数）
// ---------------------------------------------------------------------------

/// 生成替换脚本所需的全部输入。
class DesktopApplyRequest {
  const DesktopApplyRequest({
    required this.platform,
    required this.appPid,
    required this.stagingDir,
    required this.targetPath,
    required this.backupDir,
    required this.executablePath,
    required this.resultPath,
    this.stagedAppName,
  }) : assert(appPid > 0);

  final AppUpdatePlatform platform;

  /// 当前应用进程 PID；脚本等待该进程退出后再替换文件。
  final int appPid;

  /// 解压后的暂存目录。
  final String stagingDir;

  /// 替换目标：
  /// - Windows：安装目录（含 `legado_cross.exe`）；
  /// - Linux：安装目录；
  /// - macOS：被替换的 `.app` 完整路径（如 `/Applications/legado_cross.app`）。
  final String targetPath;

  /// 备份目录（旧内容写入其中；macOS 使用其下 `previous` 子目录）。
  final String backupDir;

  /// 替换完成后要启动的新版本可执行文件完整路径。
  final String executablePath;

  /// 结果 JSON 路径（`<support>/app_updates/apply_result.json`）。
  final String resultPath;

  /// macOS：暂存目录中的 `.app` 名称；缺省取 [targetPath] 的 basename。
  final String? stagedAppName;
}

/// 生成好的替换脚本与分离启动参数。
class DesktopApplyScript {
  const DesktopApplyScript({
    required this.platform,
    required this.scriptPath,
    required this.scriptContent,
    required this.launcherExecutable,
    required this.launcherArguments,
  });

  final AppUpdatePlatform platform;

  /// 脚本写入路径。
  final String scriptPath;

  /// 脚本文本（不含 UTF-8 BOM；Windows 写入时由
  /// [writeDesktopApplyScript] 补 BOM）。
  final String scriptContent;

  /// 分离启动脚本的可执行文件：Windows 为 `powershell`，macOS/Linux 为 `/bin/sh`。
  final String launcherExecutable;

  /// 分离启动脚本的参数列表（路径作为独立参数传递，不拼接 shell 字符串）。
  final List<String> launcherArguments;

  @override
  String toString() =>
      'DesktopApplyScript($platform, $launcherExecutable, $scriptPath)';
}

/// 纯函数：由 [request] 生成脚本文本与启动参数。
///
/// 路径不写入脚本正文（Windows 走 PowerShell 命名参数，macOS/Linux 走位置参数），
/// 因此空格、引号、中文路径均不会破坏脚本；脚本内部所有变量展开都加双引号。
DesktopApplyScript buildDesktopApplyScript({
  required DesktopApplyRequest request,
  required String scriptPath,
}) {
  switch (request.platform) {
    case AppUpdatePlatform.windows:
      return DesktopApplyScript(
        platform: request.platform,
        scriptPath: scriptPath,
        scriptContent: _windowsApplyScript,
        launcherExecutable: 'powershell',
        launcherArguments: <String>[
          '-NoProfile',
          '-NonInteractive',
          '-ExecutionPolicy',
          'Bypass',
          '-File',
          scriptPath,
          '-AppPid',
          '${request.appPid}',
          '-StagingDir',
          request.stagingDir,
          '-InstallDir',
          request.targetPath,
          '-BackupDir',
          request.backupDir,
          '-Executable',
          request.executablePath,
          '-ResultPath',
          request.resultPath,
        ],
      );
    case AppUpdatePlatform.macos:
      final appName = request.stagedAppName ?? _basename(request.targetPath);
      if (appName.isEmpty) {
        throw const DesktopUpdateException('缺少 macOS 应用包名称');
      }
      return DesktopApplyScript(
        platform: request.platform,
        scriptPath: scriptPath,
        scriptContent: _macOsApplyScript,
        launcherExecutable: '/bin/sh',
        launcherArguments: <String>[
          scriptPath,
          '${request.appPid}',
          request.stagingDir,
          request.targetPath,
          request.backupDir,
          request.executablePath,
          request.resultPath,
          appName,
        ],
      );
    case AppUpdatePlatform.linux:
      return DesktopApplyScript(
        platform: request.platform,
        scriptPath: scriptPath,
        scriptContent: _linuxApplyScript,
        launcherExecutable: '/bin/sh',
        launcherArguments: <String>[
          scriptPath,
          '${request.appPid}',
          request.stagingDir,
          request.targetPath,
          request.backupDir,
          request.executablePath,
          request.resultPath,
        ],
      );
    case AppUpdatePlatform.android:
    case AppUpdatePlatform.ios:
      throw const DesktopUpdateException('当前平台不支持桌面更新');
  }
}

/// 写入替换脚本并返回 [DesktopApplyScript]。
///
/// Windows 脚本以 UTF-8 BOM 写入，确保 Windows PowerShell 5.1 正确解码中文消息；
/// macOS / Linux 脚本以无 BOM 的 UTF-8 写入。
Future<DesktopApplyScript> writeDesktopApplyScript({
  required DesktopApplyRequest request,
  required String scriptPath,
}) async {
  final script = buildDesktopApplyScript(
    request: request,
    scriptPath: scriptPath,
  );
  try {
    final file = File(scriptPath);
    final parent = file.parent;
    if (!await parent.exists()) {
      await parent.create(recursive: true);
    }
    if (request.platform == AppUpdatePlatform.windows) {
      await file.writeAsBytes(<int>[
        0xEF,
        0xBB,
        0xBF,
        ...utf8.encode(script.scriptContent),
      ], flush: true);
    } else {
      await file.writeAsString(script.scriptContent, flush: true);
    }
  } catch (_) {
    throw const DesktopUpdateException('无法写入更新脚本');
  }
  return script;
}

/// 分离启动已生成的替换脚本（不等待脚本结束，不阻塞当前进程退出）。
Future<void> startApplyScript(
  DesktopApplyScript script, {
  DesktopProcessStarter? starter,
}) async {
  final start = starter ?? _defaultProcessStarter;
  try {
    await start(script.launcherExecutable, script.launcherArguments);
  } catch (_) {
    throw const DesktopUpdateException('无法启动更新替换程序');
  }
}

/// 一步完成：写入脚本并分离启动。
Future<DesktopApplyScript> startDesktopApply({
  required DesktopApplyRequest request,
  required String scriptPath,
  DesktopProcessStarter? starter,
}) async {
  final script = await writeDesktopApplyScript(
    request: request,
    scriptPath: scriptPath,
  );
  await startApplyScript(script, starter: starter);
  return script;
}

// ---------------------------------------------------------------------------
// 结果读取与清理
// ---------------------------------------------------------------------------

/// 替换脚本写入的结果（`apply_result.json`）。
class DesktopApplyResult {
  const DesktopApplyResult({
    required this.status,
    required this.error,
    this.warning = '',
    required this.at,
  });

  /// `success` 或 `failed`。
  final String status;

  /// 失败原因（成功时为空串）。
  final String error;

  /// 成功后的非致命警告（如新版本已替换但启动失败）；无警告时为空串。
  final String warning;

  /// 结果写入时间（UTC）；无法解析时为 `null`。
  final DateTime? at;

  bool get isSuccess => status == desktopApplySuccessStatus;

  bool get isFailure => status == desktopApplyFailedStatus;

  @override
  String toString() => 'DesktopApplyResult($status, $error, $warning, $at)';
}

/// 读取 `<supportDir>/app_updates/apply_result.json`；不存在或损坏返回 `null`。
Future<DesktopApplyResult?> readApplyResult(Directory supportDir) async {
  final path = desktopApplyResultPath(supportDir);
  String raw;
  try {
    final file = File(path);
    if (!await file.exists()) return null;
    raw = await file.readAsString();
  } catch (_) {
    return null;
  }
  if (raw.startsWith('\uFEFF')) raw = raw.substring(1);
  Object? decoded;
  try {
    decoded = jsonDecode(raw);
  } on FormatException {
    return null;
  }
  if (decoded is! Map) return null;
  final status = decoded['status'];
  if (status is! String || status.isEmpty) return null;
  final errorRaw = decoded['error'];
  final warningRaw = decoded['warning'];
  final atRaw = decoded['at'];
  DateTime? at;
  if (atRaw is String) {
    at = DateTime.tryParse(atRaw)?.toUtc();
  } else if (atRaw is int) {
    at = DateTime.fromMillisecondsSinceEpoch(atRaw, isUtc: true);
  }
  return DesktopApplyResult(
    status: status,
    error: errorRaw is String ? errorRaw : '',
    warning: warningRaw is String ? warningRaw : '',
    at: at,
  );
}

/// 删除替换结果文件（含 `.tmp` 残留）；不存在时为空操作。
Future<void> clearApplyResult(Directory supportDir) async {
  final path = desktopApplyResultPath(supportDir);
  for (final candidate in <String>[path, '$path.tmp']) {
    try {
      final file = File(candidate);
      if (await file.exists()) await file.delete();
    } catch (_) {
      // 清理失败不影响后续流程。
    }
  }
}

/// 递归删除任意更新工作目录；不存在或删除失败时静默返回。
Future<void> deleteDesktopUpdateDirectory(String path) async {
  try {
    final dir = Directory(path);
    if (await dir.exists()) await dir.delete(recursive: true);
  } catch (_) {
    // 清理失败不影响后续流程。
  }
}

/// 清理暂存目录（`<supportDir>/app_updates/staging`）。
Future<void> cleanupDesktopUpdateStaging(Directory supportDir) =>
    deleteDesktopUpdateDirectory(desktopUpdateStagingPath(supportDir));

/// 清理备份目录（`<supportDir>/app_updates/backup`）。
Future<void> cleanupDesktopUpdateBackup(Directory supportDir) =>
    deleteDesktopUpdateDirectory(desktopUpdateBackupPath(supportDir));

/// 清理暂存目录与备份目录。
Future<void> cleanupDesktopUpdateWorkDirs(Directory supportDir) async {
  await cleanupDesktopUpdateStaging(supportDir);
  await cleanupDesktopUpdateBackup(supportDir);
}

// ---------------------------------------------------------------------------
// Windows PowerShell 替换脚本
// ---------------------------------------------------------------------------

const String _windowsApplyScript = r'''
# legado-cross 桌面更新替换助手（Windows）
# 由应用生成并在当前进程退出后执行：
#   等待 AppPid 退出（上限 60s，每 250ms 轮询）→ 备份旧安装目录内容到 BackupDir
#   → 复制 StagingDir 覆盖 InstallDir → 失败回滚（回滚失败也写入 error）
#   → 启动 Executable（启动失败不回滚，仅记录 warning）→ 写 ResultPath。
# 结果 JSON 为 {status, error, warning, at}；status 为 success 或 failed。
param(
  [Parameter(Mandatory = $true)][int]$AppPid,
  [Parameter(Mandatory = $true)][string]$StagingDir,
  [Parameter(Mandatory = $true)][string]$InstallDir,
  [Parameter(Mandatory = $true)][string]$BackupDir,
  [Parameter(Mandatory = $true)][string]$Executable,
  [Parameter(Mandatory = $true)][string]$ResultPath
)

$ErrorActionPreference = 'Stop'
$WaitTimeoutSeconds = 60
$WaitIntervalMs = 250
$script:HadInstall = $false
$script:BackedUp = $false

function Write-Result {
  param([string]$Status, [string]$ErrorText, [string]$WarningText = '')
  try {
    $parent = Split-Path -Parent $ResultPath
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
      New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    $payload = [ordered]@{
      status = $Status
      error = $ErrorText
      warning = $WarningText
      at = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
    } | ConvertTo-Json -Compress
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    $tmp = $ResultPath + '.tmp'
    [System.IO.File]::WriteAllText($tmp, $payload, $utf8)
    if (Test-Path -LiteralPath $ResultPath) {
      Remove-Item -LiteralPath $ResultPath -Force
    }
    Move-Item -LiteralPath $tmp -Destination $ResultPath -Force
  } catch {
    # 结果文件写入失败不应阻断后续流程。
  }
}

function Wait-AppExit {
  $deadline = (Get-Date).AddSeconds($WaitTimeoutSeconds)
  while ($true) {
    $proc = Get-Process -Id $AppPid -ErrorAction SilentlyContinue
    if ($null -eq $proc) { return $true }
    if ((Get-Date) -ge $deadline) { return $false }
    Start-Sleep -Milliseconds $WaitIntervalMs
  }
}

function Backup-Install {
  if (-not (Test-Path -LiteralPath $InstallDir -PathType Container)) { return }
  $script:HadInstall = $true
  if (-not (Test-Path -LiteralPath $BackupDir)) {
    New-Item -ItemType Directory -Path $BackupDir -Force | Out-Null
  }
  foreach ($item in @(Get-ChildItem -LiteralPath $InstallDir -Force -ErrorAction Stop)) {
    Copy-Item -LiteralPath $item.FullName -Destination $BackupDir -Recurse -Force -ErrorAction Stop
  }
  $script:BackedUp = $true
}

function Copy-Staging {
  if (-not (Test-Path -LiteralPath $StagingDir -PathType Container)) {
    throw '更新暂存目录不存在'
  }
  if (-not (Test-Path -LiteralPath $InstallDir)) {
    New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null
  }
  foreach ($item in @(Get-ChildItem -LiteralPath $StagingDir -Force -ErrorAction Stop)) {
    Copy-Item -LiteralPath $item.FullName -Destination $InstallDir -Recurse -Force -ErrorAction Stop
  }
}

function Restore-Backup {
  if ($script:BackedUp) {
    if (Test-Path -LiteralPath $InstallDir) {
      foreach ($item in @(Get-ChildItem -LiteralPath $InstallDir -Force -ErrorAction Stop)) {
        Remove-Item -LiteralPath $item.FullName -Recurse -Force -ErrorAction Stop
      }
    }
    if (-not (Test-Path -LiteralPath $InstallDir)) {
      New-Item -ItemType Directory -Path $InstallDir -Force -ErrorAction Stop | Out-Null
    }
    foreach ($item in @(Get-ChildItem -LiteralPath $BackupDir -Force -ErrorAction Stop)) {
      Copy-Item -LiteralPath $item.FullName -Destination $InstallDir -Recurse -Force -ErrorAction Stop
    }
    return
  }
  if (-not $script:HadInstall -and (Test-Path -LiteralPath $InstallDir)) {
    Remove-Item -LiteralPath $InstallDir -Recurse -Force -ErrorAction Stop
  }
}

try {
  if (-not (Wait-AppExit)) {
    Write-Result -Status 'failed' -ErrorText '等待应用退出超时，未替换任何文件'
    exit 1
  }
  Backup-Install
  Copy-Staging
  if (-not (Test-Path -LiteralPath $Executable -PathType Leaf)) {
    throw '未找到新版本可执行文件'
  }
} catch {
  $reason = $_.Exception.Message
  $rollbackError = ''
  try {
    Restore-Backup
  } catch {
    $rollbackError = $_.Exception.Message
  }
  if ($rollbackError) {
    $reason = "$reason；回滚失败：$rollbackError"
  }
  Write-Result -Status 'failed' -ErrorText $reason
  exit 1
}

# 文件替换已完成：启动新版本失败不回滚（回滚会破坏已成功替换的新版本），仅记录警告。
$launchWarning = ''
try {
  Start-Process -FilePath $Executable -ErrorAction Stop | Out-Null
} catch {
  $launchWarning = '新版本已替换，但启动失败：' + $_.Exception.Message
}
Write-Result -Status 'success' -ErrorText '' -WarningText $launchWarning
exit 0
''';

// ---------------------------------------------------------------------------
// macOS /bin/sh 替换脚本
// ---------------------------------------------------------------------------

const String _posixScriptHelpers = r'''
WAIT_TICKS=240
WAIT_INTERVAL_SECONDS=0.25

wait_for_exit() {
  ticks=0
  while kill -0 "$APP_PID" 2>/dev/null; do
    ticks=$((ticks + 1))
    if [ "$ticks" -gt "$WAIT_TICKS" ]; then
      return 1
    fi
    sleep "$WAIT_INTERVAL_SECONDS"
  done
  return 0
}

json_escape() {
  printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | tr '\n\r\t' '   '
}

write_result() {
  status="$1"
  error_text="$2"
  escaped=$(json_escape "$error_text")
  at=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  dir=$(dirname "$RESULT_PATH")
  [ -d "$dir" ] || mkdir -p "$dir" 2>/dev/null || true
  tmp="${RESULT_PATH}.tmp"
  printf '{"status":"%s","error":"%s","at":"%s"}\n' "$status" "$escaped" "$at" > "$tmp" 2>/dev/null || return 0
  mv -f "$tmp" "$RESULT_PATH" 2>/dev/null || cp -f "$tmp" "$RESULT_PATH" 2>/dev/null || true
}
''';

const String _macOsApplyScript = '''
#!/bin/sh
# legado-cross 桌面更新替换助手（macOS）
# 参数：\$1 AppPid  \$2 StagingDir  \$3 TargetApp  \$4 BackupDir
#       \$5 Executable  \$6 ResultPath  \$7 AppName（暂存目录中的 .app 名）
# 流程：等待当前进程退出（上限 60s，每 0.25s 轮询）→ codesign 校验新 .app
#   → 备份旧 .app 到 BackupDir/previous → 用新 .app 替换 TargetApp
#   → 失败回滚 → 移除 quarantine → open 启动新版本 → 写 ResultPath。
# 若系统没有 codesign：跳过签名校验，向 stderr 输出一行 warn 后继续后续步骤。
set -u

APP_PID="\${1:-}"
STAGING_DIR="\${2:-}"
TARGET_PATH="\${3:-}"
BACKUP_DIR="\${4:-}"
EXECUTABLE="\${5:-}"
RESULT_PATH="\${6:-}"
APP_NAME="\${7:-}"
[ -n "\$APP_NAME" ] || APP_NAME=\$(basename "\$TARGET_PATH")
$_posixScriptHelpers
BACKED_UP=0

rollback() {
  if [ "\$BACKED_UP" = "1" ]; then
    rm -rf "\$TARGET_PATH" 2>/dev/null
    if [ -d "\$BACKUP_DIR/previous" ]; then
      mkdir -p "\$(dirname "\$TARGET_PATH")" 2>/dev/null
      mv "\$BACKUP_DIR/previous" "\$TARGET_PATH" 2>/dev/null || cp -R "\$BACKUP_DIR/previous" "\$TARGET_PATH" 2>/dev/null || true
    fi
  else
    rm -rf "\$TARGET_PATH" 2>/dev/null
  fi
}

if ! wait_for_exit; then
  write_result "failed" "等待应用退出超时，未替换任何文件"
  exit 1
fi

SOURCE_APP="\$STAGING_DIR/\$APP_NAME"
if [ ! -d "\$SOURCE_APP" ]; then
  write_result "failed" "更新暂存目录中缺少应用包"
  exit 1
fi

if command -v codesign >/dev/null 2>&1; then
  if ! codesign --verify --deep --strict "\$SOURCE_APP" >/dev/null 2>&1; then
    write_result "failed" "新版本应用签名校验失败"
    exit 1
  fi
else
  echo "warn: 未找到 codesign，跳过新版本签名校验" >&2
fi

if [ -e "\$TARGET_PATH" ]; then
  mkdir -p "\$BACKUP_DIR" 2>/dev/null || { write_result "failed" "无法创建备份目录"; exit 1; }
  rm -rf "\$BACKUP_DIR/previous" 2>/dev/null
  if ! mv "\$TARGET_PATH" "\$BACKUP_DIR/previous"; then
    write_result "failed" "无法备份现有应用"
    exit 1
  fi
  BACKED_UP=1
fi

mkdir -p "\$(dirname "\$TARGET_PATH")" 2>/dev/null
if ! mv "\$SOURCE_APP" "\$TARGET_PATH"; then
  rollback
  write_result "failed" "无法替换应用"
  exit 1
fi

if [ ! -f "\$EXECUTABLE" ]; then
  rollback
  write_result "failed" "新版本应用不完整"
  exit 1
fi

xattr -dr com.apple.quarantine "\$TARGET_PATH" >/dev/null 2>&1 || true

if ! open "\$TARGET_PATH" >/dev/null 2>&1; then
  rollback
  write_result "failed" "无法启动新版本应用"
  exit 1
fi

write_result "success" ""
exit 0
''';

// ---------------------------------------------------------------------------
// Linux /bin/sh 替换脚本
// ---------------------------------------------------------------------------

const String _linuxApplyScript = '''
#!/bin/sh
# legado-cross 桌面更新替换助手（Linux）
# 参数：\$1 AppPid  \$2 StagingDir  \$3 InstallDir  \$4 BackupDir
#       \$5 Executable  \$6 ResultPath
# 流程：等待当前进程退出（上限 60s，每 0.25s 轮询）→ 备份安装目录旧内容到
#   BackupDir/previous → 复制 StagingDir 覆盖 InstallDir → 失败回滚
#   → nohup 启动新可执行文件 → 写 ResultPath。
set -u

APP_PID="\${1:-}"
STAGING_DIR="\${2:-}"
TARGET_PATH="\${3:-}"
BACKUP_DIR="\${4:-}"
EXECUTABLE="\${5:-}"
RESULT_PATH="\${6:-}"
$_posixScriptHelpers
HAD_INSTALL=0
BACKED_UP=0

rollback() {
  if [ "\$BACKED_UP" = "1" ]; then
    rm -rf "\$TARGET_PATH" 2>/dev/null
    mkdir -p "\$TARGET_PATH" 2>/dev/null
    cp -R "\$BACKUP_DIR/previous/." "\$TARGET_PATH/" 2>/dev/null || true
  elif [ "\$HAD_INSTALL" = "0" ]; then
    rm -rf "\$TARGET_PATH" 2>/dev/null
  fi
}

if ! wait_for_exit; then
  write_result "failed" "等待应用退出超时，未替换任何文件"
  exit 1
fi

if [ ! -d "\$STAGING_DIR" ]; then
  write_result "failed" "更新暂存目录不存在"
  exit 1
fi

if [ -d "\$TARGET_PATH" ]; then
  HAD_INSTALL=1
  rm -rf "\$BACKUP_DIR/previous" 2>/dev/null
  mkdir -p "\$BACKUP_DIR/previous" 2>/dev/null || { write_result "failed" "无法创建备份目录"; exit 1; }
  if ! cp -R "\$TARGET_PATH/." "\$BACKUP_DIR/previous/"; then
    write_result "failed" "无法备份现有安装目录"
    exit 1
  fi
  BACKED_UP=1
fi

if ! mkdir -p "\$TARGET_PATH" 2>/dev/null; then
  rollback
  write_result "failed" "无法写入安装目录"
  exit 1
fi
if ! cp -R "\$STAGING_DIR/." "\$TARGET_PATH/"; then
  rollback
  write_result "failed" "无法写入安装目录"
  exit 1
fi

if [ ! -f "\$EXECUTABLE" ]; then
  rollback
  write_result "failed" "新版本缺少可执行文件"
  exit 1
fi
chmod +x "\$EXECUTABLE" 2>/dev/null || true

nohup "\$EXECUTABLE" >/dev/null 2>&1 &
write_result "success" ""
exit 0
''';
