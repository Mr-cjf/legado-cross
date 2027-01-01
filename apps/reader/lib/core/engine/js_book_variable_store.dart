/// JS 宿主书级变量（`book.variable` / `getVariable` / `putVariable` /
/// `variableMap`）持久存储。
///
/// 契约（当前实现策略，非上游源码复制；与 Legado `Book.variable` 的差异在此
/// 记录）：
/// - 分区按内部 `bookKey`（形如 `<内部 sourceKey>|<bookUrl>`）隔离：同一本书
///   一个分区，分区内容是「变量名 → 变量值」的字符串映射（对齐 Legado
///   `Book.variable` 的 JSON 文本语义与 `Book.variableMap` 内存映射）。
/// - 写入即时更新内存（同一次求值内的后续 `getVariable(key)` 立即可读），
///   持久化异步调度并把多次写入合并为一次完整快照落盘；[flush] 等待所有
///   pending 落盘完成，供进程退出/求值结束前确保跨重启可恢复。
/// - `value` 为 null 表示删除该变量键；分区内变量全部删除后整个分区移除
///   （读方回退到书籍快照的初始变量文本）。
/// - 单值长度、每书变量键数与分区（书籍）数均有上限；超限**原子拒绝**（不改
///   内存、不排持久化），由桥层按 [JsBookVariableWriteResult] 上报对应诊断。
/// - 持久化文件结构 `{"version": 1, "books": {"<bookKey>": {"<变量名>": "<值>"}}}`；
///   [loadJsBookVariableStoreFromDirectory] 加载时严格校验
///   `version == jsBookVariableStoreFormatVersion` 与合法形状（根对象、
///   `books` 对象、分区键为非空白字符串、分区值为字符串映射）。文件缺失视为
///   正常（空快照，无诊断）；损坏、形状非法或未来版本的文件按空快照启动并
///   上报脱敏诊断，且**不被覆盖**：后续保存在该文件仍存在时拒绝写入，原文件
///   字节保持原样。
/// - 加载与持久化失败经脱敏回调 [JsBookVariableStore.onError] 上报
///   `(错误码, 成员名)`（成员名仅 `open` / `persist`），不含变量值、路径等
///   敏感信息；[JsBookVariableStore.flush] 抛出的也是脱敏的
///   [JsBookVariableStoreException]。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../contracts/rule_engine.dart';

/// 单个书级变量字符串的默认最大长度（字符）。
const int defaultJsBookVariableMaxLength = 65536;

/// 每本书默认最多容纳的变量键数。
const int defaultJsBookVariableMaxVariables = 256;

/// 共享存储默认最多容纳的书籍分区数。
const int defaultJsBookVariableMaxBooks = 512;

/// 持久化文件名（位于存储目录下）。
const String jsBookVariableStoreFileName = 'book-variables.json';

/// 持久化文件格式版本号（加载时严格校验该值）。
const int jsBookVariableStoreFormatVersion = 1;

/// 变量快照持久化回调：传入完整快照（`bookKey` → 变量映射）。
typedef JsBookVariableSaver = Future<void> Function(
  Map<String, Map<String, String>> snapshot,
);

/// 变量存储的脱敏持久化失败异常：只携带错误码与成员名，不含路径、变量值
/// 等敏感信息（由存储内部把原始 I/O 异常转换为本类型后再向上传播）。
class JsBookVariableStoreException implements Exception {
  const JsBookVariableStoreException(this.code, this.member);

  /// 脱敏错误码（见 [RuleDiagnosticCode]，持久化失败为 `E_STORAGE`）。
  final String code;

  /// 受控成员名（持久化失败固定为 `persist`）。
  final String member;

  @override
  String toString() => 'JsBookVariableStoreException($code, $member)';
}

/// 单次 `book.putVariable` 写入的结果。
enum JsBookVariableWriteResult {
  /// 已接受（写入、删除键或无变化）。
  written,

  /// 值超过 [JsBookVariableStore.maxVariableLength]，已原子拒绝。
  tooLong,

  /// 新增书籍分区超过 [JsBookVariableStore.maxBooks]，已原子拒绝。
  tooManyBooks,

  /// 新增变量键超过 [JsBookVariableStore.maxVariables]，已原子拒绝。
  tooManyVariables,

  /// `bookKey` 或变量名为空/空白。
  invalidKey,
}

/// 书级变量持久存储：按内部 `bookKey` 分区，异步合并落盘。
class JsBookVariableStore {
  JsBookVariableStore({
    required this._save,
    Map<String, Map<String, String>> initial =
        const <String, Map<String, String>>{},
    this.maxVariableLength = defaultJsBookVariableMaxLength,
    this.maxVariables = defaultJsBookVariableMaxVariables,
    this.maxBooks = defaultJsBookVariableMaxBooks,
    this.onError,
  }) {
    initial.forEach((key, value) {
      if (key.trim().isEmpty) return;
      final entry = <String, String>{};
      value.forEach((name, text) {
        if (name.trim().isEmpty) return;
        entry[name] = text;
      });
      if (entry.isEmpty) return;
      _books[key] = entry;
    });
  }

  final JsBookVariableSaver _save;

  /// 单值最大长度（字符）。
  final int maxVariableLength;

  /// 每本书最大变量键数。
  final int maxVariables;

  /// 最大书籍分区数。
  final int maxBooks;

  /// 加载/落盘失败时的脱敏诊断回调：`(错误码, 成员名)`；成员名仅 `open`
  /// （加载损坏/未来版本/读取失败，由加载函数上报）与 `persist`（保存失败），
  /// 不含变量值、路径等敏感信息。
  final void Function(String code, String member)? onError;

  final Map<String, Map<String, String>> _books =
      <String, Map<String, String>>{};
  Future<void> _pending = Future<void>.value();
  bool _persistScheduled = false;
  bool _dirty = false;
  JsBookVariableStoreException? _lastPersistError;

  /// 当前快照（不可变副本，测试/调试用）。
  Map<String, Map<String, String>> snapshot() {
    final result = <String, Map<String, String>>{};
    _books.forEach((key, value) {
      result[key] = Map<String, String>.unmodifiable(value);
    });
    return Map<String, Map<String, String>>.unmodifiable(result);
  }

  /// 指定 `bookKey` 的变量映射（不可变副本）；本站区无条目时返回 null。
  Map<String, String>? variablesFor(String? bookKey) {
    final key = bookKey ?? '';
    if (key.trim().isEmpty) return null;
    final entry = _books[key];
    if (entry == null) return null;
    return Map<String, String>.unmodifiable(Map<String, String>.from(entry));
  }

  /// 该 `bookKey` 是否有覆盖分区（不含书籍快照回退）。
  bool hasBook(String? bookKey) =>
      bookKey != null &&
      bookKey.trim().isNotEmpty &&
      _books.containsKey(bookKey);

  /// 写入 `bookKey` 下的单个变量键。
  ///
  /// - [value] 为 null：删除该变量键；分区变空时移除整个分区。
  /// - [value] 为字符串：写入（空串作为正常值保存）。
  /// - 立即更新内存并异步调度持久化；超长、变量键数或分区数超限时原子拒绝。
  JsBookVariableWriteResult putVariable(
    String bookKey,
    String key,
    String? value,
  ) {
    if (bookKey.trim().isEmpty || key.trim().isEmpty) {
      return JsBookVariableWriteResult.invalidKey;
    }
    final existing = _books[bookKey];
    if (value == null) {
      if (existing == null) return JsBookVariableWriteResult.written;
      if (existing.remove(key) == null) {
        return JsBookVariableWriteResult.written;
      }
      if (existing.isEmpty) _books.remove(bookKey);
      _schedulePersist();
      return JsBookVariableWriteResult.written;
    }
    if (value.length > maxVariableLength) {
      return JsBookVariableWriteResult.tooLong;
    }
    if (existing == null) {
      if (_books.length >= maxBooks) {
        return JsBookVariableWriteResult.tooManyBooks;
      }
      _books[bookKey] = <String, String>{key: value};
      _schedulePersist();
      return JsBookVariableWriteResult.written;
    }
    if (existing.containsKey(key)) {
      if (existing[key] == value) return JsBookVariableWriteResult.written;
      existing[key] = value;
      _schedulePersist();
      return JsBookVariableWriteResult.written;
    }
    if (existing.length >= maxVariables) {
      return JsBookVariableWriteResult.tooManyVariables;
    }
    existing[key] = value;
    _schedulePersist();
    return JsBookVariableWriteResult.written;
  }

  /// 等待所有已调度的持久化落盘完成。
  ///
  /// 等待期间追加的写入会被一并排空：循环等待直到本次等待返回后没有新的
  /// 持久化链被追加，因此返回时磁盘快照已覆盖调用结束前的全部写入。
  /// 若此前落盘失败则在本调用中抛出最近一次脱敏错误
  /// （[JsBookVariableStoreException]，不含路径/变量值；并清除错误标记，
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
    final snapshot = <String, Map<String, String>>{
      for (final entry in _books.entries)
        entry.key: Map<String, String>.from(entry.value),
    };
    try {
      await _save(snapshot);
      _lastPersistError = null;
    } catch (_) {
      // 保留脏标记，下一次 flush/写入可重试；不让异常中断后续调度链。
      // 原始异常可能含路径/变量值，不外传：只上报脱敏错误码与成员名。
      _dirty = true;
      const failure = JsBookVariableStoreException(
        RuleDiagnosticCode.storage,
        'persist',
      );
      _lastPersistError = failure;
      onError?.call(failure.code, failure.member);
    }
  }
}

/// 从目录加载文件持久化存储：`<directoryPath>/book-variables.json`。
///
/// 文件结构 `{"version": 1, "books": {"<bookKey>": {"<变量名>": "<值>"}}}`；
/// 加载严格校验 `version` 与合法形状（见 [JsBookVariableStore] 契约）：
/// 文件缺失视为正常（空快照，无诊断）；损坏、形状非法或未来版本的文件按
/// 空快照启动，上报脱敏诊断 `(E_STORAGE, 'open')`，且**不覆盖原文件**——
/// 后续保存在该文件仍存在时拒绝写入并按保存失败处理。读取失败同样按
/// 损坏处理并保护原文件。
/// 落盘先写临时文件再原子 rename，目录不存在时自动创建；写入失败时尝试
/// 清理临时文件，避免把书级变量残留在磁盘上。
Future<JsBookVariableStore> loadJsBookVariableStoreFromDirectory(
  String directoryPath, {
  void Function(String code, String member)? onError,
  int maxVariableLength = defaultJsBookVariableMaxLength,
  int maxVariables = defaultJsBookVariableMaxVariables,
  int maxBooks = defaultJsBookVariableMaxBooks,
}) async {
  final directory = Directory(directoryPath);
  final file = File(
    '${directory.path}${Platform.pathSeparator}$jsBookVariableStoreFileName',
  );
  var initial = <String, Map<String, String>>{};
  // 加载时见到损坏/未来版本/不可读文件时置位：保存不得覆盖该原文件。
  var preserveExisting = false;
  try {
    if (await file.exists()) {
      final text = await file.readAsString();
      final parsed = _parseJsBookVariableSnapshot(text);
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
  return JsBookVariableStore(
    save: (snapshot) async {
      // 原文件为损坏/未来版本且仍在时拒绝写入：不覆盖原文件，按保存失败
      // 处理（由 store 内部转成脱敏诊断与可重试脏快照）。
      if (preserveExisting && await file.exists()) {
        throw const JsBookVariableStoreException(
          RuleDiagnosticCode.storage,
          'persist',
        );
      }
      await directory.create(recursive: true);
      final temp = File('${file.path}.tmp');
      try {
        await temp.writeAsString(
          jsonEncode(<String, Object>{
            'version': jsBookVariableStoreFormatVersion,
            'books': snapshot,
          }),
          flush: true,
        );
        await temp.rename(file.path);
      } catch (_) {
        // 清理临时文件，避免书级变量残留；清理自身失败不掩盖原错误。
        try {
          if (await temp.exists()) await temp.delete();
        } catch (_) {}
        rethrow;
      }
    },
    initial: initial,
    maxVariableLength: maxVariableLength,
    maxVariables: maxVariables,
    maxBooks: maxBooks,
    onError: onError,
  );
}

/// 严格解析变量快照文件内容：根必须为对象、`version` 恰为
/// [jsBookVariableStoreFormatVersion]、`books` 必须为对象且每个条目都是
/// 非空白字符串键 → （非空白字符串键 → 字符串值）映射；任一不满足（含 JSON
/// 解析失败，由调用方捕获）返回 null，表示损坏或未来版本文件。
Map<String, Map<String, String>>? _parseJsBookVariableSnapshot(String text) {
  final dynamic decoded = jsonDecode(text);
  if (decoded is! Map) return null;
  final version = decoded['version'];
  if (version is! int || version != jsBookVariableStoreFormatVersion) {
    return null;
  }
  final books = decoded['books'];
  if (books is! Map) return null;
  final result = <String, Map<String, String>>{};
  for (final entry in books.entries) {
    final key = entry.key;
    final value = entry.value;
    if (key is! String || key.trim().isEmpty || value is! Map) return null;
    final variables = <String, String>{};
    for (final item in value.entries) {
      final name = item.key;
      final text = item.value;
      if (name is! String || name.trim().isEmpty || text is! String) {
        return null;
      }
      variables[name] = text;
    }
    if (variables.isEmpty) continue;
    result[key] = variables;
  }
  return result;
}
