import 'dart:convert';

import 'agent_host_errors.dart';
import 'agent_runtime.dart';

final RegExp _credentialRefPattern = RegExp(r'^[A-Z][A-Z0-9_]{0,63}$');
final RegExp _windowsAbsolutePathPattern = RegExp(r'^[A-Za-z]:[\\/]');
final RegExp _loopbackIPv4Pattern = RegExp(r'^127(?:\.\d{1,3}){3}$');
final RegExp _controlCharPattern = RegExp(r'[\x00-\x1F\x7F]');

/// 由档案 id 派生合法且稳定的凭据存储标识（`PROFILE_` + 16 位十六进制）。
///
/// 仅用于凭据存储层，绝不作为环境变量名传给宿主进程。
String derivedProfileCredentialStorageRef(String profileId) {
  var fnv = 0x811c9dc5;
  var djb = 0x1505;
  for (final unit in profileId.codeUnits) {
    fnv = ((fnv ^ unit) * 0x01000193) & 0xFFFFFFFF;
    djb = ((djb * 33) + unit) & 0xFFFFFFFF;
  }
  final hex =
      '${fnv.toRadixString(16).padLeft(8, '0')}'
      '${djb.toRadixString(16).padLeft(8, '0')}';
  return 'PROFILE_${hex.toUpperCase()}';
}

/// 集中计算档案运行时环境变量名对应的凭据存储标识。
///
/// - 旧自定义 `credentialRef`（非默认值）原样作为存储标识，保留旧自定义能力；
/// - 默认档案 `default` 保持 `DEEPSEEK_API_KEY`，沿用旧 v1/default 已保存 Key；
/// - 其他档案由稳定不变的档案 id 派生独立存储标识，互不覆盖、也不回退读取
///   默认 Key。
String effectiveCredentialStorageRef({
  required String profileId,
  required String credentialRef,
}) {
  if (credentialRef != AgentModelConfig.defaultCredentialRef) {
    return credentialRef;
  }
  if (profileId == AgentHostConfig.defaultProfileId) {
    return AgentModelConfig.defaultCredentialRef;
  }
  return derivedProfileCredentialStorageRef(profileId);
}

/// 归一化模型服务根地址，仅用于判断提供方/服务地址是否等价。
///
/// 忽略域名大小写、默认端口与尾斜杠；scheme、host、端口、路径或非法文本
/// 不同则结果不同，保持严格拦截。
String normalizedModelBaseUrl(String? raw) {
  final value = raw?.trim() ?? '';
  if (value.isEmpty) return '';
  final uri = Uri.tryParse(value);
  if (uri == null) return value;
  final scheme = uri.scheme.toLowerCase();
  final host = uri.host.toLowerCase();
  final port = uri.port;
  final defaultPort = scheme == 'http' ? 80 : (scheme == 'https' ? 443 : 0);
  final portPart = port != 0 && port != defaultPort ? ':$port' : '';
  final path = uri.path.replaceFirst(RegExp(r'/+$'), '');
  return '$scheme://$host$portPart$path';
}

/// 判断模型的提供方或服务根地址是否发生变化。
///
/// UI 提示与网关拦截共用此判定，避免等价地址误提示或拦截放行不一致。
bool modelEndpointChanged(AgentModelConfig previous, AgentModelConfig next) {
  if (previous.provider.trim() != next.provider.trim()) return true;
  return normalizedModelBaseUrl(previous.baseURL) !=
      normalizedModelBaseUrl(next.baseURL);
}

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

final RegExp _modelProfileIdPattern = RegExp(
  r'^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$',
);

/// 本地模型配置档案：仅包含模型参数，不包含 API Key（凭据单独存放）。
final class AgentModelProfile {
  const AgentModelProfile({
    required this.id,
    this.name = '',
    required this.model,
  });

  final String id;

  /// 可选展示名；为空时 UI 使用 [model] 的模型名展示。
  final String name;

  final AgentModelConfig model;

  String get displayName {
    final trimmed = name.trim();
    return trimmed.isNotEmpty ? trimmed : model.model;
  }

  /// 该档案的凭据存储标识（与运行时环境变量名 [AgentModelConfig.credentialRef] 分离）。
  String get credentialStorageRef => effectiveCredentialStorageRef(
    profileId: id,
    credentialRef: model.credentialRef,
  );

  void validate() {
    if (!_modelProfileIdPattern.hasMatch(id)) {
      throw _invalidConfig(
        r'model profile id must match ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$',
      );
    }
    model.validate();
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    if (name.isNotEmpty) 'name': name,
    'model': model.toJson(),
  };

  factory AgentModelProfile.fromJson(Map<String, Object?> json) {
    final rawId = json['id'];
    if (rawId is! String) {
      throw _invalidConfig('model profile id must be a string');
    }
    final rawName = json['name'];
    if (rawName != null && rawName is! String) {
      throw _invalidConfig('model profile name must be a string');
    }
    final profile = AgentModelProfile(
      id: rawId,
      name: rawName is String ? rawName : '',
      model: AgentModelConfig.fromJson(_modelMap(json['model'], 'model')),
    );
    profile.validate();
    return profile;
  }

  @override
  bool operator ==(Object other) =>
      other is AgentModelProfile &&
      other.id == id &&
      other.name == name &&
      other.model == model;

  @override
  int get hashCode => Object.hash(id, name, model);
}

Map<String, Object?> _modelMap(Object? raw, String field) {
  if (raw is! Map) {
    throw _invalidConfig('$field must be an object');
  }
  final map = <String, Object?>{};
  for (final entry in raw.entries) {
    if (entry.key is! String) {
      throw _invalidConfig('$field keys must be strings');
    }
    map[entry.key as String] = entry.value;
  }
  return map;
}

/// Agent Host 配置（`config.v2.json`）：`modelProfiles` + `activeId` 存储多模型，
/// 顶层 `model` 继续作为当前档案投影，旧版 `config.v1.json` 由
/// [AgentHostConfig.fromLegacyJson] 迁移读取为单个默认档案。
final class AgentHostConfig {
  const AgentHostConfig({
    AgentModelConfig model = const AgentModelConfig(),
    List<AgentModelProfile>? modelProfiles,
    this.activeId = defaultProfileId,
    Map<String, Object?> extra = const <String, Object?>{},
  }) : _legacyModel = model,
       // 公开命名参数即模型档案/额外字段的对外 API，不能改用私有初始化形参。
       // ignore: prefer_initializing_formals
       _modelProfiles = modelProfiles,
       // ignore: prefer_initializing_formals
       _extra = extra;

  const AgentHostConfig.singleModel({
    required AgentModelConfig model,
    String activeId = defaultProfileId,
  }) : this(model: model, activeId: activeId);

  factory AgentHostConfig.defaults() =>
      const AgentHostConfig(model: AgentModelConfig());

  static const int schemaVersion = 2;

  static const String fileName = 'config.v2.json';

  static const String legacyFileName = 'config.v1.json';

  static const int legacySchemaVersion = 1;

  static const String defaultProfileId = 'default';

  final AgentModelConfig _legacyModel;

  final List<AgentModelProfile>? _modelProfiles;

  final String activeId;

  final Map<String, Object?> _extra;

  Map<String, Object?> get extra => _extra;

  AgentHostConfig copyWith({
    AgentModelConfig? model,
    List<AgentModelProfile>? modelProfiles,
    String? activeId,
  }) {
    final nextActiveId = activeId ?? this.activeId;
    var nextProfiles = modelProfiles ?? _modelProfiles;
    if (modelProfiles == null && model != null && nextProfiles != null) {
      // 多档案模式下改变当前模型：只替换 activeId 对应档案的模型，保留其他档案。
      var matched = false;
      nextProfiles = List<AgentModelProfile>.unmodifiable(
        nextProfiles.map((profile) {
          if (profile.id != nextActiveId) return profile;
          matched = true;
          return AgentModelProfile(
            id: profile.id,
            name: profile.name,
            model: model,
          );
        }),
      );
      if (!matched) {
        // 非法 activeId 不静默回退或改写，保留原档案列表交由 validate 拒绝。
        nextProfiles = _modelProfiles;
      }
    }
    return AgentHostConfig(
      model: model ?? _legacyModel,
      modelProfiles: nextProfiles,
      activeId: nextActiveId,
      extra: _extra,
    );
  }

  /// 档案列表；旧构造/旧文件未提供时归一化为单个默认档案。
  List<AgentModelProfile> get modelProfiles =>
      _modelProfiles ??
      <AgentModelProfile>[
        AgentModelProfile(id: defaultProfileId, model: _legacyModel),
      ];

  AgentModelProfile get activeProfile {
    final profiles = modelProfiles;
    for (final profile in profiles) {
      if (profile.id == activeId) return profile;
    }
    return profiles.first;
  }

  /// 当前激活模型（顶层 `model` 投影与运行时启动均使用它）。
  AgentModelConfig get model => activeProfile.model;

  /// 当前激活档案的凭据存储标识（读取/写入/清除 API Key 时使用）。
  String get activeCredentialStorageRef => activeProfile.credentialStorageRef;

  void validate() {
    final profiles = modelProfiles;
    if (profiles.isEmpty) {
      throw _invalidConfig('modelProfiles must not be empty');
    }
    final ids = <String>{};
    for (final profile in profiles) {
      profile.validate();
      if (!ids.add(profile.id)) {
        throw _invalidConfig('duplicate model profile id: ${profile.id}');
      }
    }
    if (!ids.contains(activeId)) {
      throw _invalidConfig('activeId must reference an existing model profile');
    }
  }

  Map<String, Object?> toJson() {
    // 非法 activeId 等状态不得在序列化时被静默纠正，直接拒绝写出。
    validate();
    final profiles = modelProfiles;
    final active = activeProfile;
    final out = <String, Object?>{..._extra};
    out['schemaVersion'] = schemaVersion;
    out['model'] = active.model.toJson();
    out['modelProfiles'] = <Object?>[
      for (final profile in profiles) profile.toJson(),
    ];
    out['activeId'] = active.id;
    return out;
  }

  factory AgentHostConfig.fromJson(Map<String, Object?> json) {
    final schema = json['schemaVersion'];
    if (schema is! int || schema != schemaVersion) {
      throw _invalidConfig('unsupported config schemaVersion: $schema');
    }
    final extra = <String, Object?>{};
    for (final entry in json.entries) {
      if (entry.key == 'schemaVersion' ||
          entry.key == 'model' ||
          entry.key == 'modelProfiles' ||
          entry.key == 'activeId') {
        continue;
      }
      extra[entry.key] = entry.value;
    }
    final rawProfiles = json['modelProfiles'];
    if (rawProfiles is! List) {
      throw _invalidConfig('modelProfiles must be a list');
    }
    if (rawProfiles.isEmpty) {
      throw _invalidConfig('modelProfiles must not be empty');
    }
    final profiles = <AgentModelProfile>[];
    for (final raw in rawProfiles) {
      profiles.add(
        AgentModelProfile.fromJson(_modelMap(raw, 'modelProfiles entry')),
      );
    }
    final rawActiveId = json['activeId'];
    if (rawActiveId is! String || rawActiveId.isEmpty) {
      throw _invalidConfig('activeId must reference an existing model profile');
    }
    final config = AgentHostConfig(
      modelProfiles: List<AgentModelProfile>.unmodifiable(profiles),
      activeId: rawActiveId,
      extra: Map<String, Object?>.unmodifiable(extra),
    );
    config.validate();
    return config;
  }

  /// 读取旧版 `config.v1.json`（schemaVersion 1、单 `model`）为单个默认档案。
  ///
  /// 旧文件中除 `schemaVersion`/`model` 外的未知字段保留在 [extra] 中。
  factory AgentHostConfig.fromLegacyJson(Map<String, Object?> json) {
    final schema = json['schemaVersion'];
    if (schema is! int || schema != legacySchemaVersion) {
      throw _invalidConfig('unsupported legacy config schemaVersion: $schema');
    }
    final extra = <String, Object?>{};
    for (final entry in json.entries) {
      if (entry.key == 'schemaVersion' || entry.key == 'model') continue;
      extra[entry.key] = entry.value;
    }
    final rawModel = json['model'];
    final model = AgentModelConfig.fromJson(_modelMap(rawModel, 'model'));
    return AgentHostConfig(
      model: model,
      extra: Map<String, Object?>.unmodifiable(extra),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is AgentHostConfig &&
      other.activeId == activeId &&
      _listEquals(other.modelProfiles, modelProfiles) &&
      _deepEquals(other._extra, _extra);

  @override
  int get hashCode => Object.hash(
    Object.hashAll(modelProfiles),
    activeId,
    Object.hashAllUnordered(
      _extra.entries.map(
        (entry) => Object.hash(entry.key, _deepHash(entry.value)),
      ),
    ),
  );
}

/// 与 [_deepEquals] 契约一致：Map/List 按内容哈希，而非对象标识。
int _deepHash(Object? value) {
  if (value is Map) {
    return Object.hashAllUnordered(
      value.entries.map(
        (entry) => Object.hash(entry.key, _deepHash(entry.value)),
      ),
    );
  }
  if (value is List) {
    return Object.hashAll(value.map(_deepHash));
  }
  return value.hashCode;
}

bool _listEquals<T>(List<T> a, List<T> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

bool _deepEquals(Object? a, Object? b) {
  if (identical(a, b)) return true;
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final entry in a.entries) {
      if (!b.containsKey(entry.key)) return false;
      if (!_deepEquals(entry.value, b[entry.key])) return false;
    }
    return true;
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_deepEquals(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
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
