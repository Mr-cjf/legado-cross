/// JS 规则临时字符串变量表（后续供 `java.get('key')` / `java.put('key', value)` 使用）。
///
/// 契约（当前实现策略）：
/// - 纯内存临时表：不发起任何网络或磁盘 IO，不读取也不覆盖
///   `source.variable`（`source.getVariable()` / `source.setVariable()` 的
///   书源变量持久存储）或任何 `cache.*` 全局缓存；实例之间不共享。
/// - 实例内按内部 `sourceKey` 分区隔离：不同内部键读写互不可见。
///   `sourceKey` 为 null 或空白时，[JsRuleVariables.bind] 返回的视图只持有
///   本次临时分区，不进入实例共享区，对其它视图不可见。
/// - 键必须为非空白字符串；值只接受字符串，null、数字、布尔、数组、对象等
///   任意对象值一律拒绝，不做字符串化。
/// - 容量上限：单键/单值长度、每分区条目数、分区数与总长度（键长 + 值长）
///   均有上限；任一超限都原子拒绝（不改已有条目、不建空分区、不驱逐）。
/// - 所有失败均以枚举结果或空读脱敏返回，不含键名与值；调用方可映射为
///   `E_JS_EXCEPTION`（类型非法）或 `E_RESOURCE_LIMIT`（资源超限）诊断。
/// - 一次求值对可信 `sourceKey` 调用一次 [JsRuleVariables.bind] 并在
///   `java.get` / `java.put` 闭包间共享该视图；[JsRuleVariables.close] 后
///   视图读写全部被拒绝。
library;

/// 写键的结果。
enum JsRuleVariableWriteResult {
  /// 已写入（新增或覆盖）。
  written,

  /// 键为空/纯空白。
  invalidKey,

  /// 值不是字符串（null、数字、布尔、数组、对象等均拒绝）。
  invalidValue,

  /// 键/值超长、分区条目数/分区数/总长度超限；已原子拒绝。
  resourceLimit,

  /// 变量表已关闭。
  closed,
}

/// 单个分区（或单次临时视图）的条目与长度记账。
class _VariableBucket {
  final Map<String, String> entries = <String, String>{};
  int totalLength = 0;
}

/// JS 规则临时字符串变量表：实例内共享、按内部 `sourceKey` 分区。
class JsRuleVariables {
  JsRuleVariables({
    this.maxEntries = defaultMaxEntries,
    this.maxKeyLength = defaultMaxKeyLength,
    this.maxValueLength = defaultMaxValueLength,
    this.maxTotalLength = defaultMaxTotalLength,
    this.maxSources = defaultMaxSources,
  });

  /// 默认每个分区最多条目数。
  static const int defaultMaxEntries = 256;

  /// 默认单个键的最大长度（字符）。
  static const int defaultMaxKeyLength = 256;

  /// 默认单个值的最大长度（字符）。
  static const int defaultMaxValueLength = 4096;

  /// 默认总长度上限（字符，键长与值长之和；共享区与单次临时分区分别计）。
  static const int defaultMaxTotalLength = 65536;

  /// 默认共享区最大分区数（有过写入的内部 `sourceKey` 个数）。
  static const int defaultMaxSources = 1024;

  final int maxEntries;
  final int maxKeyLength;
  final int maxValueLength;
  final int maxTotalLength;
  final int maxSources;

  final Map<String, _VariableBucket> _buckets = <String, _VariableBucket>{};
  int _totalLength = 0;
  bool _closed = false;

  /// 是否已关闭。
  bool get isClosed => _closed;

  /// 共享区当前分区数（调试/测试用）。
  int get sourceCount => _buckets.length;

  /// 共享区当前总长度（键长 + 值长之和；调试/测试用）。
  int get totalLength => _totalLength;

  /// 为一次求值绑定视图。
  ///
  /// - [sourceKey] 非空白：视图读写落到该内部键的共享分区（按需创建）；
  /// - [sourceKey] 为 null 或空白：视图持有自己的单次临时分区，读写只在
  ///   本视图内可见，不占用 [maxSources]，也不计入实例总长度。
  JsRuleVariablesView bind(String? sourceKey) {
    final normalized = sourceKey?.trim() ?? '';
    return normalized.isEmpty
        ? JsRuleVariablesView._ephemeral(this, _VariableBucket())
        : JsRuleVariablesView._shared(this, normalized);
  }

  /// 按源清除共享分区并回收容量。
  ///
  /// [sourceKey] 不可信（null/空白）、已关闭或分区不存在时返回 false
  /// 且无任何副作用。
  bool clearSource(String? sourceKey) {
    if (_closed) return false;
    final normalized = sourceKey?.trim() ?? '';
    if (normalized.isEmpty) return false;
    final bucket = _buckets.remove(normalized);
    if (bucket == null) return false;
    _totalLength -= bucket.totalLength;
    return true;
  }

  /// 导出指定内部 `sourceKey` 分区的条目快照（不可变副本）。
  ///
  /// - [sourceKey] 不可信（null/空白）、分区不存在或变量表已关闭时返回空
  ///   映射，不创建分区、不改任何状态；
  /// - 返回值是调用时刻的副本，不随后续写入变化，也不暴露内部可变容器。
  ///
  /// 供 worker isolate 初始化同名分区（见 [replaceSource]）。
  Map<String, String> snapshotFor(String? sourceKey) {
    if (_closed) return const <String, String>{};
    final normalized = sourceKey?.trim() ?? '';
    if (normalized.isEmpty) return const <String, String>{};
    final bucket = _buckets[normalized];
    if (bucket == null) return const <String, String>{};
    return Map<String, String>.unmodifiable(
      Map<String, String>.from(bucket.entries),
    );
  }

  /// 用 [values] 整体替换指定内部 `sourceKey` 分区的条目。
  ///
  /// 原子语义（与 [JsRuleVariablesView.put] 的容量规则一致）：
  /// - 任一键为空白、键/值超长、条目数超限、分区数超限或总长度超限时返回
  ///   false，且不修改任何已有条目、不创建空分区、不驱逐任何分区；
  /// - 变量表已关闭或 [sourceKey] 为空白时返回 false；
  /// - [values] 为空时删除该分区并回收容量（幂等，返回 true）。
  ///
  /// 供 worker isolate 回放宿主侧已接受的写入（见 [snapshotFor]）。
  bool replaceSource(String sourceKey, Map<String, String> values) {
    if (_closed) return false;
    final normalized = sourceKey.trim();
    if (normalized.isEmpty) return false;
    final existing = _buckets[normalized];
    final oldLength = existing?.totalLength ?? 0;
    final incoming = <String, String>{};
    var newLength = 0;
    for (final entry in values.entries) {
      final key = entry.key;
      final value = entry.value;
      if (key.trim().isEmpty) return false;
      if (key.length > maxKeyLength || value.length > maxValueLength) {
        return false;
      }
      incoming[key] = value;
      newLength += key.length + value.length;
    }
    if (incoming.length > maxEntries) return false;
    if (existing == null &&
        incoming.isNotEmpty &&
        _buckets.length >= maxSources) {
      return false;
    }
    if (_totalLength - oldLength + newLength > maxTotalLength) return false;
    if (incoming.isEmpty) {
      if (existing != null) {
        _buckets.remove(normalized);
        _totalLength -= oldLength;
      }
      return true;
    }
    if (existing == null) {
      _buckets[normalized] = _VariableBucket()
        ..entries.addAll(incoming)
        ..totalLength = newLength;
    } else {
      existing.entries
        ..clear()
        ..addAll(incoming);
      existing.totalLength = newLength;
    }
    _totalLength += newLength - oldLength;
    return true;
  }

  /// 关闭：清空全部分区并拒绝后续读写；幂等。
  void close() {
    _closed = true;
    _buckets.clear();
    _totalLength = 0;
  }
}

/// 绑定到某个内部 `sourceKey`（或无键单次临时分区）的读写视图。
class JsRuleVariablesView {
  JsRuleVariablesView._shared(this._owner, String sourceKey)
    : _sourceKey = sourceKey,
      _ephemeral = null;

  JsRuleVariablesView._ephemeral(this._owner, _VariableBucket bucket)
    : _sourceKey = null,
      _ephemeral = bucket;

  final JsRuleVariables _owner;
  final String? _sourceKey;
  final _VariableBucket? _ephemeral;

  _VariableBucket? get _currentBucket =>
      _sourceKey == null ? _ephemeral : _owner._buckets[_sourceKey];

  /// 读取当前分区内的键；缺失、键无效或已关闭返回 null。
  String? get(String key) {
    if (_owner._closed || key.trim().isEmpty) return null;
    return _currentBucket?.entries[key];
  }

  /// 写入当前分区：值必须是字符串；类型非法、超限或已关闭时原子拒绝。
  JsRuleVariableWriteResult put(String key, Object? value) {
    final owner = _owner;
    if (owner._closed) return JsRuleVariableWriteResult.closed;
    if (key.trim().isEmpty) return JsRuleVariableWriteResult.invalidKey;
    if (value is! String) return JsRuleVariableWriteResult.invalidValue;
    if (key.length > owner.maxKeyLength ||
        value.length > owner.maxValueLength) {
      return JsRuleVariableWriteResult.resourceLimit;
    }
    final shared = _sourceKey != null;
    var bucket = shared ? owner._buckets[_sourceKey] : _ephemeral;
    final existing = bucket?.entries[key];
    final oldLength = existing == null ? 0 : key.length + existing.length;
    final newLength = key.length + value.length;
    if (existing == null && (bucket?.entries.length ?? 0) >= owner.maxEntries) {
      return JsRuleVariableWriteResult.resourceLimit;
    }
    final total = shared ? owner._totalLength : bucket!.totalLength;
    if (total - oldLength + newLength > owner.maxTotalLength) {
      return JsRuleVariableWriteResult.resourceLimit;
    }
    if (bucket == null) {
      if (owner._buckets.length >= owner.maxSources) {
        return JsRuleVariableWriteResult.resourceLimit;
      }
      bucket = _VariableBucket();
      owner._buckets[_sourceKey!] = bucket;
    }
    bucket.entries[key] = value;
    bucket.totalLength += newLength - oldLength;
    if (shared) owner._totalLength += newLength - oldLength;
    return JsRuleVariableWriteResult.written;
  }

  /// 写入当前分区（[put] 的命名别名）。
  ///
  /// 对齐 Legado `setLocal(key, value)` 的落点：写入语义、容量上限与原子拒绝
  /// 与 [put] 完全一致（值必须是字符串，非法键 / 超限 / 已关闭一律拒绝）。
  JsRuleVariableWriteResult set(String key, Object? value) => put(key, value);
}
