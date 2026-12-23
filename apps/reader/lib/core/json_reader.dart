/// JSON 值类型的中文描述，用于校验错误信息。
String describeJsonType(Object? value) {
  if (value == null) return 'null';
  if (value is String) return '字符串';
  if (value is bool) return '布尔值';
  if (value is num) return '数字';
  if (value is List) return '数组';
  if (value is Map) return '对象';
  return value.runtimeType.toString();
}

/// 将原始 JSON 值宽松转换为 bool；无法识别时返回 [defaultValue]。
bool coerceBool(Object? value, {bool defaultValue = false}) {
  if (value == null) return defaultValue;
  if (value is bool) return value;
  if (value is num) return value != 0;
  if (value is String) {
    final normalized = value.trim().toLowerCase();
    if (normalized == 'true' || normalized == '1') return true;
    if (normalized == 'false' || normalized == '0' || normalized.isEmpty) {
      return false;
    }
  }
  return defaultValue;
}

/// 将原始 JSON 值宽松转换为 int；无法识别时返回 [defaultValue]。
int coerceInt(Object? value, {int defaultValue = 0}) {
  if (value == null) return defaultValue;
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) {
    final trimmed = value.trim();
    final asInt = int.tryParse(trimmed);
    if (asInt != null) return asInt;
    return double.tryParse(trimmed)?.toInt() ?? defaultValue;
  }
  return defaultValue;
}

/// 逐字段读取 JSON，并自动记录未被读取的键（未知字段）。
///
/// 已知字段被读取后即从「剩余键」中移除；最终 [takeUnknown] 返回的
/// 即全部未知字段，用于向前兼容地原样保留。
class JsonReader {
  JsonReader(this.json) : _remaining = Map<String, dynamic>.of(json);

  final Map<String, dynamic> json;
  final Map<String, dynamic> _remaining;

  /// 读取字符串字段；非字符串值宽松转为字符串，缺失返回 null。
  String? readString(String key) {
    _remaining.remove(key);
    final value = json[key];
    if (value == null) return null;
    if (value is String) return value;
    return value.toString();
  }

  String readStringOrDefault(String key, String defaultValue) =>
      readString(key) ?? defaultValue;

  bool readBool(String key, {bool defaultValue = false}) {
    _remaining.remove(key);
    return coerceBool(json[key], defaultValue: defaultValue);
  }

  int readInt(String key, {int defaultValue = 0}) {
    _remaining.remove(key);
    return coerceInt(json[key], defaultValue: defaultValue);
  }

  /// 读取可空整数字段；缺失或无法解析时返回 null。
  int? readNullableInt(String key) {
    _remaining.remove(key);
    final value = json[key];
    if (value == null) return null;
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value.trim());
    return null;
  }

  /// 读取子对象；缺失或类型不符时返回空对象。
  Map<String, dynamic> readObject(String key) {
    _remaining.remove(key);
    final value = json[key];
    if (value is Map<String, dynamic>) return value;
    if (value is Map) return Map<String, dynamic>.from(value);
    return const <String, dynamic>{};
  }

  /// 返回所有未被读取的键值（未知字段）的不可变副本。
  Map<String, dynamic> takeUnknown() =>
      Map<String, dynamic>.unmodifiable(_remaining);
}
