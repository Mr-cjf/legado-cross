import 'agent_host_errors.dart';

/// 模型凭据文件中的单条记录；toString 不输出明文值。
final class ModelCredentialEntry {
  const ModelCredentialEntry({required this.value, required this.updatedAt});

  final String value;

  final DateTime updatedAt;

  Map<String, Object?> toJson() => <String, Object?>{
        'value': value,
        'updatedAt': updatedAt.toUtc().toIso8601String(),
      };

  @override
  String toString() =>
      'ModelCredentialEntry(***, updatedAt: ${updatedAt.toIso8601String()})';

  @override
  bool operator ==(Object other) =>
      other is ModelCredentialEntry &&
      other.value == value &&
      other.updatedAt == updatedAt;

  @override
  int get hashCode => Object.hash(value, updatedAt);
}

final class ModelCredentialsFile {
  const ModelCredentialsFile({
    this.credentials = const <String, ModelCredentialEntry>{},
  });

  static const int schemaVersion = 1;

  final Map<String, ModelCredentialEntry> credentials;

  Map<String, Object?> toJson() => <String, Object?>{
        'schemaVersion': schemaVersion,
        'credentials': <String, Object?>{
          for (final entry in credentials.entries) entry.key: entry.value.toJson(),
        },
      };

  factory ModelCredentialsFile.fromJson(Map<String, Object?> json) {
    final schema = json['schemaVersion'];
    if (schema is! int || schema != schemaVersion) {
      throw ModelCredentialsException(
        AgentHostErrorCode.storeFailure,
        'unsupported model credentials schemaVersion: $schema',
      );
    }
    final rawCredentials = json['credentials'];
    final credentials = <String, ModelCredentialEntry>{};
    if (rawCredentials != null) {
      if (rawCredentials is! Map) {
        throw ModelCredentialsException(
          AgentHostErrorCode.storeFailure,
          'model credentials "credentials" must be an object',
        );
      }
      for (final entry in rawCredentials.entries) {
        final ref = entry.key;
        final rawEntry = entry.value;
        if (ref is! String) {
          throw ModelCredentialsException(
            AgentHostErrorCode.storeFailure,
            'model credential ref must be a string',
          );
        }
        if (rawEntry is! Map) {
          throw ModelCredentialsException(
            AgentHostErrorCode.storeFailure,
            'model credential "$ref" must be an object',
          );
        }
        final rawValue = rawEntry['value'];
        final rawUpdatedAt = rawEntry['updatedAt'];
        if (rawValue is! String || rawUpdatedAt is! String) {
          throw ModelCredentialsException(
            AgentHostErrorCode.storeFailure,
            'model credential "$ref" is malformed',
          );
        }
        final updatedAt = DateTime.tryParse(rawUpdatedAt);
        if (updatedAt == null) {
          throw ModelCredentialsException(
            AgentHostErrorCode.storeFailure,
            'model credential "$ref" has an invalid updatedAt',
          );
        }
        credentials[ref] = ModelCredentialEntry(
          value: rawValue,
          updatedAt: updatedAt.toUtc(),
        );
      }
    }
    return ModelCredentialsFile(credentials: credentials);
  }

  @override
  bool operator ==(Object other) =>
      other is ModelCredentialsFile && _mapEquals(other.credentials, credentials);

  @override
  int get hashCode => Object.hashAllUnordered(
        credentials.entries
            .map((entry) => Object.hash(entry.key, entry.value)),
      );
}

bool _mapEquals(
  Map<String, ModelCredentialEntry> a,
  Map<String, ModelCredentialEntry> b,
) {
  if (a.length != b.length) return false;
  for (final entry in a.entries) {
    if (!b.containsKey(entry.key)) return false;
    if (b[entry.key] != entry.value) return false;
  }
  return true;
}

/// 模型凭据存储接口（文件 `model-credentials.v1.json`，由 7D 实现）。
abstract interface class ModelCredentialsStore {
  static const String fileName = 'model-credentials.v1.json';

  /// 不存在返回 null；文件损坏抛
  /// [ModelCredentialsException]（`AgentHostErrorCode.storeFailure`）。
  Future<ModelCredentialEntry?> read(String credentialRef);

  /// [credentialRef] 正则同模型配置（`^[A-Z][A-Z0-9_]{0,63}$`）；
  /// [value] trim 后必须非空且不含 CR/LF/控制字符，否则
  /// [ModelCredentialsException]（`AgentHostErrorCode.credentialsInvalid`）。
  Future<void> write(String credentialRef, String value, {DateTime? now});

  Future<void> delete(String credentialRef);

  Future<void> close();
}