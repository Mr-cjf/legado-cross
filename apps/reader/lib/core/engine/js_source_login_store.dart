/// JS 宿主 `source.putLoginHeader` / `source.putLoginInfo` 登录态持久存储。
///
/// 契约（当前实现策略，非上游源码复制；与 Legado 书源登录字段的差异在此记录）：
/// - 只保存**书源登录态**两个逻辑字段：`loginHeader` 与 `loginInfo`（均为
///   字符串，JSON 文本语义），每个内部 `sourceKey` 各至多一份；不提供写任意
///   字段、列分区、跨源读写或删除其它分区的能力。
/// - 分区按内部 `sourceKey` 隔离：不同内部键互不可见，同址异名书源各存各的。
///   内部键为空/空白时拒绝写入。
/// - 写入即时更新内存（同一次求值内的后续 `getLoginHeader()` /
///   `getLoginInfo()` / `getHeaderMap()` 立即可读），持久化异步调度并把多次
///   写入合并为一次完整快照落盘；[flush] 等待所有 pending 落盘完成，供进程
///   退出/书源切换前确保跨重启可恢复。
/// - 读取兼容书源快照：store 没有该内部键的条目时由调用方回退传入的初始
///   快照（`RuleContext.sourceLoginHeader` / `sourceLoginInfo`）。写入 `null`
///   只是清除覆盖条目：同脚本见面读 null，重启后回退到快照值。
/// - 单值长度与分区数均有上限；超限**原子拒绝**（不改内存、不排持久化），
///   由桥层按 [JsSourceLoginWriteResult] 上报对应诊断。
/// - 持久化文件结构
///   `{"version": 1, "sources": {"<内部 sourceKey>": {"loginHeader": "...", "loginInfo": "..."}}}`；
///   [loadJsSourceLoginStoreFromDirectory] 加载时严格校验
///   `version == jsSourceLoginStoreFormatVersion` 与合法形状（根对象、
///   `sources` 对象、键为非空白字符串、值为对象且两个字段均为字符串或缺失）。
///   文件缺失视为正常（空快照，无诊断）；损坏、形状非法或未来版本的文件按
///   空快照启动并上报脱敏诊断，且**不被覆盖**：后续保存在该文件仍存在时拒绝
///   写入，原文件字节保持原样。
/// - 加载与持久化失败经脱敏回调 [JsSourceLoginStore.onError] 上报
///   `(错误码, 成员名)`（成员名仅 `open` / `persist`），不含书源值、路径等
///   敏感信息；[JsSourceLoginStore.flush] 抛出的也是脱敏的
///   [JsSourceLoginStoreException]。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../contracts/rule_engine.dart';

/// 单个登录态字符串的默认最大长度（字符）。
const int defaultJsSourceLoginMaxLength = 65536;

/// 共享存储默认最多容纳的内部书源分区数。
const int defaultJsSourceLoginMaxSources = 1024;

/// 持久化文件名（位于存储目录下）。
const String jsSourceLoginStoreFileName = 'source-login.json';

/// 持久化文件格式版本号（加载时严格校验该值）。
const int jsSourceLoginStoreFormatVersion = 1;

/// 登录态快照：两个按内部键分区的字符串映射（不可变副本语义）。
class JsSourceLoginSnapshot {
  const JsSourceLoginSnapshot({
    this.loginHeaders = const <String, String>{},
    this.loginInfos = const <String, String>{},
  });

  /// 内部键 → 登录请求头文本（JSON）。
  final Map<String, String> loginHeaders;

  /// 内部键 → 登录信息文本（JSON）。
  final Map<String, String> loginInfos;

  /// 是否为空快照。
  bool get isEmpty => loginHeaders.isEmpty && loginInfos.isEmpty;
}

/// 登录态快照持久化回调：传入完整快照。
typedef JsSourceLoginSaver = Future<void> Function(
  JsSourceLoginSnapshot snapshot,
);

/// 登录态存储的脱敏持久化失败异常：只携带错误码与成员名，不含路径、书源值
/// 等敏感信息（由存储内部把原始 I/O 异常转换为本类型后再向上传播）。
class JsSourceLoginStoreException implements Exception {
  const JsSourceLoginStoreException(this.code, this.member);

  /// 脱敏错误码（见 [RuleDiagnosticCode]，持久化失败为 `E_STORAGE`）。
  final String code;

  /// 受控成员名（持久化失败固定为 `persist`）。
  final String member;

  @override
  String toString() => 'JsSourceLoginStoreException($code, $member)';
}

/// 单次登录态写入的结果。
enum JsSourceLoginWriteResult {
  /// 已接受（写入、清除覆盖或无变化）。
  written,

  /// 值超过 [JsSourceLoginStore.maxValueLength]，已原子拒绝。
  tooLong,

  /// 新增分区超过 [JsSourceLoginStore.maxSources]，已原子拒绝。
  tooManySources,

  /// 内部 `sourceKey` 为空/空白。
  invalidSourceKey,
}

/// 书源登录态持久存储：按内部 `sourceKey` 分区，异步合并落盘。
class JsSourceLoginStore {
  JsSourceLoginStore({
    required this._save,
    JsSourceLoginSnapshot initial = const JsSourceLoginSnapshot(),
    this.maxValueLength = defaultJsSourceLoginMaxLength,
    this.maxSources = defaultJsSourceLoginMaxSources,
    this.onError,
  }) {
    initial.loginHeaders.forEach((key, value) {
      if (key.trim().isNotEmpty) _headers[key] = value;
    });
    initial.loginInfos.forEach((key, value) {
      if (key.trim().isNotEmpty) _infos[key] = value;
    });
  }

  final JsSourceLoginSaver _save;

  /// 单值最大长度（字符）。
  final int maxValueLength;

  /// 最大分区数（有过写入的内部键个数）。
  final int maxSources;

  /// 加载/落盘失败时的脱敏诊断回调：`(错误码, 成员名)`；成员名仅 `open`
  /// （加载损坏/未来版本/读取失败，由加载函数上报）与 `persist`（保存失败），
  /// 不含书源值、路径等敏感信息。
  final void Function(String code, String member)? onError;

  final Map<String, String> _headers = <String, String>{};
  final Map<String, String> _infos = <String, String>{};
  Future<void> _pending = Future<void>.value();
  bool _persistScheduled = false;
  bool _dirty = false;
  JsSourceLoginStoreException? _lastPersistError;

  /// 当前快照（不可变副本，测试/调试用）。
  JsSourceLoginSnapshot snapshot() => JsSourceLoginSnapshot(
    loginHeaders: Map<String, String>.unmodifiable(
      Map<String, String>.from(_headers),
    ),
    loginInfos: Map<String, String>.unmodifiable(
      Map<String, String>.from(_infos),
    ),
  );

  /// 指定内部 `sourceKey` 的登录请求头。
  ///
  /// store 没有覆盖条目时回退 [initialLoginHeader]；条目为空串时返回空串，
  /// 不回退。内部键为空时直接返回 [initialLoginHeader]。
  String? getLoginHeader(String? sourceKey, {String? initialLoginHeader}) {
    final key = sourceKey ?? '';
    if (key.trim().isEmpty) return initialLoginHeader;
    if (!_headers.containsKey(key)) return initialLoginHeader;
    return _headers[key];
  }

  /// 该内部键是否有登录请求头覆盖条目（不含回退快照）。
  bool hasLoginHeaderOverride(String? sourceKey) =>
      sourceKey != null && _headers.containsKey(sourceKey);

  /// 指定内部 `sourceKey` 的登录信息。
  ///
  /// store 没有覆盖条目时回退 [initialLoginInfo]；条目为空串时返回空串，
  /// 不回退。内部键为空时直接返回 [initialLoginInfo]。
  String? getLoginInfo(String? sourceKey, {String? initialLoginInfo}) {
    final key = sourceKey ?? '';
    if (key.trim().isEmpty) return initialLoginInfo;
    if (!_infos.containsKey(key)) return initialLoginInfo;
    return _infos[key];
  }

  /// 该内部键是否有登录信息覆盖条目（不含回退快照）。
  bool hasLoginInfoOverride(String? sourceKey) =>
      sourceKey != null && _infos.containsKey(sourceKey);

  /// 写入内部键对应的登录请求头；`null` 清除覆盖条目。
  ///
  /// 立即更新内存并异步调度持久化；超长或新分区数超限时原子拒绝。
  JsSourceLoginWriteResult putLoginHeader(String sourceKey, String? value) =>
      _write(sourceKey, value, header: true);

  /// 清除内部键对应的登录请求头覆盖条目。
  JsSourceLoginWriteResult removeLoginHeader(String sourceKey) =>
      _write(sourceKey, null, header: true);

  /// 写入内部键对应的登录信息；`null` 清除覆盖条目。
  JsSourceLoginWriteResult putLoginInfo(String sourceKey, String? value) =>
      _write(sourceKey, value, header: false);

  /// 清除内部键对应的登录信息覆盖条目。
  JsSourceLoginWriteResult removeLoginInfo(String sourceKey) =>
      _write(sourceKey, null, header: false);

  JsSourceLoginWriteResult _write(
    String sourceKey,
    String? value, {
    required bool header,
  }) {
    if (sourceKey.trim().isEmpty) {
      return JsSourceLoginWriteResult.invalidSourceKey;
    }
    final target = header ? _headers : _infos;
    if (value == null) {
      if (target.remove(sourceKey) != null) _schedulePersist();
      return JsSourceLoginWriteResult.written;
    }
    if (value.length > maxValueLength) {
      return JsSourceLoginWriteResult.tooLong;
    }
    final exists = target.containsKey(sourceKey);
    if (!exists) {
      final keyCount = <String>{..._headers.keys, ..._infos.keys}.length;
      if (keyCount >= maxSources) {
        return JsSourceLoginWriteResult.tooManySources;
      }
    }
    if (exists && target[sourceKey] == value) {
      return JsSourceLoginWriteResult.written;
    }
    target[sourceKey] = value;
    _schedulePersist();
    return JsSourceLoginWriteResult.written;
  }

  /// 等待所有已调度的持久化落盘完成。
  ///
  /// 等待期间追加的写入会被一并排空：循环等待直到本次等待返回后没有新的
  /// 持久化链被追加，因此返回时磁盘快照已覆盖调用结束前的全部写入。
  /// 若此前落盘失败则在本调用中抛出最近一次脱敏错误
  /// （[JsSourceLoginStoreException]，不含路径/书源值；并清除错误标记，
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
    final snapshot = JsSourceLoginSnapshot(
      loginHeaders: Map<String, String>.from(_headers),
      loginInfos: Map<String, String>.from(_infos),
    );
    try {
      await _save(snapshot);
      _lastPersistError = null;
    } catch (_) {
      // 保留脏标记，下一次 flush/写入可重试；不让异常中断后续调度链。
      // 原始异常可能含路径/书源值，不外传：只上报脱敏错误码与成员名。
      _dirty = true;
      const failure = JsSourceLoginStoreException(
        RuleDiagnosticCode.storage,
        'persist',
      );
      _lastPersistError = failure;
      onError?.call(failure.code, failure.member);
    }
  }
}

/// 从目录加载文件持久化存储：`<directoryPath>/source-login.json`。
///
/// 文件结构
/// `{"version": 1, "sources": {"<内部 sourceKey>": {"loginHeader": "...", "loginInfo": "..."}}}`；
/// 加载严格校验 `version` 与合法形状（见 [JsSourceLoginStore] 契约）：
/// 文件缺失视为正常（空快照，无诊断）；损坏、形状非法或未来版本的文件按
/// 空快照启动，上报脱敏诊断 `(E_STORAGE, 'open')`，且**不覆盖原文件**——
/// 后续保存在该文件仍存在时拒绝写入并按保存失败处理。读取失败同样按
/// 损坏处理并保护原文件。
/// 落盘先写临时文件再原子 rename，目录不存在时自动创建；写入失败时尝试
/// 清理临时文件，避免把登录态残留在磁盘上。
Future<JsSourceLoginStore> loadJsSourceLoginStoreFromDirectory(
  String directoryPath, {
  void Function(String code, String member)? onError,
  int maxValueLength = defaultJsSourceLoginMaxLength,
  int maxSources = defaultJsSourceLoginMaxSources,
}) async {
  final directory = Directory(directoryPath);
  final file = File(
    '${directory.path}${Platform.pathSeparator}$jsSourceLoginStoreFileName',
  );
  var initial = const JsSourceLoginSnapshot();
  // 加载时见到损坏/未来版本/不可读文件时置位：保存不得覆盖该原文件。
  var preserveExisting = false;
  try {
    if (await file.exists()) {
      final text = await file.readAsString();
      final parsed = _parseJsSourceLoginSnapshot(text);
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
  return JsSourceLoginStore(
    save: (snapshot) async {
      // 原文件为损坏/未来版本且仍在时拒绝写入：不覆盖原文件，按保存失败
      // 处理（由 store 内部转成脱敏诊断与可重试脏快照）。
      if (preserveExisting && await file.exists()) {
        throw const JsSourceLoginStoreException(
          RuleDiagnosticCode.storage,
          'persist',
        );
      }
      await directory.create(recursive: true);
      final temp = File('${file.path}.tmp');
      try {
        final sources = <String, Object?>{};
        final keys = <String>{
          ...snapshot.loginHeaders.keys,
          ...snapshot.loginInfos.keys,
        };
        for (final key in keys) {
          final entry = <String, Object?>{};
          final header = snapshot.loginHeaders[key];
          if (header != null) entry['loginHeader'] = header;
          final info = snapshot.loginInfos[key];
          if (info != null) entry['loginInfo'] = info;
          sources[key] = entry;
        }
        await temp.writeAsString(
          jsonEncode(<String, Object>{
            'version': jsSourceLoginStoreFormatVersion,
            'sources': sources,
          }),
          flush: true,
        );
        await temp.rename(file.path);
      } catch (_) {
        // 清理临时文件，避免登录态残留；清理自身失败不掩盖原错误。
        try {
          if (await temp.exists()) await temp.delete();
        } catch (_) {}
        rethrow;
      }
    },
    initial: initial,
    maxValueLength: maxValueLength,
    maxSources: maxSources,
    onError: onError,
  );
}

/// 严格解析登录态快照文件内容：根必须为对象、`version` 恰为
/// [jsSourceLoginStoreFormatVersion]、`sources` 必须为对象且每个条目都是
/// 非空白字符串键 → 对象（`loginHeader` / `loginInfo` 为字符串或缺失）；
/// 任一不满足（含 JSON 解析失败，由调用方捕获）返回 null，表示损坏或未来
/// 版本文件。
JsSourceLoginSnapshot? _parseJsSourceLoginSnapshot(String text) {
  final dynamic decoded = jsonDecode(text);
  if (decoded is! Map) return null;
  final version = decoded['version'];
  if (version is! int || version != jsSourceLoginStoreFormatVersion) {
    return null;
  }
  final sources = decoded['sources'];
  if (sources is! Map) return null;
  final headers = <String, String>{};
  final infos = <String, String>{};
  for (final entry in sources.entries) {
    final key = entry.key;
    final value = entry.value;
    if (key is! String || key.trim().isEmpty || value is! Map) return null;
    final header = value['loginHeader'];
    if (header != null && header is! String) return null;
    final info = value['loginInfo'];
    if (info != null && info is! String) return null;
    if (header is String) headers[key] = header;
    if (info is String) infos[key] = info;
  }
  return JsSourceLoginSnapshot(loginHeaders: headers, loginInfos: infos);
}
