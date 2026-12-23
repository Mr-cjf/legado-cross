import '../../core/persistence/atomic_json_store.dart';
import 'agent_host_errors.dart';
import 'model_credentials_store.dart';

final RegExp _credentialRefPattern = RegExp(r'^[A-Z][A-Z0-9_]{0,63}$');
final RegExp _controlCharPattern = RegExp(r'[\x00-\x1F\x7F]');

/// 文件化 [ModelCredentialsStore]：`model-credentials.v1.json`
/// （见 `AgentHostLayout.modelCredentialsFile`），与 `tokens.v1.json` 分离。
///
/// - 文件不存在 / 无该 ref → `null`；
/// - 文件损坏（JSON / 结构 / `schemaVersion != 1`）→
///   [ModelCredentialsException]（`storeFailure`）；
/// - 写入校验：ref 同模型配置的 `^[A-Z][A-Z0-9_]{0,63}$`、
///   value 非空且不含 CR/LF/控制字符，否则
///   [ModelCredentialsException]（`credentialsInvalid`）；
/// - 读-改-写全程走单一串行队列：同一实例并发 [write] / [delete] 不丢条目；
/// - 任何异常消息与 `toString` 都不回显明文 value。
final class FileModelCredentialsStore implements ModelCredentialsStore {
  FileModelCredentialsStore({required this.store});

  final AtomicJsonStore store;

  Future<void> _queue = Future<void>.value();

  bool _closed = false;

  /// 串行化读-改-写；单次失败不毒化队列。
  Future<T> _serial<T>(Future<T> Function() action) {
    final result = _queue.then((_) => action());
    _queue = result.then<void>(
      (_) {},
      onError: (Object error, StackTrace stack) {},
    );
    return result;
  }

  @override
  Future<ModelCredentialEntry?> read(String credentialRef) => _serial(() async {
        final file = await _load();
        return file?.credentials[credentialRef];
      });

  @override
  Future<void> write(
    String credentialRef,
    String value, {
    DateTime? now,
  }) =>
      _serial(() async {
        if (!_credentialRefPattern.hasMatch(credentialRef)) {
          throw ModelCredentialsException(
            AgentHostErrorCode.credentialsInvalid,
            r'credentialRef must match ^[A-Z][A-Z0-9_]{0,63}$',
          );
        }
        if (_controlCharPattern.hasMatch(value)) {
          throw ModelCredentialsException(
            AgentHostErrorCode.credentialsInvalid,
            'credential value must not contain CR/LF or control characters',
          );
        }
        final normalized = value.trim();
        if (normalized.isEmpty) {
          throw ModelCredentialsException(
            AgentHostErrorCode.credentialsInvalid,
            'credential value must not be empty',
          );
        }
        final file = await _load();
        final entries = Map<String, ModelCredentialEntry>.of(
          file?.credentials ?? const <String, ModelCredentialEntry>{},
        );
        entries[credentialRef] = ModelCredentialEntry(
          value: normalized,
          updatedAt: (now ?? DateTime.now()).toUtc(),
        );
        await _write(entries);
      });

  @override
  Future<void> delete(String credentialRef) => _serial(() async {
        final file = await _load();
        final entries = Map<String, ModelCredentialEntry>.of(
          file?.credentials ?? const <String, ModelCredentialEntry>{},
        );
        if (!entries.containsKey(credentialRef)) return;
        entries.remove(credentialRef);
        // 即使条目删空也写回，保持 schemaVersion 有效的空 envelope。
        await _write(entries);
      });

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _queue;
    await store.close();
  }

  Future<ModelCredentialsFile?> _load() async {
    final StoredJson stored;
    try {
      stored = await store.read();
    } on AtomicStoreCorruptException catch (error) {
      throw ModelCredentialsException(
        AgentHostErrorCode.storeFailure,
        'model credentials file is corrupt',
        cause: error,
      );
    }
    if (stored.value.isEmpty) return null;
    return ModelCredentialsFile.fromJson(stored.value);
  }

  Future<void> _write(Map<String, ModelCredentialEntry> entries) async {
    try {
      await store.write(
        ModelCredentialsFile(credentials: entries).toJson(),
        // 不轮转备份：已删除的凭据不能从备份「复活」。
        retainBackup: false,
      );
    } on AgentHostException {
      rethrow;
    } catch (error) {
      throw ModelCredentialsException(
        AgentHostErrorCode.storeFailure,
        'failed to write model credentials',
        cause: error,
      );
    }
  }

  /// 诊断字符串：只暴露文件路径，不含任何凭据值。
  @override
  String toString() => 'FileModelCredentialsStore(${store.path})';
}
