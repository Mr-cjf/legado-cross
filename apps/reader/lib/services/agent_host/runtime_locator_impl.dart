import 'dart:io';

import 'agent_host_errors.dart';
import 'agent_runtime.dart';

/// runtime 定位默认实现。
///
/// 顺序：① 环境变量 `LEGADO_DSH_PATH`（已设置但无效抛
/// `runtimeEnvironmentPathInvalid` 且不回退）→ ② 已校验下载 runtime（仅当
/// manifest 平台/架构与当前一致）→ ③ 开发期 PATH 中的 `dsh` → ④ null。
///
/// [platform]、[arch]、[environment]、[resolvedPathDsh] 仅用于测试注入；
/// 缺省取当前进程信息（平台映射为 `win`/`linux`/`macos`，架构映射为
/// `x64`/`arm64`）。
final class DefaultAgentRuntimeLocator implements AgentRuntimeLocator {
  DefaultAgentRuntimeLocator({
    required this._manifest,
    required this._installer,
    String? platform,
    String? arch,
    Map<String, String>? environment,
    this._resolvedPathDsh,
  })  : platform = platform ?? _defaultPlatform(),
        arch = arch ?? _defaultArch(),
        _environment = environment ?? Platform.environment;

  /// 指定 runtime 可执行文件的环境变量名。
  static const String environmentPathKey = 'LEGADO_DSH_PATH';

  final AgentRuntimeManifest _manifest;
  final AgentRuntimeInstaller _installer;
  final String platform;
  final String arch;
  final Map<String, String> _environment;
  final String? _resolvedPathDsh;

  @override
  Future<ResolvedRuntime?> locate() async {
    final environmentPath = _environment[environmentPathKey];
    if (environmentPath != null && environmentPath.trim().isNotEmpty) {
      final type = await FileSystemEntity.type(environmentPath);
      if (type != FileSystemEntityType.file) {
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeEnvironmentPathInvalid,
          '$environmentPathKey does not point to an existing file: '
          '$environmentPath',
        );
      }
      return ResolvedRuntime(
        source: AgentRuntimeSource.env,
        platform: platform,
        arch: arch,
        executablePath: environmentPath,
        version: 'unknown',
        distributionVersion: null,
        verification: AgentRuntimeVerification.unverified,
      );
    }

    if (_manifest.platform == platform && _manifest.arch == arch) {
      final installed = await _installer.findInstalled(_manifest);
      if (installed != null) return installed;
    }

    final pathExecutable =
        _resolvedPathDsh ?? _findOnPath(_lookupEnvironment('PATH'));
    if (pathExecutable != null &&
        await FileSystemEntity.type(pathExecutable) ==
            FileSystemEntityType.file) {
      return ResolvedRuntime(
        source: AgentRuntimeSource.pathDev,
        platform: platform,
        arch: arch,
        executablePath: pathExecutable,
        version: 'unknown',
        distributionVersion: null,
        verification: AgentRuntimeVerification.unverified,
      );
    }
    return null;
  }

  String _lookupEnvironment(String key) {
    final direct = _environment[key];
    if (direct != null) return direct;
    final upper = key.toUpperCase();
    for (final entry in _environment.entries) {
      if (entry.key.toUpperCase() == upper) return entry.value;
    }
    return '';
  }

  String? _findOnPath(String pathVariable) {
    if (pathVariable.trim().isEmpty) return null;
    final windows = platform == 'win';
    final separator = windows ? ';' : ':';
    final candidates = windows
        ? const <String>['dsh.exe', 'dsh.cmd', 'dsh.bat']
        : const <String>['dsh'];
    for (final rawDirectory in pathVariable.split(separator)) {
      var directory = rawDirectory.trim();
      if (directory.length >= 2 &&
          directory.startsWith('"') &&
          directory.endsWith('"')) {
        directory = directory.substring(1, directory.length - 1).trim();
      }
      if (directory.isEmpty) continue;
      // 跳过相对/驱动器相对等非绝对 PATH 项，避免随当前工作目录劫持。
      if (!File(directory).isAbsolute && !_driveRootedPattern.hasMatch(directory)) {
        continue;
      }
      for (final candidate in candidates) {
        final fullPath = directory.endsWith('/') || directory.endsWith('\\')
            ? '$directory$candidate'
            : '$directory${Platform.pathSeparator}$candidate';
        if (File(fullPath).existsSync()) return fullPath;
      }
    }
    return null;
  }
}

final RegExp _driveRootedPattern = RegExp(r'^([A-Za-z]:)?[\\/]');

String _defaultPlatform() {
  if (Platform.isWindows) return 'win';
  if (Platform.isLinux) return 'linux';
  if (Platform.isMacOS) return 'macos';
  return Platform.operatingSystem;
}

String _defaultArch() {
  final version = Platform.version.toLowerCase();
  if (version.contains('arm64') || version.contains('aarch64')) {
    return 'arm64';
  }
  return 'x64';
}
