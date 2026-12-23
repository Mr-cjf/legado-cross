import 'dart:convert';

import 'agent_host_errors.dart';
import 'agent_runtime.dart';

final RegExp _credentialRefPattern = RegExp(r'^[A-Z][A-Z0-9_]{0,63}$');
final RegExp _windowsAbsolutePathPattern = RegExp(r'^[A-Za-z]:[\\/]');
final RegExp _loopbackIPv4Pattern = RegExp(r'^127(?:\.\d{1,3}){3}$');
final RegExp _controlCharPattern = RegExp(r'[\x00-\x1F\x7F]');

AgentHostException _invalidConfig(String message) =>
    AgentHostException(AgentHostErrorCode.invalidConfig, message);

final class AgentModelConfig {
  const AgentModelConfig({
    this.provider = defaultProvider,
    this.model = defaultModel,
    this.baseURL,
    this.proxyURL,
    this.credentialRef = defaultCredentialRef,
    this.reasoningEffort,
    this.maxTokens,
  });

  final String provider;

  final String model;

  final String? baseURL;

  final String? proxyURL;

  final String credentialRef;

  final String? reasoningEffort;

  final int? maxTokens;

  static const String defaultProvider = 'deepseek-official';

  static const String defaultModel = 'deepseek-v4-flash';

  static const String defaultCredentialRef = 'DEEPSEEK_API_KEY';

  /// maxTokens 上界：JSON/JavaScript 正安全整数上限（2^53 - 1）。
  static const int maxTokensLimit = 9007199254740991;

  static const List<String> supportedReasoningEfforts = <String>[
    'off',
    'low',
    'high',
    'max',
  ];

  /// 校验配置；任何非法值抛 [AgentHostException]（`invalidConfig`）。
  void validate() {
    if (provider.trim().isEmpty) {
      throw _invalidConfig('provider must not be empty');
    }
    if (model.trim().isEmpty) {
      throw _invalidConfig('model must not be empty');
    }
    if (!_credentialRefPattern.hasMatch(credentialRef)) {
      throw _invalidConfig(r'credentialRef must match ^[A-Z][A-Z0-9_]{0,63}$');
    }
    final resolvedBaseURL = baseURL;
    if (resolvedBaseURL != null) {
      _validateBaseURL(resolvedBaseURL);
    }
    final resolvedProxyURL = proxyURL;
    if (resolvedProxyURL != null) {
      _validateProxyURL(resolvedProxyURL);
    }
    final resolvedReasoningEffort = reasoningEffort;
    if (resolvedReasoningEffort != null &&
        !supportedReasoningEfforts.contains(resolvedReasoningEffort)) {
      throw _invalidConfig(
        'reasoningEffort must be one of ${supportedReasoningEfforts.join(', ')}',
      );
    }
    final resolvedMaxTokens = maxTokens;
    if (resolvedMaxTokens != null &&
        (resolvedMaxTokens <= 0 || resolvedMaxTokens > maxTokensLimit)) {
      throw _invalidConfig(
        'maxTokens must be a positive safe integer between 1 and $maxTokensLimit',
      );
    }
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'provider': provider,
    'model': model,
    if (baseURL != null) 'baseURL': baseURL,
    if (proxyURL != null) 'proxyURL': proxyURL,
    'credentialRef': credentialRef,
    if (reasoningEffort != null) 'reasoningEffort': reasoningEffort,
    if (maxTokens != null) 'maxTokens': maxTokens,
  };

  /// 缺省字段取默认值；类型错误或校验失败抛 [AgentHostException]
  /// （`invalidConfig`）。
  factory AgentModelConfig.fromJson(Map<String, Object?> json) {
    final config = AgentModelConfig(
      provider: _stringOrDefault(json, 'provider', defaultProvider),
      model: _stringOrDefault(json, 'model', defaultModel),
      baseURL: _optionalString(json, 'baseURL'),
      proxyURL: _optionalString(json, 'proxyURL'),
      credentialRef: _stringOrDefault(
        json,
        'credentialRef',
        defaultCredentialRef,
      ),
      reasoningEffort: _optionalString(json, 'reasoningEffort'),
      maxTokens: _optionalInt(json, 'maxTokens'),
    );
    config.validate();
    return config;
  }

  AgentModelConfig copyWith({
    String? provider,
    String? model,
    String? baseURL,
    String? proxyURL,
    String? credentialRef,
    String? reasoningEffort,
    int? maxTokens,
  }) => AgentModelConfig(
    provider: provider ?? this.provider,
    model: model ?? this.model,
    baseURL: baseURL ?? this.baseURL,
    proxyURL: proxyURL ?? this.proxyURL,
    credentialRef: credentialRef ?? this.credentialRef,
    reasoningEffort: reasoningEffort ?? this.reasoningEffort,
    maxTokens: maxTokens ?? this.maxTokens,
  );

  @override
  bool operator ==(Object other) =>
      other is AgentModelConfig &&
      other.provider == provider &&
      other.model == model &&
      other.baseURL == baseURL &&
      other.proxyURL == proxyURL &&
      other.credentialRef == credentialRef &&
      other.reasoningEffort == reasoningEffort &&
      other.maxTokens == maxTokens;

  @override
  int get hashCode => Object.hash(
    provider,
    model,
    baseURL,
    proxyURL,
    credentialRef,
    reasoningEffort,
    maxTokens,
  );
}

String _stringOrDefault(
  Map<String, Object?> json,
  String key,
  String fallback,
) {
  final value = json[key];
  if (value == null) return fallback;
  if (value is! String) throw _invalidConfig('$key must be a string');
  return value;
}

String? _optionalString(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value == null) return null;
  if (value is! String) throw _invalidConfig('$key must be a string');
  return value;
}

int? _optionalInt(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value == null) return null;
  if (value is! int) throw _invalidConfig('$key must be an integer');
  return value;
}

void _validateBaseURL(String value) {
  final uri = Uri.tryParse(value);
  if (uri == null ||
      !uri.isAbsolute ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty) {
    throw _invalidConfig('baseURL must be an absolute http(s) URL');
  }
  if (uri.userInfo.isNotEmpty) {
    throw _invalidConfig('baseURL must not contain user info');
  }
  if (uri.hasQuery || uri.query.isNotEmpty) {
    throw _invalidConfig('baseURL must not contain a query');
  }
  if (uri.hasFragment || uri.fragment.isNotEmpty) {
    throw _invalidConfig('baseURL must not contain a fragment');
  }
  if (uri.path.isNotEmpty && uri.path != '/') {
    throw _invalidConfig('baseURL path must be empty or "/"');
  }
}

void _validateProxyURL(String value) {
  final uri = Uri.tryParse(value);
  if (uri == null ||
      !uri.isAbsolute ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty) {
    throw _invalidConfig('proxyURL must be an absolute http(s) URL');
  }
  if (uri.userInfo.isNotEmpty) {
    throw _invalidConfig('proxyURL must not contain user info');
  }
  if (uri.hasQuery || uri.query.isNotEmpty) {
    throw _invalidConfig('proxyURL must not contain a query');
  }
  if (uri.hasFragment || uri.fragment.isNotEmpty) {
    throw _invalidConfig('proxyURL must not contain a fragment');
  }
}

final class AgentHostConfig {
  const AgentHostConfig({required this.model});

  factory AgentHostConfig.defaults() =>
      const AgentHostConfig(model: AgentModelConfig());

  static const int schemaVersion = 1;

  static const String fileName = 'config.v1.json';

  final AgentModelConfig model;

  Map<String, Object?> toJson() => <String, Object?>{
    'schemaVersion': schemaVersion,
    'model': model.toJson(),
  };

  factory AgentHostConfig.fromJson(Map<String, Object?> json) {
    final schema = json['schemaVersion'];
    if (schema is! int || schema != schemaVersion) {
      throw _invalidConfig('unsupported config schemaVersion: $schema');
    }
    final rawModel = json['model'];
    if (rawModel is! Map) {
      throw _invalidConfig('model must be an object');
    }
    final modelMap = <String, Object?>{};
    for (final entry in rawModel.entries) {
      if (entry.key is! String) {
        throw _invalidConfig('model keys must be strings');
      }
      modelMap[entry.key as String] = entry.value;
    }
    return AgentHostConfig(model: AgentModelConfig.fromJson(modelMap));
  }

  @override
  bool operator ==(Object other) =>
      other is AgentHostConfig && other.model == model;

  @override
  int get hashCode => model.hashCode;
}

/// Agent Host 配置存储接口（由 7D 实现）。
abstract interface class AgentHostConfigStore {
  /// 文件不存在返回 [AgentHostConfig.defaults]；JSON/校验失败抛
  /// [AgentHostException]（`invalidConfig`）。
  Future<AgentHostConfig> read();

  Future<void> write(AgentHostConfig config);

  Future<void> close();
}

abstract final class AgentHostEnvironmentKeys {
  static const String dshHome = 'DSH_HOME';

  static const String telemetryMode = 'DSH_TELEMETRY_MODE';

  static const String telemetryDisabledEnv = 'DSH_TELEMETRY_DISABLED';

  static const String telemetryDisabled = 'DISABLED';

  static const String baseUrl = 'DEEPSEEK_BASE_URL';

  static const String httpsProxy = 'HTTPS_PROXY';

  static const String httpProxy = 'HTTP_PROXY';

  /// 由 App 权威控制、不得继承父进程值的环境键（启动子进程前移除）。
  static const List<String> authoritativeKeys = <String>[
    dshHome,
    telemetryMode,
    telemetryDisabledEnv,
    baseUrl,
    httpsProxy,
    httpProxy,
    'ALL_PROXY',
    'NO_PROXY',
    // Windows 环境变量大小写不敏感，常见小写写法同样过滤。
    'dsh_home',
    'dsh_telemetry_mode',
    'dsh_telemetry_disabled',
    'https_proxy',
    'http_proxy',
    'all_proxy',
    'no_proxy',
  ];
}

final class ResolvedAgentLaunchConfig {
  const ResolvedAgentLaunchConfig({
    required this.runtime,
    required this.model,
    required this.dshHome,
    required this.workingDirectory,
    required this.patchesDirectory,
    required this.mcpEndpoint,
    required this.mcpToken,
    required this.apiKey,
    required this.environment,
  });

  final ResolvedRuntime runtime;

  final AgentModelConfig model;

  final String dshHome;

  final String workingDirectory;

  final String patchesDirectory;

  final String mcpEndpoint;

  final String mcpToken;

  final String? apiKey;

  final Map<String, String> environment;

  /// 诊断字符串：绝不包含 apiKey / mcpToken / environment 值。
  @override
  String toString() {
    final runtimeLabel = '${runtime.source.name}:${runtime.version}';
    final apiKeyLabel = apiKey == null ? 'absent' : '***';
    return 'ResolvedAgentLaunchConfig(runtime: $runtimeLabel, '
        'dshHome: $dshHome, '
        'model: ${model.provider}/${model.model}, '
        'mcpToken: ***, apiKey: $apiKeyLabel, '
        'environment keys: [${environment.keys.join(', ')}])';
  }

  @override
  bool operator ==(Object other) =>
      other is ResolvedAgentLaunchConfig &&
      other.runtime == runtime &&
      other.model == model &&
      other.dshHome == dshHome &&
      other.workingDirectory == workingDirectory &&
      other.patchesDirectory == patchesDirectory &&
      other.mcpEndpoint == mcpEndpoint &&
      other.mcpToken == mcpToken &&
      other.apiKey == apiKey &&
      _environmentEquals(other.environment, environment);

  @override
  int get hashCode => Object.hash(
    runtime,
    model,
    dshHome,
    workingDirectory,
    patchesDirectory,
    mcpEndpoint,
    mcpToken,
    apiKey,
    Object.hashAllUnordered(
      environment.entries.map((entry) => Object.hash(entry.key, entry.value)),
    ),
  );
}

bool _environmentEquals(Map<String, String> a, Map<String, String> b) {
  if (a.length != b.length) return false;
  for (final entry in a.entries) {
    if (b[entry.key] != entry.value) return false;
  }
  return true;
}

bool _containsControlChars(String value) => _controlCharPattern.hasMatch(value);

bool _isAbsolutePath(String path) {
  if (path.isEmpty) return false;
  if (path.startsWith('/')) return true;
  if (path.startsWith(r'\\')) return true;
  return _windowsAbsolutePathPattern.hasMatch(path);
}

bool _isLoopbackHttpUrl(String value) {
  final uri = Uri.tryParse(value);
  if (uri == null) return false;
  if (uri.scheme != 'http' && uri.scheme != 'https') return false;
  final host = uri.host.toLowerCase();
  return host == 'localhost' ||
      host == '::1' ||
      _loopbackIPv4Pattern.hasMatch(host);
}

/// 组装已解析的启动配置；非法输入抛 [AgentHostException]。
///
/// - `model.validate()` 失败 → `invalidConfig`；
/// - apiKey / mcpToken / mcpEndpoint / 三路径非法 → `invalidArgument`；
/// - apiKey 为 null 或 trim 为空视为 absent。
ResolvedAgentLaunchConfig buildResolvedAgentLaunchConfig({
  required ResolvedRuntime runtime,
  required AgentModelConfig model,
  required String? apiKey,
  required String dshHome,
  required String workingDirectory,
  required String patchesDirectory,
  required String mcpEndpoint,
  required String mcpToken,
}) {
  model.validate();

  final trimmedApiKey = apiKey?.trim() ?? '';
  final hasApiKey = trimmedApiKey.isNotEmpty;
  if (hasApiKey && _containsControlChars(apiKey!)) {
    throw AgentHostException(
      AgentHostErrorCode.invalidArgument,
      'apiKey must not contain CR/LF or control characters',
    );
  }
  if (mcpToken.isEmpty) {
    throw AgentHostException(
      AgentHostErrorCode.invalidArgument,
      'mcpToken must not be empty',
    );
  }
  if (_containsControlChars(mcpToken)) {
    throw AgentHostException(
      AgentHostErrorCode.invalidArgument,
      'mcpToken must not contain CR/LF or control characters',
    );
  }
  if (!_isLoopbackHttpUrl(mcpEndpoint)) {
    throw AgentHostException(
      AgentHostErrorCode.invalidArgument,
      'mcpEndpoint must be a loopback http(s) URL',
    );
  }
  if (!_isAbsolutePath(dshHome)) {
    throw AgentHostException(
      AgentHostErrorCode.invalidArgument,
      'dshHome must be an absolute path',
    );
  }
  if (!_isAbsolutePath(workingDirectory)) {
    throw AgentHostException(
      AgentHostErrorCode.invalidArgument,
      'workingDirectory must be an absolute path',
    );
  }
  if (!_isAbsolutePath(patchesDirectory)) {
    throw AgentHostException(
      AgentHostErrorCode.invalidArgument,
      'patchesDirectory must be an absolute path',
    );
  }

  final environment = <String, String>{
    AgentHostEnvironmentKeys.dshHome: dshHome,
    AgentHostEnvironmentKeys.telemetryMode:
        AgentHostEnvironmentKeys.telemetryDisabled,
    if (hasApiKey) model.credentialRef: trimmedApiKey,
    if (model.baseURL != null) AgentHostEnvironmentKeys.baseUrl: model.baseURL!,
    if (model.proxyURL != null) ...<String, String>{
      AgentHostEnvironmentKeys.httpsProxy: model.proxyURL!,
      AgentHostEnvironmentKeys.httpProxy: model.proxyURL!,
    },
  };

  return ResolvedAgentLaunchConfig(
    runtime: runtime,
    model: model,
    dshHome: dshHome,
    workingDirectory: workingDirectory,
    patchesDirectory: patchesDirectory,
    mcpEndpoint: mcpEndpoint,
    mcpToken: mcpToken,
    apiKey: hasApiKey ? trimmedApiKey : null,
    environment: environment,
  );
}

enum AgentMode { off, external, embedded }

abstract final class AgentModeSettings {
  static const String v2Key = 'reader.agent.v2';

  static const String legacyV1Key = 'reader.agent.v1';

  static const int schemaVersion = 2;

  /// v2 优先；v2 存在但非法/未知 → off（不回落 v1）。
  /// v2 缺失时读取 v1 `{"enabled":true|false}` → external / off。
  static AgentMode decode({String? v2Value, String? legacyV1Value}) {
    if (v2Value != null) {
      final decoded = _tryDecodeMap(v2Value);
      if (decoded == null) return AgentMode.off;
      final rawSchema = decoded['schemaVersion'];
      if (rawSchema is! int || rawSchema != schemaVersion) {
        return AgentMode.off;
      }
      final rawMode = decoded['mode'];
      if (rawMode is! String) return AgentMode.off;
      for (final mode in AgentMode.values) {
        if (mode.name == rawMode) return mode;
      }
      return AgentMode.off;
    }
    if (legacyV1Value != null) {
      final decoded = _tryDecodeMap(legacyV1Value);
      if (decoded == null) return AgentMode.off;
      final enabled = decoded['enabled'];
      if (enabled is! bool) return AgentMode.off;
      return enabled ? AgentMode.external : AgentMode.off;
    }
    return AgentMode.off;
  }

  static String encode(AgentMode mode) => jsonEncode(<String, Object?>{
    'schemaVersion': schemaVersion,
    'mode': mode.name,
  });
}

Map<String, Object?>? _tryDecodeMap(String raw) {
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return null;
    final out = <String, Object?>{};
    for (final entry in decoded.entries) {
      if (entry.key is! String) return null;
      out[entry.key as String] = entry.value;
    }
    return out;
  } on FormatException {
    return null;
  }
}
