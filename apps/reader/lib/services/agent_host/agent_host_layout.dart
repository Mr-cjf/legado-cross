import 'agent_host_errors.dart';
import 'agent_session_store.dart';

/// Agent Host 私有目录布局；仅做正斜杠字符串路径计算，不创建目录。
///
/// [rootDirectory] 目标为 `<app 数据根>/agent_store/agent_host`。
final class AgentHostLayout {
  const AgentHostLayout(this.rootDirectory);

  final String rootDirectory;

  String get configFile => _join('config.v2.json');

  /// 旧版单模型配置文件；仅用于迁移读取，不再写入。
  String get legacyConfigFile => _join('config.v1.json');

  String get modelCredentialsFile => _join('model-credentials.v1.json');

  String get runtimesDirectory => _join('runtimes');

  String runtimeDirectory(String platform, String arch, String runtimeVersion) =>
      _join('runtimes/$platform-$arch/$runtimeVersion');

  String get downloadsDirectory => _join('downloads');

  String get patchesDirectory => _join('patches');

  String get defaultPatchFile => _join('patches/legado-mcp.patch.yml');

  String get workspaceDirectory => _join('workspace');

  String get dshHomeDirectory => _join('dsh_home');

  String get resourceCacheDirectory => _join('resource_cache');

  String get sessionsDirectory => _join('sessions');

  String get sessionIndexFile => _join('sessions/index.v1.json');

  /// `sessions/<sessionId>.events.v1.jsonl`；非法 id 抛
  /// [AgentHostException]（`invalidArgument`），防止路径穿越。
  String sessionEventsFile(String sessionId) {
    if (!AgentSessionId.isValid(sessionId)) {
      throw AgentHostException(
        AgentHostErrorCode.invalidArgument,
        'invalid session id: $sessionId',
      );
    }
    return _join('sessions/$sessionId.events.v1.jsonl');
  }

  String _join(String relative) {
    // 统一为正斜杠，避免 Windows 原生分隔符与契约拼接口径混用。
    var base = rootDirectory.replaceAll('\\', '/');
    while (base.length > 1 && base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    if (base.isEmpty) return relative;
    if (base == '/') return '/$relative';
    return '$base/$relative';
  }
}