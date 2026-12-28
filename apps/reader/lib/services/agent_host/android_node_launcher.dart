import 'dart:io';

import 'package:flutter/services.dart';

import 'agent_host_errors.dart';
import 'agent_host_layout.dart';
import 'agent_model_config.dart';
import 'agent_process_launcher.dart';
import 'android_node_compat.dart';
import 'android_sdk_profile.dart';
import 'android_web_profile.dart';

/// 准备 Android 自有 Node 兼容模块，返回可直接用于 `node --require` 的绝对
/// `.cjs` 路径；默认接入 [prepareAndroidNodeCompat]。
typedef AndroidNodeCompatPreparer =
    Future<String> Function(AgentHostLayout layout);

/// 安卓内嵌 dsh 宿主启动器：用随 APK 安装的 Node 运行时
/// （`nativeLibraryDir/liblegado_node.so`）直接执行已校验的 DSH JS 入口。
///
/// 安全约束：
/// - 不经过 shell（`spawnViaShell` 恒为 `false`）；
/// - 入口必须是 [AgentHostLayout.runtimesDirectory] 下的普通 `.js`/`.mjs`/
///   `.cjs` 文件，拒绝路径穿越、目录外路径与符号链接；
/// - 只接受 `--version` 或 `SdkAgentHost` 实际调用
///   `['--profile', 'sdk', '--patch', <绝对 yml 路径>]`；Android 上转换为官方
///   `--profile sdk-minimal`，先加载本类生成的 Android 兼容 patch，再加载
///   MCP patch；
/// - 另接受 `DshWebHost` 的固定 Web 序列 `['--profile', 'web', '--patch',
///   <绝对 yml 路径>, '--port', '0', '--no-open']`（可选插入固定
///   `['--host', '127.0.0.1']`，位置固定在 `--patch` 之后、`--port` 之前）；
///   Web 保持官方 `--profile web`（不替换成 `sdk-minimal`），先加载本类生成的
///   Android Web 兼容 patch，再加载 MCP patch；端口只允许 `0`、监听地址只允许
///   `127.0.0.1`，其他任意 argv 一律拒绝；
/// - 子进程环境只由本类构造：固定 `DSH_HOME`/`HOME`/`TMPDIR`/`PATH`/
///   `LD_LIBRARY_PATH`、`NO_PROXY`（回环直连）与禁遥测开关，仅从输入环境转发 `DEEPSEEK_API_KEY`、
///   `DEEPSEEK_BASE_URL`、`HTTP_PROXY`、`HTTPS_PROXY`；`NODE_OPTIONS`、
///   `LD_PRELOAD` 等污染变量与无关凭证不会传入子进程；
/// - 异常消息为中文，不包含路径、环境变量值或凭据。
final class AndroidNodeLauncher implements AgentProcessLauncher {
  AndroidNodeLauncher({
    required this.layout,
    Future<String?> Function()? nodePath,
    AndroidNodeCompatPreparer? prepareAndroidNodeCompat,
    AgentProcessLauncher? delegate,
  }) : _nodePath = nodePath ?? _defaultNodePath,
       _prepareAndroidNodeCompat =
           prepareAndroidNodeCompat ?? _defaultAndroidNodeCompat,
       _delegate = delegate ?? IoAgentProcessLauncher();

  static Future<String> _defaultAndroidNodeCompat(AgentHostLayout layout) =>
      prepareAndroidNodeCompat(layout);

  /// 平台侧提供随 APK 安装的 Node 运行时路径（`nativeLibraryDir/liblegado_node.so`）。
  static const MethodChannel _channel = MethodChannel('legado/embedded_node');

  static const String _nodeFileName = 'liblegado_node.so';

  static const String _apiKeyKey = 'DEEPSEEK_API_KEY';
  static const String _baseUrlKey = 'DEEPSEEK_BASE_URL';
  static const String _httpProxyKey = 'HTTP_PROXY';
  static const String _httpsProxyKey = 'HTTPS_PROXY';

  /// 从调用方环境转发给真实 SDK 的键（其余一律丢弃）。
  static const List<String> _forwardedEnvKeys = <String>[
    _apiKeyKey,
    _baseUrlKey,
    _httpProxyKey,
    _httpsProxyKey,
  ];

  /// 本机回环地址固定直连：避免本机 MCP 请求与本地模型 stub 被代理转发，
  /// 也避免受宿主 `NO_PROXY` 污染。Node 的 `NO_PROXY` 语法中 IPv6 使用
  /// 方括号形式（undici 会去掉方括号后与 URL 主机名匹配）。
  static const String _noProxy = '127.0.0.1,localhost,[::1]';

  static final RegExp _controlCharPattern = RegExp(r'[\x00-\x1F\x7F]');

  /// 与 `MobileBridgeClient` 一致的凭据类环境键命名模式。
  static final RegExp _credentialLikeKeyPattern = RegExp(
    r'(?:^|_)(?:API_?KEY|KEY|TOKEN|SECRET|SECRETS|PASSWORD|CREDENTIAL|CREDENTIALS)$',
  );

  /// `AgentHostEnvironmentKeys.authoritativeKeys` + 默认凭据键（大写）。
  static final Set<String> _knownEnvKeys = <String>{
    ...AgentHostEnvironmentKeys.authoritativeKeys.map(
      (key) => key.toUpperCase(),
    ),
    AgentModelConfig.defaultCredentialRef,
  };

  static const String _msgNodeMissing = '未找到安卓内嵌 Node 运行时，请重新安装应用后重试';
  static const String _msgNodeUnavailable = '安卓内嵌 Node 运行时不可用，请重新安装应用后重试';
  static const String _msgEntryInvalid = '内嵌 Agent 运行时入口无效，请重新安装运行时后重试';
  static const String _msgEnvInvalid = '模型连接配置格式无效，无法启动安卓内嵌运行时，请检查后重试';
  static const String _msgCustomCredential =
      '当前使用的是自定义凭据变量，安卓内嵌运行时不支持安全传递，请在模型设置中改用标准 DEEPSEEK_API_KEY 凭据';
  static const String _msgPrepareDirectory = '无法准备安卓内嵌运行时数据目录，请检查存储空间后重试';
  static const String _msgLaunchFailed = '启动安卓内嵌运行时失败，请重新安装应用后重试';
  static const String _msgArgumentsInvalid = '安卓内嵌运行时启动参数无效';
  static const String _msgCompatUnavailable =
      '安卓内嵌 Node 兼容模块不可用，请重新安装应用后重试';

  /// `DshWebHost.ephemeralPort`：由内核分配空闲端口。
  static const String _webEphemeralPort = '0';

  final AgentHostLayout layout;
  final Future<String?> Function() _nodePath;
  final AndroidNodeCompatPreparer _prepareAndroidNodeCompat;
  final AgentProcessLauncher _delegate;

  static Future<String?> _defaultNodePath() =>
      _channel.invokeMethod<String>('nodePath');

  /// 解析并校验随 APK 安装的 Node 运行时路径；不可用时抛
  /// [AgentHostException]（`runtimeUnavailable`），消息不包含路径。
  Future<String> resolveNodePath() async {
    final String? raw;
    try {
      raw = await _nodePath();
    } catch (_) {
      throw AgentHostException(
        AgentHostErrorCode.runtimeUnavailable,
        _msgNodeMissing,
      );
    }
    if (raw == null || raw.trim().isEmpty) {
      throw AgentHostException(
        AgentHostErrorCode.runtimeUnavailable,
        _msgNodeMissing,
      );
    }
    if (_containsControlChars(raw)) {
      throw _nodeUnavailable();
    }
    final normalized = raw.replaceAll('\\', '/');
    if (_normalizePath(raw) == null) {
      throw _nodeUnavailable();
    }
    final slash = normalized.lastIndexOf('/');
    final baseName = slash < 0 ? normalized : normalized.substring(slash + 1);
    if (baseName != _nodeFileName) {
      throw _nodeUnavailable();
    }
    if (FileSystemEntity.typeSync(raw, followLinks: false) !=
        FileSystemEntityType.file) {
      throw _nodeUnavailable();
    }
    return raw;
  }

  @override
  Future<AgentHostProcess> launch({
    required String executablePath,
    required List<String> arguments,
    String? workingDirectory,
    Map<String, String>? environment,
    bool spawnViaShell = false,
  }) async {
    _validateEntryPath(executablePath);
    final invocation = _resolveInvocation(arguments);
    final nodePath = await resolveNodePath();
    final childEnvironment = _buildEnvironment(environment, nodePath);
    await _ensureIsolatedDirectories();
    final List<String> nodeArguments;
    if (invocation.isVersionOnly) {
      // dsh 的 --version 在 profile 启动前由 commander 处理并退出，不需要兼容模块。
      nodeArguments = <String>[executablePath, '--version'];
    } else if (invocation.isWeb) {
      final compatModulePath = await _resolveCompatModulePath();
      final compatPatchPath = await _writeWebCompatPatch();
      nodeArguments = <String>[
        '--expose-internals',
        '--require',
        compatModulePath,
        executablePath,
        '--profile',
        androidWebProfile,
        '--patch',
        compatPatchPath,
        '--patch',
        invocation.mcpPatchPath!,
        if (invocation.loopbackHost) ...<String>[
          '--host',
          androidWebLoopbackHost,
        ],
        '--port',
        _webEphemeralPort,
        '--no-open',
      ];
    } else {
      final compatModulePath = await _resolveCompatModulePath();
      final compatPatchPath = await _writeCompatPatch();
      // Node 选项必须位于 JS 入口之前才会生效；脚本及其参数随后。
      nodeArguments = <String>[
        '--expose-internals',
        '--require',
        compatModulePath,
        executablePath,
        '--profile',
        androidSdkProfile,
        '--patch',
        compatPatchPath,
        '--patch',
        invocation.mcpPatchPath!,
      ];
    }
    try {
      return await _delegate.launch(
        executablePath: nodePath,
        arguments: nodeArguments,
        workingDirectory: workingDirectory,
        environment: childEnvironment,
        spawnViaShell: false,
      );
    } on AgentHostException {
      rethrow;
    } catch (_) {
      // 不把底层异常文本（可能含路径/凭据）带进对外消息。
      throw AgentHostException(
        AgentHostErrorCode.runtimeUnavailable,
        _msgLaunchFailed,
      );
    }
  }

  _AndroidDshInvocation _resolveInvocation(List<String> arguments) {
    if (arguments.length == 1 && arguments[0] == '--version') {
      return const _AndroidDshInvocation(null);
    }
    if (arguments.length == 4 &&
        arguments[0] == '--profile' &&
        arguments[1] == 'sdk' &&
        arguments[2] == '--patch') {
      return _AndroidDshInvocation(_validatePatchPath(arguments[3]));
    }
    final web = _resolveWebInvocation(arguments);
    if (web != null) return web;
    throw _argumentsInvalid();
  }

  /// 解析 `DshWebHost` 的固定 Web 参数序列：
  /// `--profile web --patch <绝对 yml> [--host 127.0.0.1] --port 0 --no-open`。
  ///
  /// 只接受这一个序列（`--host` 可选且只能取固定回环地址）；任意其他选项、
  /// 非 `0` 端口、非回环地址一律返回 null（由调用方抛「启动参数无效」）。
  _AndroidDshInvocation? _resolveWebInvocation(List<String> arguments) {
    if (arguments.length < 7) return null;
    if (arguments[0] != '--profile' || arguments[1] != androidWebProfile) {
      return null;
    }
    if (arguments[2] != '--patch') return null;
    var index = 3;
    final String mcpPatchPath;
    try {
      mcpPatchPath = _validatePatchPath(arguments[index]);
    } on AgentHostException {
      return null;
    }
    index++;
    var loopbackHost = false;
    if (index + 1 < arguments.length &&
        arguments[index] == '--host' &&
        arguments[index + 1] == androidWebLoopbackHost) {
      loopbackHost = true;
      index += 2;
    }
    if (index + 3 != arguments.length) return null;
    if (arguments[index] != '--port') return null;
    if (arguments[index + 1] != _webEphemeralPort) return null;
    if (arguments[index + 2] != '--no-open') return null;
    return _AndroidDshInvocation(
      mcpPatchPath,
      profile: _AndroidDshProfile.web,
      loopbackHost: loopbackHost,
    );
  }

  /// 校验 patch 参数：非空、无控制字符、绝对路径、`.yml`/`.yaml` 扩展名。
  String _validatePatchPath(String rawPatch) {
    if (rawPatch.isEmpty || _containsControlChars(rawPatch)) {
      throw _argumentsInvalid();
    }
    final normalized = _normalizePath(rawPatch);
    if (normalized == null) throw _argumentsInvalid();
    final lower = normalized.toLowerCase();
    if (!(lower.endsWith('.yml') || lower.endsWith('.yaml'))) {
      throw _argumentsInvalid();
    }
    return normalized;
  }

  Future<String> _resolveCompatModulePath() async {
    final String raw;
    try {
      raw = await _prepareAndroidNodeCompat(layout);
    } catch (_) {
      throw _compatUnavailable();
    }
    if (raw.isEmpty || _containsControlChars(raw)) {
      throw _compatUnavailable();
    }
    final normalized = _normalizePath(raw);
    if (normalized == null || !normalized.toLowerCase().endsWith('.cjs')) {
      throw _compatUnavailable();
    }
    if (FileSystemEntity.typeSync(raw, followLinks: false) !=
        FileSystemEntityType.file) {
      throw _compatUnavailable();
    }
    return normalized;
  }

  Future<String> _writeCompatPatch() async {
    return _writePatchFile(
      () => writeAndroidSdkCompatPatch(
        patchesDirectory: layout.patchesDirectory,
      ),
    );
  }

  Future<String> _writeWebCompatPatch() async {
    return _writePatchFile(
      () => writeAndroidWebCompatPatch(
        patchesDirectory: layout.patchesDirectory,
      ),
    );
  }

  Future<String> _writePatchFile(Future<File> Function() writer) async {
    try {
      final file = await writer();
      final normalized = _normalizePath(file.path);
      if (normalized == null) {
        throw AgentHostException(
          AgentHostErrorCode.runtimeEnvironmentPathInvalid,
          _msgPrepareDirectory,
        );
      }
      return normalized;
    } on AgentHostException {
      rethrow;
    } catch (_) {
      throw AgentHostException(
        AgentHostErrorCode.runtimeEnvironmentPathInvalid,
        _msgPrepareDirectory,
      );
    }
  }

  String get _homeDirectory => _joinLayout('home');

  String get _tmpDirectory => _joinLayout('tmp');

  String _joinLayout(String relative) {
    var base = layout.rootDirectory.replaceAll('\\', '/');
    while (base.length > 1 && base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    if (base.isEmpty) return relative;
    if (base == '/') return '/$relative';
    return '$base/$relative';
  }

  /// 构造完整子进程环境（不继承父进程环境）。
  Map<String, String> _buildEnvironment(
    Map<String, String>? environment,
    String nodePath,
  ) {
    final source = environment ?? const <String, String>{};
    final selected = <String, String>{};
    for (final key in _forwardedEnvKeys) {
      final value = source[key];
      if (value == null || value.isEmpty) continue;
      if (_containsControlChars(value)) {
        throw AgentHostException(
          AgentHostErrorCode.invalidConfig,
          _msgEnvInvalid,
        );
      }
      selected[key] = value;
    }
    // 没有标准凭据却出现自定义凭据类变量：安全拒绝，不静默丢弃也不转发。
    if (!selected.containsKey(_apiKeyKey)) {
      for (final key in source.keys) {
        final upper = key.toUpperCase();
        if (_knownEnvKeys.contains(upper)) continue;
        if (_credentialLikeKeyPattern.hasMatch(upper)) {
          throw AgentHostException(
            AgentHostErrorCode.credentialsInvalid,
            _msgCustomCredential,
          );
        }
      }
    }
    return <String, String>{
      AgentHostEnvironmentKeys.dshHome: layout.dshHomeDirectory,
      AgentHostEnvironmentKeys.telemetryMode:
          AgentHostEnvironmentKeys.telemetryDisabled,
      AgentHostEnvironmentKeys.telemetryDisabledEnv: '1',
      'HOME': _homeDirectory,
      'TMPDIR': _tmpDirectory,
      'PATH': '/system/bin',
      'LD_LIBRARY_PATH': _nativeLibraryDir(nodePath),
      'NO_PROXY': _noProxy,
      ...selected,
    };
  }

  Future<void> _ensureIsolatedDirectories() async {
    try {
      await Directory(layout.dshHomeDirectory).create(recursive: true);
      await Directory(_homeDirectory).create(recursive: true);
      await Directory(_tmpDirectory).create(recursive: true);
    } catch (_) {
      throw AgentHostException(
        AgentHostErrorCode.runtimeEnvironmentPathInvalid,
        _msgPrepareDirectory,
      );
    }
  }

  static String _nativeLibraryDir(String nodePath) {
    final normalized = nodePath.replaceAll('\\', '/');
    final slash = normalized.lastIndexOf('/');
    if (slash < 0) return normalized;
    if (slash == 0) return '/';
    return normalized.substring(0, slash);
  }

  void _validateEntryPath(String path) {
    if (path.isEmpty || _containsControlChars(path)) {
      throw _entryInvalid();
    }
    final normalized = _normalizePath(path);
    if (normalized == null) throw _entryInvalid();
    final lower = normalized.toLowerCase();
    if (!(lower.endsWith('.js') ||
        lower.endsWith('.mjs') ||
        lower.endsWith('.cjs'))) {
      throw _entryInvalid();
    }
    final normalizedRoot = _normalizePath(layout.runtimesDirectory);
    if (normalizedRoot == null) throw _entryInvalid();
    if (!_isWithin(normalized, normalizedRoot)) throw _entryInvalid();
    if (FileSystemEntity.typeSync(path, followLinks: false) !=
        FileSystemEntityType.file) {
      throw _entryInvalid();
    }
    // 解析符号链接后仍须位于 runtimesDirectory 内，防止中间目录链接跳到根外。
    try {
      final canonicalRoot = _normalizePath(
        Directory(layout.runtimesDirectory).resolveSymbolicLinksSync(),
      );
      final canonicalFile = _normalizePath(
        File(path).resolveSymbolicLinksSync(),
      );
      if (canonicalRoot == null ||
          canonicalFile == null ||
          !_isWithin(canonicalFile, canonicalRoot)) {
        throw _entryInvalid();
      }
    } catch (_) {
      throw _entryInvalid();
    }
  }

  /// 统一为正斜杠并折叠 `.`/`..`；非绝对路径或越出根返回 null。
  static String? _normalizePath(String raw) {
    if (raw.isEmpty || _containsControlChars(raw)) return null;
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

  static bool _isWithin(String candidate, String root) {
    final c = _comparisonKey(candidate);
    final r = _comparisonKey(root);
    if (c == r) return false;
    final prefix = r.endsWith('/') ? r : '$r/';
    return c.startsWith(prefix);
  }

  static String _comparisonKey(String normalized) =>
      Platform.isWindows ? normalized.toLowerCase() : normalized;

  static bool _containsControlChars(String value) =>
      _controlCharPattern.hasMatch(value);

  static AgentHostException _nodeUnavailable() => AgentHostException(
    AgentHostErrorCode.runtimeUnavailable,
    _msgNodeUnavailable,
  );

  static AgentHostException _entryInvalid() =>
      AgentHostException(AgentHostErrorCode.invalidConfig, _msgEntryInvalid);

  static AgentHostException _argumentsInvalid() => AgentHostException(
    AgentHostErrorCode.invalidConfig,
    _msgArgumentsInvalid,
  );

  static AgentHostException _compatUnavailable() => AgentHostException(
    AgentHostErrorCode.runtimeUnavailable,
    _msgCompatUnavailable,
  );
}

final class _AndroidDshInvocation {
  const _AndroidDshInvocation(
    this.mcpPatchPath, {
    this.profile = _AndroidDshProfile.sdkMinimal,
    this.loopbackHost = false,
  });

  final String? mcpPatchPath;
  final _AndroidDshProfile profile;

  /// 是否携带固定的 `--host 127.0.0.1`（仅 Web 序列可能出现）。
  final bool loopbackHost;

  bool get isVersionOnly => mcpPatchPath == null;

  bool get isWeb => !isVersionOnly && profile == _AndroidDshProfile.web;
}

enum _AndroidDshProfile {
  /// `--profile sdk` 在 Android 上转换为官方 `sdk-minimal`。
  sdkMinimal,

  /// Web 宿主保持官方 `web` profile，不替换成 `sdk-minimal`。
  web,
}
