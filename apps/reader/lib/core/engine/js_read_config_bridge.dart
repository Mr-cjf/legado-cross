/// JS 宿主 `java.*` 只读阅读 / 主题配置桥。
///
/// 契约（当前实现策略，非上游源码复制；与 Legado 的差异在此记录）：
/// - 成员：`getReadBookConfig`、`getReadBookConfigMap`、`getThemeConfig`、
///   `getThemeConfigMap`、`getThemeMode`，全部零参；传入任何实参按
///   `E_CAPABILITY_UNSUPPORTED` 拒绝（不猜测重载），返回 null（`getThemeMode`
///   仍返回默认值）。
/// - 只读：返回的是构造时的深拷贝快照，每次调用新建对象，脚本写入只作用于
///   本次调用副本，不回写宿主，也不跨调用保留。不提供任何写配置成员。
/// - 数据来源由调用方注入（`core/services` / 设置层投影），本桥不自行读取
///   设置文件、不访问存储或网络；调用方必须剔除凭据、令牌、存储路径等敏感
///   字段后再注入。
/// - 无数据时：`getReadBookConfig` / `getReadBookConfigMap` 返回 null；
///   `getThemeConfig` / `getThemeConfigMap` 返回 null；`getThemeMode` 返回
///   默认值（[defaultThemeMode]，当前为 0，与「跟随系统 / 浅色」缺省口径一致）。
/// - 注入数据只接受 JSON 兼容结构（`Map<String, Object?>` / `List` /
///   `String` / `num` / `bool` / `null`）；其他对象在构造期按 `toString()`
///   转为字符串，避免把
///   宿主对象带进 JS 作用域。
/// - 诊断只上报 `(错误码, 固定成员名)`，不回显配置内容。
library;

import '../contracts/rule_engine.dart';

const Object _unset = Object();

/// 只读配置桥：阅读配置 / 主题配置 / 主题模式快照。
class JsReadConfigBridge {
  JsReadConfigBridge({
    Map<String, Object?>? readBookConfig,
    Map<String, Object?>? themeConfig,
    Object? themeMode,
    this.defaultThemeMode = 0,
  }) : _readBookConfig = _sanitizeMap(readBookConfig),
       _themeConfig = _sanitizeMap(themeConfig),
       _themeMode = _sanitizeScalar(themeMode);

  /// 空配置桥：所有配置返回 null，主题模式返回默认值。
  factory JsReadConfigBridge.empty() => JsReadConfigBridge();

  /// 无主题模式数据时的默认返回值。
  final int defaultThemeMode;

  static const String memberGetReadBookConfig = 'getReadBookConfig';
  static const String memberGetReadBookConfigMap = 'getReadBookConfigMap';
  static const String memberGetThemeConfig = 'getThemeConfig';
  static const String memberGetThemeConfigMap = 'getThemeConfigMap';
  static const String memberGetThemeMode = 'getThemeMode';

  final Map<String, Object?>? _readBookConfig;
  final Map<String, Object?>? _themeConfig;
  final Object? _themeMode;

  /// 构造 `java` 对象上的五个成员；[onError] 只收到 `(错误码, 成员名)`。
  Map<String, dynamic> buildMembers({
    required void Function(String code, String member) onError,
  }) {
    // 每个成员单独构造闭包，只为上报固定的成员名。
    dynamic buildMember(String member, Object? Function() read) {
      return ([dynamic a = _unset, dynamic b = _unset, dynamic c = _unset]) {
        if (!identical(a, _unset) ||
            !identical(b, _unset) ||
            !identical(c, _unset)) {
          onError(RuleDiagnosticCode.capabilityUnsupported, member);
          return null;
        }
        final value = read();
        return value == null ? null : _deepCopy(value);
      };
    }

    dynamic getThemeModeMember([
      dynamic a = _unset,
      dynamic b = _unset,
      dynamic c = _unset,
    ]) {
      if (!identical(a, _unset) ||
          !identical(b, _unset) ||
          !identical(c, _unset)) {
        onError(RuleDiagnosticCode.capabilityUnsupported, memberGetThemeMode);
        return defaultThemeMode;
      }
      final mode = _themeMode;
      if (mode is String || mode is num || mode is bool) {
        return mode;
      }
      return defaultThemeMode;
    }

    return <String, dynamic>{
      memberGetReadBookConfig: buildMember(
        memberGetReadBookConfig,
        () => _readBookConfig,
      ),
      memberGetReadBookConfigMap: buildMember(
        memberGetReadBookConfigMap,
        () => _readBookConfig,
      ),
      memberGetThemeConfig: buildMember(
        memberGetThemeConfig,
        () => _themeConfig,
      ),
      memberGetThemeConfigMap: buildMember(
        memberGetThemeConfigMap,
        () => _themeConfig,
      ),
      memberGetThemeMode: getThemeModeMember,
    };
  }

  static Map<String, Object?>? _sanitizeMap(Map<String, Object?>? source) {
    if (source == null) return null;
    final copy = <String, Object?>{};
    for (final entry in source.entries) {
      copy[entry.key] = _sanitizeValue(entry.value);
    }
    return copy;
  }

  static Object? _sanitizeScalar(Object? value) {
    if (value == null) return null;
    if (value is String || value is num || value is bool) return value;
    if (value is Map || value is List) return _sanitizeValue(value);
    return value.toString();
  }

  static Object? _sanitizeValue(Object? value) {
    if (value == null || value is String || value is num || value is bool) {
      return value;
    }
    if (value is Map) {
      final copy = <String, Object?>{};
      for (final entry in value.entries) {
        copy[entry.key.toString()] = _sanitizeValue(entry.value);
      }
      return copy;
    }
    if (value is Iterable) {
      return value.map(_sanitizeValue).toList(growable: true);
    }
    return value.toString();
  }

  static Object? _deepCopy(Object? value) {
    if (value is Map) {
      return <String, Object?>{
        for (final entry in value.entries)
          entry.key.toString(): _deepCopy(entry.value),
      };
    }
    if (value is List) {
      return value.map(_deepCopy).toList(growable: true);
    }
    return value;
  }
}
