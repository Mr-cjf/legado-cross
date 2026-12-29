/// JS 宿主 `source.setVariable` 持久变量存储。
///
/// 契约（当前实现策略，非上游源码复制；与 Legado `BookSource.variable` 的差异在此记录）：
/// - 只保存**书源变量**一个逻辑字段：每个内部 `sourceKey` 对应至多一个字符串
///   （对齐 Legado `BookSource.variable` 的字符串语义）；不提供写任意字段、
///   列分区、跨源读写或删除其它分区的能力。
/// - 分区按内部 `sourceKey` 隔离：不同内部键互不可见，同址异名书源各存各的。
///   内部键为空/空白时拒绝写入。
/// - 写入即时更新内存（同一次求值内的后续 `source.getVariable()` 立即可读），
///   持久化异步调度并把多次写入合并为一次完整快照落盘；[flush] 等待所有
///   pending 落盘完成，供进程退出/书源切换前确保跨重启可恢复。
/// - 读取兼容书源快照：store 没有该内部键的条目时由调用方回退
///   `BookSource.extra['variable']`（见 [variableFor] 的 `initialSourceVariable`）。
///   写入 `null` 只是清除覆盖条目：同脚本见面读 null，重启后回退到快照值。
/// - 单值长度与分区数均有上限；超限**原子拒绝**（不改内存、不排持久化），
///   由桥层按 [JsSourceVariableWriteResult] 上报对应诊断。
/// - 持久化文件结构 `{"version": 1, "sources": {"<内部 sourceKey>": "<variable>"}}`；
///   [loadJsSourceVariableStoreFromDirectory] 加载时严格校验
///   `version == jsSourceVariableStoreFormatVersion` 与合法形状（根对象、
///   `sources` 对象、键为非空白字符串、值为字符串）。文件缺失视为正常
///   （空快照，无诊断）；损坏、形状非法或未来版本的文件按空快照启动并上报
///   脱敏诊断，且**不被覆盖**：后续保存在该文件仍存在时拒绝写入，原文件
///   字节保持原样。
/// - 加载与持久化失败经脱敏回调 [JsSourceVariableStore.onError] 上报
///   `(错误码, 成员名)`（成员名仅 `open` / `persist`），不含书源值、路径等
///   敏感信息；[JsSourceVariableStore.flush] 抛出的也是脱敏的
///   [JsSourceVariableStoreException]。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../contracts/rule_engine.dart';

/// 单个书源变量字符串的默认最大长度（字符）。
const int defaultJsSourceVariableMaxLength = 65536;

/// 共享存储默认最多容纳的内部书源分区数。
const int defaultJsSourceVariableMaxSources = 1024;

/// 持久化文件名（位于存储目录下）。
const String jsSourceVariableStoreFileName = 'source-variables.json';

/// 持久化文件格式版本号（加载时严格校验该值）。
const int jsSourceVariableStoreFormatVersion = 1;

/// 变量快照持久化回调：传入完整快照（内部键 → 变量文本）。
typedef JsSourceVariableSaver = Future<void> Function(
  Map<String, String> snapshot,
);

/// 变量存储的脱敏持久化失败异常：只携带错误码与成员名，不含路径、书源值
/// 等敏感信息（由存储内部把原始 I/O 异常转换为本类型后再向上传播）。
class JsSourceVariableStoreException implements Exception {
  const JsSourceVariableStoreException(this.code, this.member);

  /// 脱敏错误码（见 [RuleDiagnosticCode]，持久化失败为 `E_STORAGE`）。
  final String code;

  /// 受控成员名（持久化失败固定为 `persist`）。
  final String member;

  @override
  String toString() => 'JsSourceVariableStoreException($code, $member)';
}

/// 单次 `source.setVariable` 写入的结果。
enum JsSourceVariableWriteResult {
  /// 已接受（写入、清除覆盖或无变化）。
  written,

  /// 值超过 [JsSourceVariableStore.maxVariableLength]，已原子拒绝。
  tooLong,

  /// 新增分区超过 [JsSourceVariableStore.maxSources]，已原子拒绝。
  tooManySources,

  /// 内部 `sourceKey` 为空/空白。
  invalidSourceKey,
}

/// 书源变量持久存储：按内部 `sourceKey` 分区，异步合并落盘。
class JsSourceVariableStore {
  JsSourceVariableStore({
    required this._save,
    Map<String, String> initial = const <String, String>{},
    this.maxVariableLength = defaultJsSourceVariableMaxLength,
    this.maxSources = defaultJsSourceVariableMaxSources,
    this.onError,
  }) {
    initial.forEach((key, value) {
      if (key.trim().isNotEmpty) _entries[key] = value;
    });
  }

  final JsSourceVariableSaver _save;

  /// 单值最大长度（字符）。
  final int maxVariableLength;

  /// 最大分区数（有过写入的内部键个数）。
  final int maxSources;

  /// 加载/落盘失败时的脱敏诊断回调：`(错误码, 成员名)`；成员名仅 `open`
  /// （加载损坏/未来版本/读取失败，由加载函数上报）与 `persist`（保存失败），
  /// 不含书源值、路径等敏感信息。
  final void Function(String code, String member)? onError;

  final Map<String, String> _entries = <String, String>{};
  Future<void> _pending = Future<void>.value();
  bool _persistScheduled = false;
  bool _dirty = false;
  JsSourceVariableStoreException? _lastPersistError;

  /// 当前快照（不可变副本，测试/调试用）。
  Map<String, String> snapshot() =>
      Map<String, String>.unmodifiable(Map<String, String>.from(_entries));

  /// 指定内部 `sourceKey` 的变量值。
  ///
  /// store 没有覆盖条目时回退 [initialSourceVariable]（即
  /// `BookSource.extra['variable']` 的书源快照）；条目为空串时返回空串，
  /// 不回退。内部键为空时直接返回 [initialSourceVariable]。
  String? variableFor(String? sourceKey, {String? initialSourceVariable}) {
    final key = sourceKey ?? '';
    if (key.trim().isEmpty) return initialSourceVariable;
    if (!_entries.containsKey(key)) return initialSourceVariable;
    return _entries[key];
  }

  /// 该内部键是否有覆盖条目（不含回退快照）。
  bool hasOverride(String? sourceKey) =>
      sourceKey != null && _entries.containsKey(sourceKey);

  /// 写入内部键对应的变量值。
  ///
  /// - [value] 为 null：清除覆盖条目（回退快照语义由读方处理）。
  /// - [value] 为字符串：覆盖写入；空串作为正常值保存。
  /// - 立即更新内存并异步调度持久化；超长或新分区数超限时原子拒绝。
  JsSourceVariableWriteResult write(String sourceKey, String? value) {
    if (sourceKey.trim().isEmpty) {
      return JsSourceVariableWriteResult.invalidSourceKey;
    }
    if (value == null) {
      if (_entries.remove(sourceKey) != null) _schedulePersist();
      return JsSourceVariableWriteResult.written;
    }
    if (value.length > maxVariableLength) {
      return JsSourceVariableWriteResult.tooLong;
    }
    final exists = _entries.containsKey(sourceKey);
    if (!exists && _entries.length >= maxSources) {
      return JsSourceVariableWriteResult.tooManySources;
    }
    if (exists && _entries[sourceKey] == value) {
      return JsSourceVariableWriteResult.written;
    }
    _entries[sourceKey] = value;
    _schedulePersist();
    return JsSourceVariableWriteResult.written;
  }

  /// 等待所有已调度的持久化落盘完成。
  ///
  /// 等待期间追加的写入会被一并排空：循环等待直到本次等待返回后没有新的
  /// 持久化链被追加，因此返回时磁盘快照已覆盖调用结束前的全部写入。
  /// 若此前落盘失败则在本调用中抛出最近一次脱敏错误
  /// （[JsSourceVariableStoreException]，不含路径/书源值；并清除错误标记，
  /// 后续 [flush] 可按仍需重试的脏快照重试）。失败后不自动重排，避免持续
  /// 失败时无限自旋；脏快照与脱敏错误保留供后续重试。
  Future<void> flush() async {
    if (_dirty && !_persistScheduled) _schedulePersist();
    while (true) {
      final pending = _pending;
      await pending;
      // 追加写入会替换 `_pending` 链并置位 `_persistScheduled`；两者都不再
      // 变化时本轮等待已覆盖全部已调度写入（含失败路径：失败不再重排）。
      if (identical(pending, _pending) && !_persistScheduled) break;
    }
    final error = _lastPersistError;
    if (error != null) {
      _lastPersistError = null;
      throw error;
    }
  }

  void _schedulePersist() {
    _dirty = true;
    if (_persistScheduled) return;
    _persistScheduled = true;
    _pending = _pending.then((_) => _runPersist());
  }

  Future<void> _runPersist() async {
    _persistScheduled = false;
    if (!_dirty) return;
    _dirty = false;
    final snapshot = Map<String, String>.from(_entries);
    try {
      await _save(snapshot);
      _lastPersistError = null;
    } catch (_) {
      // 保留脏标记，下一次 flush/写入可重试；不让异常中断后续调度链。
      // 原始异常可能含路径/书源值，不外传：只上报脱敏错误码与成员名。
      _dirty = true;
      const failure = JsSourceVariableStoreException(
        RuleDiagnosticCode.storage,
        'persist',
      );
      _lastPersistError = failure;
      onError?.call(failure.code, failure.member);
    }
  }
}

/// 从目录加载文件持久化存储：`<directoryPath>/source-variables.json`。
///
/// 文件结构 `{"version": 1, "sources": {"<内部 sourceKey>": "<variable>"}}`；
/// 加载严格校验 `version` 与合法形状（见 [JsSourceVariableStore] 契约）：
/// 文件缺失视为正常（空快照，无诊断）；损坏、形状非法或未来版本的文件按
/// 空快照启动，上报脱敏诊断 `(E_STORAGE, 'open')`，且**不覆盖原文件**——
/// 后续保存在该文件仍存在时拒绝写入并按保存失败处理。读取失败同样按
/// 损坏处理并保护原文件。
/// 落盘先写临时文件再原子 rename，目录不存在时自动创建；写入失败时尝试
/// 清理临时文件，避免把书源变量残留在磁盘上。
Future<JsSourceVariableStore> loadJsSourceVariableStoreFromDirectory(
  String directoryPath, {
  void Function(String code, String member)? onError,
  int maxVariableLength = defaultJsSourceVariableMaxLength,
  int maxSources = defaultJsSourceVariableMaxSources,
}) async {
  final directory = Directory(directoryPath);
  final file = File(
    '${directory.path}${Platform.pathSeparator}$jsSourceVariableStoreFileName',
  );
  var initial = <String, String>{};
  // 加载时见到损坏/未来版本/不可读文件时置位：保存不得覆盖该原文件。
  var preserveExisting = false;
  try {
    if (await file.exists()) {
      final text = await file.readAsString();
      final parsed = _parseJsSourceVariableSnapshot(text);
      if (parsed == null) {
        // 损坏或未来版本：保护原文件，按空快照启动。
        preserveExisting = true;
        onError?.call(RuleDiagnosticCode.storage, 'open');
      } else {
        initial = parsed;
      }
    }
  } catch (_) {
    // 读取失败（权限/IO 等）：同样保护原文件，按空快照启动。
    preserveExisting = true;
    onError?.call(RuleDiagnosticCode.storage, 'open');
  }
  return JsSourceVariableStore(
    save: (snapshot) async {
      // 原文件为损坏/未来版本且仍在时拒绝写入：不覆盖原文件，按保存失败
      // 处理（由 store 内部转成脱敏诊断与可重试脏快照）。
      if (preserveExisting && await file.exists()) {
        throw const JsSourceVariableStoreException(
          RuleDiagnosticCode.storage,
          'persist',
        );
      }
      await directory.create(recursive: true);
      final temp = File('${file.path}.tmp');
      try {
        await temp.writeAsString(
          jsonEncode(<String, Object>{
            'version': jsSourceVariableStoreFormatVersion,
            'sources': snapshot,
          }),
          flush: true,
        );
        await temp.rename(file.path);
      } catch (_) {
        // 清理临时文件，避免书源变量残留；清理自身失败不掩盖原错误。
        try {
          if (await temp.exists()) await temp.delete();
        } catch (_) {}
        rethrow;
      }
    },
    initial: initial,
    maxVariableLength: maxVariableLength,
    maxSources: maxSources,
    onError: onError,
  );
}

/// 严格解析变量快照文件内容：根必须为对象、`version` 恰为
/// [jsSourceVariableStoreFormatVersion]、`sources` 必须为对象且每个条目都是
/// 非空白字符串键 → 字符串值；任一不满足（含 JSON 解析失败，由调用方捕获）
/// 返回 null，表示损坏或未来版本文件。
Map<String, String>? _parseJsSourceVariableSnapshot(String text) {
  final dynamic decoded = jsonDecode(text);
  if (decoded is! Map) return null;
  final version = decoded['version'];
  if (version is! int || version != jsSourceVariableStoreFormatVersion) {
    return null;
  }
  final sources = decoded['sources'];
  if (sources is! Map) return null;
  final result = <String, String>{};
  for (final entry in sources.entries) {
    final key = entry.key;
    final value = entry.value;
    if (key is! String || key.trim().isEmpty || value is! String) return null;
    result[key] = value;
  }
  return result;
}
