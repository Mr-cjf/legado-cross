import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../core/persistence/atomic_json_store.dart';

/// 本机 Agent 访问令牌对（MCP 与调试 WebSocket 各一个）。
class AgentCredentials {
  const AgentCredentials({required this.mcpToken, required this.wsToken});

  /// MCP Server 访问令牌（请求头 `X-Legado-Token`）。
  final String mcpToken;

  /// 调试 WebSocket 访问令牌。
  final String wsToken;
}

/// 令牌对的文件化存储：`tokens.v1.json`，envelope 为
/// `{schemaVersion:1, mcpToken, wsToken}`。
///
/// - 令牌由 `Random.secure()` 32 字节生成，base64Url 去填充（43 字符）；
/// - 文件缺失 / 结构非法 / 未知 schema 时重新生成并写盘（坏文件先旁路保留为
///   `<路径>.corrupt-<时间戳>`，旁路失败只告警）；空白 token 视为无效；
/// - 写盘失败直接上抛，内存中的令牌只在写盘成功后切换。
class AgentCredentialsStore {
  AgentCredentialsStore._(this._store, this._current, {this.onWarning});

  /// 当前支持的令牌文件 schemaVersion。
  static const int schemaVersion = 1;

  /// 令牌文件名。
  static const String fileName = 'tokens.v1.json';

  final AtomicJsonStore _store;

  /// 告警回调（旁路保留失败等场景触发）。
  final void Function(String message)? onWarning;

  AgentCredentials _current;

  bool _closed = false;

  /// 当前生效的令牌对。
  AgentCredentials get current => _current;

  /// 打开（或初始化）令牌存储。
  ///
  /// 文件缺失或内容不可用时生成新令牌并写盘；写盘失败上抛，不返回内存态。
  static Future<AgentCredentialsStore> open(
    AtomicJsonStore store, {
    void Function(String message)? onWarning,
  }) async {
    final StoredJson stored;
    try {
      stored = await store.read(isValid: _isValidEnvelope);
    } on AtomicStoreCorruptException {
      return _regenerate(store, onWarning);
    }
    if (stored.value.isEmpty) {
      return _regenerate(store, onWarning);
    }
    final loaded = _fromEnvelope(stored.value);
    if (loaded == null) {
      return _regenerate(store, onWarning);
    }
    return AgentCredentialsStore._(store, loaded, onWarning: onWarning);
  }

  /// 生成新令牌并写盘；写盘成功后才切换内存值。
  ///
  /// 默认轮换双 token；可用 [mcp] / [ws] 只轮换其中一个（另一个保持旧值）。
  Future<AgentCredentials> rotate({bool mcp = true, bool ws = true}) async {
    if (!mcp && !ws) return _current;
    final previous = _current;
    final generated = _randomCredentials();
    final next = AgentCredentials(
      mcpToken: mcp ? generated.mcpToken : previous.mcpToken,
      wsToken: ws ? generated.wsToken : previous.wsToken,
    );
    // 不保留旧备份：轮换后旧令牌不得残留于 .bak。
    await _store.write(
      _envelope(next),
      isValid: _isValidEnvelope,
      retainBackup: false,
    );
    _current = next;
    return next;
  }

  /// 关闭底层存储（幂等）。
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _store.close();
  }

  static Future<AgentCredentialsStore> _regenerate(
    AtomicJsonStore store,
    void Function(String message)? onWarning,
  ) async {
    await _preserveCorruptFile(store, onWarning);
    final credentials = _randomCredentials();
    await store.write(_envelope(credentials), isValid: _isValidEnvelope);
    return AgentCredentialsStore._(store, credentials, onWarning: onWarning);
  }

  /// 把不可用的旧文件旁路保留为 `<路径>.corrupt-<时间戳>`；失败只告警。
  static Future<void> _preserveCorruptFile(
    AtomicJsonStore store,
    void Function(String message)? onWarning,
  ) async {
    final source = File(store.path);
    bool exists;
    try {
      exists = await source.exists();
    } catch (_) {
      exists = false;
    }
    if (!exists) return;
    final stamp = DateTime.now().millisecondsSinceEpoch;
    var target = File('${store.path}.corrupt-$stamp');
    var seq = 1;
    try {
      while (await target.exists()) {
        target = File('${store.path}.corrupt-$stamp-${seq++}');
      }
      await source.rename(target.path);
    } catch (error) {
      onWarning?.call('令牌文件损坏且无法旁路保留（已重新生成）：$error');
    }
  }

  static AgentCredentials _randomCredentials() => AgentCredentials(
    mcpToken: _generateToken(),
    wsToken: _generateToken(),
  );

  /// 32 字节安全随机数 → base64Url 去填充（43 字符）。
  static String _generateToken() {
    final random = Random.secure();
    final bytes = List<int>.generate(32, (_) => random.nextInt(256));
    return base64UrlEncode(bytes).replaceAll('=', '');
  }

  static Map<String, Object?> _envelope(AgentCredentials credentials) =>
      <String, Object?>{
        'schemaVersion': schemaVersion,
        'mcpToken': credentials.mcpToken,
        'wsToken': credentials.wsToken,
      };

  static bool _isValidEnvelope(Map<String, Object?> value) {
    if (value['schemaVersion'] != schemaVersion) return false;
    return _tokenOf(value['mcpToken']) != null &&
        _tokenOf(value['wsToken']) != null;
  }

  static AgentCredentials? _fromEnvelope(Map<String, Object?> value) {
    final mcpToken = _tokenOf(value['mcpToken']);
    final wsToken = _tokenOf(value['wsToken']);
    if (mcpToken == null || wsToken == null) return null;
    return AgentCredentials(mcpToken: mcpToken, wsToken: wsToken);
  }

  static String? _tokenOf(Object? raw) {
    if (raw is! String || raw.trim().isEmpty) return null;
    return raw;
  }
}
