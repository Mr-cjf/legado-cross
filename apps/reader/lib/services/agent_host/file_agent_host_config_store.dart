import '../../core/persistence/atomic_json_store.dart';
import 'agent_host_errors.dart';
import 'agent_model_config.dart';

/// 文件化 [AgentHostConfigStore]：`config.v1.json`（见 `AgentHostLayout.configFile`）。
///
/// - 文件不存在（或从未写入）→ [AgentHostConfig.defaults]；
/// - 内容损坏 / 类型错误 / 校验失败 → [AgentHostException]（`invalidConfig`），
///   绝不静默覆盖现有文件；
/// - 写入前调用 [AgentModelConfig.validate]，通过后经 [AtomicJsonStore] 原子写入；
///   写入失败包装为 [AgentStoreException]（保留 cause）；
/// - 配置本身不含 API key，明文凭据存放在独立的
///   `model-credentials.v1.json`（见 `FileModelCredentialsStore`）。
///
/// 构造采用与 `AppRuntime` 一致的 `AtomicJsonStore` 注入方式：
/// `FileAgentHostConfigStore(store: AtomicJsonStore(layout.configFile))`。
final class FileAgentHostConfigStore implements AgentHostConfigStore {
  FileAgentHostConfigStore({required this.store});

  final AtomicJsonStore store;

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
    if (stored.value.isEmpty) return AgentHostConfig.defaults();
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

  @override
  Future<void> write(AgentHostConfig config) async {
    config.model.validate();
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
  }
}
