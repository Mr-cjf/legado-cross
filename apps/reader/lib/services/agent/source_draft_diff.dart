/// 书源草案字段级 diff：比较正式库基底与候选书源的 `toJson()` 顶层键值。
///
/// 纯数据比较，不依赖 Flutter，供草案卡与测试复用。
library;

import 'dart:convert';

import '../../core/models/book_source.dart';

/// 单个字段的变更类型。
enum DraftFieldChangeKind {
  /// 基底没有该字段，候选有值。
  added,

  /// 基底与候选都有值但不同。
  modified,

  /// 基底有值，候选缺省。
  removed,
}

/// 字段值展示的最大长度；超出后截断并追加省略号。
const int draftFieldValueMaxLength = 80;

/// 一个字段的新增 / 修改 / 删除。
class DraftFieldChange {
  const DraftFieldChange({
    required this.field,
    required this.kind,
    this.before,
    this.after,
  });

  /// `BookSource.toJson()` 的顶层字段名。
  final String field;

  /// 变更类型。
  final DraftFieldChangeKind kind;

  /// 变更前的展示值；[DraftFieldChangeKind.added] 时为 null。
  final String? before;

  /// 变更后的展示值；[DraftFieldChangeKind.removed] 时为 null。
  final String? after;

  @override
  String toString() =>
      'DraftFieldChange($field, ${kind.name}, ${before ?? '-'} → '
      '${after ?? '-'})';
}

/// 计算 [candidate] 相对 [baseline] 的字段级差异。
///
/// - [baseline] 为空（新建书源，或读取基底失败）时，候选的非缺省字段全部记为
///   [DraftFieldChangeKind.added]；
/// - 比较基准是 `toJson()` 的顶层键值；`null`、空串、空容器都归为缺省，
///   不产生假 diff（`toJson()` 总会输出全部字段并带上字段默认值，因此
///   显式写默认值与缺省等价，不需要额外的默认值表）；
/// - 输出按字段名升序；值截断到 [draftFieldValueMaxLength] 字符。
List<DraftFieldChange> diffSourceFields(
  BookSource? baseline,
  BookSource candidate,
) {
  final before = baseline == null
      ? const <String, Object?>{}
      : _comparableFields(baseline);
  final after = _comparableFields(candidate);
  final fields = <String>{...before.keys, ...after.keys}.toList()..sort();
  final changes = <DraftFieldChange>[];
  for (final field in fields) {
    final oldValue = before[field];
    final newValue = after[field];
    if (_valuesEqual(oldValue, newValue)) continue;
    final kind = oldValue == null
        ? DraftFieldChangeKind.added
        : newValue == null
        ? DraftFieldChangeKind.removed
        : DraftFieldChangeKind.modified;
    changes.add(
      DraftFieldChange(
        field: field,
        kind: kind,
        before: oldValue == null ? null : _displayValue(oldValue),
        after: newValue == null ? null : _displayValue(newValue),
      ),
    );
  }
  return changes;
}

/// 归一后的可比较字段表：缺省字段不入列。
Map<String, Object?> _comparableFields(BookSource source) {
  final fields = <String, Object?>{};
  source.toJson().forEach((field, raw) {
    final value = _normalizeValue(raw);
    if (value == null) return;
    fields[field] = value;
  });
  return fields;
}

/// 把 null / 空串 / 空容器归一为 null（缺省），其余保持原值。
Object? _normalizeValue(Object? value) {
  if (value == null) return null;
  if (value is String) return value.trim().isEmpty ? null : value;
  if (value is Map) {
    final entries = <String, Object?>{};
    for (final entry in value.entries) {
      final normalized = _normalizeValue(entry.value);
      if (normalized == null) continue;
      entries['${entry.key}'] = normalized;
    }
    return entries.isEmpty ? null : entries;
  }
  if (value is List) {
    if (value.isEmpty) return null;
    return value.map(_normalizeValue).toList(growable: false);
  }
  return value;
}

/// 深度比较：先按稳定键序编码为 JSON 再比较，Map/List 也能正确判等。
bool _valuesEqual(Object? a, Object? b) =>
    _canonicalJson(a) == _canonicalJson(b);

/// 按字段名升序输出 JSON 文本，保证比较与展示结果稳定。
String _canonicalJson(Object? value) {
  if (value is Map) {
    final entries = value.entries.toList()
      ..sort((a, b) => '${a.key}'.compareTo('${b.key}'));
    final buffer = StringBuffer('{');
    for (var i = 0; i < entries.length; i++) {
      if (i > 0) buffer.write(',');
      buffer.write(jsonEncode('${entries[i].key}'));
      buffer.write(':');
      buffer.write(_canonicalJson(entries[i].value));
    }
    buffer.write('}');
    return buffer.toString();
  }
  if (value is List) {
    return '[${value.map(_canonicalJson).join(',')}]';
  }
  return jsonEncode(value);
}

/// 展示值：字符串原样，其余按紧凑 JSON 输出，再截断到上限。
String _displayValue(Object? value) {
  final text = switch (value) {
    null => '',
    final String string => string,
    _ => _canonicalJson(value),
  };
  return _truncate(text, draftFieldValueMaxLength);
}

String _truncate(String value, int maxLength) {
  if (value.length <= maxLength) return value;
  return '${value.substring(0, maxLength - 1)}…';
}
