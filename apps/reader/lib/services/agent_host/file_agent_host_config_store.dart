import '../../core/persistence/atomic_json_store.dart';
import 'agent_host_errors.dart';
import 'agent_model_config.dart';

/// 文件化 [AgentHostConfigStore]：主文件 `config.v2.json`（见
/// `AgentHostLayout.configFile`），旧版 `config.v1.json` 仅用于迁移读取。
///
/// - 优先读取 v2；v2 存在但损坏/非法 → `invalidConfig`，绝不回退 v1 或覆盖；
/// - v2 不存在（或从未写入）时读取 v1，迁移为单个 default 档案返回，
///   不写入/不修改 v1；
/// - v2、v1 均不存在 → [AgentHostConfig.defaults]；
/// - 写入只写 v2，[AtomicJsonStore] 原子写入；配置本身不含 API key。
final class FileAgentHostConfigStore implements AgentHostConfigStore {
  FileAgentHostConfigStore({required this.store, this.legacyStore});

  final AtomicJsonStore store;

  /// 旧版 `config.v1.json` 的存储；仅当主文件缺失时读取。
  final AtomicJsonStore? legacyStore;

  bool _closed = false;

  @override
  Future<AgentHostConfig> read() async {
    final StoredJson stored;
    try {
      stored = await store.read();
    } on AtomicStoreCorruptException catch (error) {
      throw AgentHostException(
        AgentHostErrorCode.invalidConfig,
        'agent host config is corrupt: ${error.message}',
        cause: error,
      );
    }
    // 主备均缺失时 AtomicJsonStore 返回空对象。
    if (stored.value.isNotEmpty) {
      try {
        return AgentHostConfig.fromJson(stored.value);
      } on AgentHostException {
        rethrow;
      } catch (error) {
        throw AgentHostException(
          AgentHostErrorCode.invalidConfig,
          'agent host config is invalid: $error',
          cause: error,
        );
      }
    }
    final legacy = legacyStore;
    if (legacy == null) return AgentHostConfig.defaults();
    final StoredJson legacyStored;
    try {
      legacyStored = await legacy.read();
    } on AtomicStoreCorruptException catch (error) {
      throw AgentHostException(
        AgentHostErrorCode.invalidConfig,
        'legacy agent host config is corrupt: ${error.message}',
        cause: error,
      );
    }
    if (legacyStored.value.isEmpty) return AgentHostConfig.defaults();
    try {
      return AgentHostConfig.fromLegacyJson(legacyStored.value);
    } on AgentHostException {
      rethrow;
    } catch (error) {
      throw AgentHostException(
        AgentHostErrorCode.invalidConfig,
        'legacy agent host config is invalid: $error',
        cause: error,
      );
    }
  }

  @override
  Future<void> write(AgentHostConfig config) async {
    config.validate();
    try {
      await store.write(config.toJson());
    } on AgentHostException {
      rethrow;
    } catch (error) {
      throw AgentStoreException(
        'failed to write agent host config',
        cause: error,
      );
    }
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await store.close();
    await legacyStore?.close();
  }
}
