import 'dart:async';
import 'dart:collection';
import 'dart:io';

import '../codec/book_source_codec.dart';
import '../contracts/book_source_repository.dart';
import '../contracts/book_source_validator.dart';
import '../impl/default_book_source_validator.dart';
import '../impl/source_key_policy.dart';
import '../json_reader.dart';
import '../models/book_source.dart';
import 'atomic_json_store.dart';

/// 条件保存（CAS）时期望 revision 与实际不符。
class BookSourceConflictException implements Exception {
  const BookSourceConflictException({
    required this.expectedRevision,
    required this.actualRevision,
  });

  final int expectedRevision;
  final int actualRevision;

  String get message =>
      '书源仓库版本冲突：期望 revision=$expectedRevision，实际 revision=$actualRevision';

  @override
  String toString() => 'BookSourceConflictException: $message';
}

/// 批量条件提交（[FileBookSourceRepository.commitConditional]）时的版本冲突。
///
/// 继承 [BookSourceConflictException] 以兼容既有 CAS 调用方的异常捕获。
class BookSourceRevisionConflictException extends BookSourceConflictException {
  const BookSourceRevisionConflictException({
    required super.expectedRevision,
    required super.actualRevision,
  });

  @override
  String get message =>
      '书源仓库版本冲突：期望 revision=$expectedRevision，实际 revision=$actualRevision';

  @override
  String toString() => 'BookSourceRevisionConflictException: $message';
}

/// 条件提交结果。
class BookSourceCommitResult {
  const BookSourceCommitResult({
    required this.revision,
    required this.upserted,
    required this.deleted,
    required this.changed,
    required this.recoveredFromBackup,
  });

  /// 提交后的 revision（无变化时为当前 revision）。
  final int revision;

  /// 实际发生变化的 upsert 数量（内容与现有一致的 upsert 不计入）。
  final int upserted;

  /// 实际删除的数量（不存在的 URL 不计入）。
  final int deleted;

  /// 是否实际发生了变更（无变化时不写盘、revision 不变）。
  final bool changed;

  /// 仓库打开时是否处于「从备份恢复」状态。
  final bool recoveredFromBackup;

  @override
  String toString() =>
      'BookSourceCommitResult(revision=$revision, upserted=$upserted, '
      'deleted=$deleted, changed=$changed, '
      'recoveredFromBackup=$recoveredFromBackup)';
}

/// 文件化书源仓库：基于 [AtomicJsonStore] 持久化 `sources.v1.json`。
///
/// 文件内容为内部 envelope：`{schemaVersion:1, revision:int, sources:[Legado JSON...]}`；
/// [exportJson] 仍输出 Legado 兼容的纯书源数组（不含 envelope）。
///
/// 提交语义：每次成功写盘后 `revision` 递增 1；写盘失败时内存状态不提前提交。
///
/// 内存隔离边界（大数据量下不逐条深拷贝）：
/// - 写入侧（[save] / [saveConditional] / [commitConditional] / [commitBatch] /
///   [importJson] 的入参及其返回的导入条目）保存的是独立副本，调用方之后修改
///   传入对象不会影响仓库内存态与磁盘；
/// - 读取侧（[getByUrl] / [getBySourceKey] / [getAll]）**不做深拷贝**，直接返回
///   仓库内部共享的 [BookSource] 实例；[getAll] 只是每次新建一个只读列表。
///   调用方必须把读到的书源视为只读：`BookSource` 的字段不可写，但 `extra` 与
///   规则 `extra` 里的嵌套 Map/List 仍是可变对象，修改它们会污染仓库内存态
///   （重新提交前不会落盘）。
class FileBookSourceRepository
    implements
        BookSourceRepository,
        BookSourceMultiSourceRepository,
        BookSourceBatchRepository {
  FileBookSourceRepository._(
    this._store,
    this._validator,
    this._sources,
    this._revision, {
    required this.recoveredFromBackup,
    this.onWarning,
  });

  /// 当前 envelope 版本。
  static const int schemaVersion = 1;

  final AtomicJsonStore _store;
  final BookSourceValidator _validator;
  final Map<String, BookSource> _sources;
  int _revision;

  /// 打开时是否从备份恢复（主文件损坏）。
  final bool recoveredFromBackup;

  /// 告警回调（主文件修复失败等场景触发）。
  final void Function(String message)? onWarning;

  String? _openWarning;

  /// 打开/修复过程中产生的告警文本（多条以 `；` 连接；无告警为 null）。
  String? get openWarning => _openWarning;

  Future<void> _serial = Future<void>.value();

  /// 当前修订号（每次成功提交 +1；供草案确认 CAS 使用）。
  int get revision => _revision;

  /// 从底层存储加载仓库。
  ///
  /// - 空存储 → 空仓库、revision=0；
  /// - 主文件损坏（JSON 坏、envelope 结构非法、条目非法等）→ 回退有效备份，
  ///   并主动把主文件修复为合法 envelope（不删除备份）；备份也不可用时抛
  ///   [AtomicStoreCorruptException]；
  /// - 主文件 `schemaVersion` 不支持而备份为支持版本 → 先把原主文件另存为
  ///   `<文件名>.v<版本号>.unsupported`（绝不删除/覆盖），再用备份内容写一次 v1
  ///   主文件并告警；另存失败则不写任何内容并抛 [UnsupportedSchemaVersionException]；
  ///   备份也不可用时抛 [UnsupportedSchemaVersionException] 且不覆盖文件。
  static Future<FileBookSourceRepository> open(
    AtomicJsonStore store, {
    BookSourceValidator? validator,
    void Function(String message)? onWarning,
  }) async {
    final effectiveValidator = validator ?? const DefaultBookSourceValidator();
    final stored = await store.read(isValid: _isEnvelopeReadable);

    if (stored.value.isEmpty) {
      return FileBookSourceRepository._(
        store,
        effectiveValidator,
        <String, BookSource>{},
        0,
        recoveredFromBackup: false,
        onWarning: onWarning,
      );
    }

    final version = stored.value['schemaVersion'];
    if (version is int && version != schemaVersion) {
      // 主文件版本不支持：若主文件本身可读（非从备份恢复）则尝试备份。
      if (!stored.recoveredFromBackup) {
        final fallback = await _loadSupportedBackup(
          store,
          effectiveValidator,
          onWarning,
          foundVersion: version,
        );
        if (fallback != null) return fallback;
      }
      throw UnsupportedSchemaVersionException(
        found: version,
        supported: schemaVersion,
        path: store.path,
      );
    }

    final parsed = _tryParseEnvelope(stored.value);
    if (parsed == null) {
      throw AtomicStoreCorruptException(
        path: store.path,
        message: '书源 envelope 非法',
      );
    }
    final repo = FileBookSourceRepository._(
      store,
      effectiveValidator,
      parsed.sources,
      parsed.revision,
      recoveredFromBackup: stored.recoveredFromBackup,
      onWarning: onWarning,
    );
    if (stored.recoveredFromBackup) {
      await repo._repairMainFromBackup();
    }
    return repo;
  }

  /// 主文件 schemaVersion 不受支持时，尝试从备份（支持版本）恢复。
  ///
  /// 保数据修复：先把原主文件重命名保留为同目录旁路文件
  /// `<原文件名>.v<版本号>.unsupported`，再用备份内容写一份 v1 主文件（只写一次）。
  /// 旁路改名失败（或被占用）时不写任何内容并返回 null，由调用方抛
  /// [UnsupportedSchemaVersionException]（携带原版本号），保证未知版本数据不被覆盖。
  static Future<FileBookSourceRepository?> _loadSupportedBackup(
    AtomicJsonStore store,
    BookSourceValidator validator,
    void Function(String message)? onWarning, {
    required int foundVersion,
  }) async {
    StoredJson? backup;
    try {
      backup = await store.readBackup(isValid: _isEnvelopeReadable);
    } on AtomicStoreCorruptException {
      return null;
    }
    if (backup == null || backup.value.isEmpty) return null;
    if (backup.value['schemaVersion'] != schemaVersion) return null;
    final parsed = _tryParseEnvelope(backup.value);
    if (parsed == null) return null;
    final repo = FileBookSourceRepository._(
      store,
      validator,
      parsed.sources,
      parsed.revision,
      recoveredFromBackup: true,
      onWarning: onWarning,
    );
    return await repo._preserveUnsupportedMain(foundVersion) ? repo : null;
  }

  /// 版本降级保数据修复：原主文件另存为旁路文件，再用备份内容写 v1 主文件。
  ///
  /// - 旁路改名失败（或被占用）：不写任何内容，返回 false；
  /// - 只写一次主文件（不重复写以保持备份与主文件一致），备份本身保持有效 v1；
  /// - 成功后追加可读告警，说明未知版本数据已另存、当前使用备份数据。
  Future<bool> _preserveUnsupportedMain(int foundVersion) async {
    final String sidecar;
    try {
      sidecar = await _unsupportedSidecarPath(foundVersion);
    } catch (error) {
      _warn('书源主文件修复失败（无法确定另存路径，未做任何覆盖）：$error');
      return false;
    }
    try {
      // 只写一次；preserveExistingAt 保证原主文件字节被重命名保留而非覆盖。
      await _store.write(
        _envelope(_sources, _revision),
        isValid: _isEnvelopeReadable,
        preserveExistingAt: sidecar,
      );
    } catch (error) {
      _warn('书源主文件修复失败（未知版本数据无法另存，未做任何覆盖）：$error');
      return false;
    }
    final name = sidecar.split(Platform.pathSeparator).last;
    _warn(
      '检测到更新版本数据（schemaVersion=$foundVersion），'
      '已另存为 $name，当前使用备份数据',
    );
    return true;
  }

  /// 未知版本主文件的旁路保存路径：`<path>.v<版本号>.unsupported`，
  /// 已存在时追加 `.<yyyyMMddHHmmss>`，再冲突时追加自增序号。
  Future<String> _unsupportedSidecarPath(int version) async {
    final base = '${_store.path}.v$version.unsupported';
    if (!await File(base).exists()) return base;
    final now = DateTime.now();
    String two(int value) => value.toString().padLeft(2, '0');
    final stamp =
        '${now.year}${two(now.month)}${two(now.day)}'
        '${two(now.hour)}${two(now.minute)}${two(now.second)}';
    final stamped = '$base.$stamp';
    if (!await File(stamped).exists()) return stamped;
    for (var seq = 1; ; seq++) {
      final candidate = '$stamped.$seq';
      if (!await File(candidate).exists()) return candidate;
    }
  }

  /// 底层读取校验：空对象视为全新存储；未知 int 版本放行交由上层决定
  /// （回退备份或抛 [UnsupportedSchemaVersionException]）；当前版本必须能完整解析。
  static bool _isEnvelopeReadable(Map<String, Object?> value) {
    if (value.isEmpty) return true;
    final version = value['schemaVersion'];
    if (version is int && version != schemaVersion) return true;
    if (version != schemaVersion) return false;
    return _tryParseEnvelope(value) != null;
  }

  static _ParsedBookSourceEnvelope? _tryParseEnvelope(
    Map<String, Object?> value,
  ) {
    final revisionRaw = value['revision'];
    final sourcesRaw = value['sources'];
    if (revisionRaw is! int || revisionRaw < 0) return null;
    if (sourcesRaw is! List) return null;
    final sources = <String, BookSource>{};
    for (var i = 0; i < sourcesRaw.length; i++) {
      final raw = sourcesRaw[i];
      if (raw is! Map) return null;
      final BookSource source;
      try {
        source = BookSource.fromInternalJson(Map<String, dynamic>.from(raw));
      } catch (_) {
        return null;
      }
      sources[source.sourceKey] = source;
    }
    return _ParsedBookSourceEnvelope(sources, revisionRaw);
  }

  /// 用内存中（来自备份的）状态修复主文件；失败仅告警，不阻断读取、不删除备份。
  Future<void> _repairMainFromBackup() async {
    final envelope = _envelope(_sources, _revision);
    try {
      // retainBackup 保持默认 true：不删除备份。
      await _store.write(envelope, isValid: _isEnvelopeReadable);
    } catch (error) {
      _warn('书源主文件修复失败（已从备份加载，不阻断读取；后续写入会覆盖）：$error');
      return;
    }
    // 原主文件若为「合法 JSON 但结构非法」，上一次写盘已把它轮转为备份；
    // 再写一次让备份恢复为与修复后主文件一致的合法内容（失败不阻断读取）。
    try {
      await _store.write(envelope, isValid: _isEnvelopeReadable);
    } catch (error) {
      _warn('书源备份修复失败（主文件已修复）：$error');
    }
  }

  void _warn(String message) {
    final current = _openWarning;
    _openWarning = current == null ? message : '$current；$message';
    onWarning?.call(message);
  }

  @override
  Future<BookSource?> getByUrl(String bookSourceUrl) async {
    final key = resolveSourceSelectorKey(_sources.values, bookSourceUrl);
    return key == null ? null : _sources[key];
  }

  @override
  Future<BookSource?> getBySourceKey(String sourceKey) async =>
      _sources[sourceKey];

  /// 返回新建的只读列表；元素为仓库内部共享实例（不逐条深拷贝，见类文档）。
  @override
  Future<List<BookSource>> getAll() async =>
      List<BookSource>.unmodifiable(_sources.values);

  @override
  Future<void> save(BookSource source) => _serialized(() async {
    _validateOrThrow(source);
    final next = LinkedHashMap<String, BookSource>.from(_sources);
    final targetKey = resolveSaveTargetKey(_sources, source);
    final stored = targetKey == source.sourceKey
        ? source
        : source.copyWith(sourceKey: targetKey);
    next[targetKey] = _copy(stored);
    await _commit(next);
  });

  /// 条件保存（CAS）：仅当 [expectedRevision] 等于当前 [revision] 时提交，
  /// 否则抛 [BookSourceRevisionConflictException] 且不修改内存与磁盘。
  Future<void> saveConditional(
    BookSource source, {
    required int expectedRevision,
  }) async {
    await _commitConditional(
      expectedRevision: expectedRevision,
      upserts: <BookSource>[source],
      // 保持旧行为：saveConditional 无论内容是否相同都写盘并使 revision+1。
      forceWrite: true,
    );
  }

  /// 条件批量提交（CAS）：仅当 [expectedRevision] 等于当前 [revision] 时原子提交。
  ///
  /// - expectedRevision 不符 → 抛 [BookSourceRevisionConflictException]，不写盘、不部分应用；
  /// - upsert 以 `source.sourceKey` 为键；[deleteUrls] 项按仓库键（sourceKey；
  ///   URL 主条目的键即 bookSourceUrl）精确匹配，不做同 url 回退；
  /// - upsert 键与待删键有交集 → 抛 [ArgumentError]，不写盘；
  /// - 任一 upsert 校验失败 → 抛 [BookSourceValidationException]，不写盘；
  /// - 应用顺序：先删（仅移除存在的条目）、再 upsert（同 sourceKey 替换/追加）；
  /// - 仅当实际有变化时写盘一次并使 revision+1；无变化 → changed=false、不写盘；
  /// - 写盘成功后才提交内存并返回新 revision；写盘失败上抛，内存与 revision 不变。
  /// - 与 [save] / [saveConditional] / [deleteByUrl] 共用同一串行锁。
  Future<BookSourceCommitResult> commitConditional({
    required int expectedRevision,
    List<BookSource> upserts = const <BookSource>[],
    List<String> deleteUrls = const <String>[],
  }) => _commitConditional(
    expectedRevision: expectedRevision,
    upserts: upserts,
    deleteUrls: deleteUrls,
  );

  /// 不带 revision 条件的批量原子提交（导入预览确认落盘使用）。
  @override
  Future<BookSourceBatchCommitResult> commitBatch({
    List<BookSource> upserts = const <BookSource>[],
    List<String> deleteUrls = const <String>[],
  }) async {
    final result = await _commitConditional(
      expectedRevision: null,
      upserts: upserts,
      deleteUrls: deleteUrls,
    );
    return BookSourceBatchCommitResult(
      upserted: result.upserted,
      removed: result.deleted,
    );
  }

  Future<BookSourceCommitResult> _commitConditional({
    required int? expectedRevision,
    List<BookSource> upserts = const <BookSource>[],
    List<String> deleteUrls = const <String>[],
    bool forceWrite = false,
  }) => _serialized(() async {
    // deleteUrls 项按仓库键（sourceKey）精确匹配，不做同 bookSourceUrl 回退。
    final deleteSet = deleteUrls.toSet();
    final overlap = <String>{
      for (final source in upserts)
        if (deleteSet.contains(source.sourceKey)) source.sourceKey,
    };
    if (overlap.isNotEmpty) {
      throw ArgumentError('upserts 与删除目标的 sourceKey 不能相交：${overlap.join('、')}');
    }
    for (final source in upserts) {
      _validateOrThrow(source);
    }
    if (expectedRevision != null && expectedRevision != _revision) {
      throw BookSourceRevisionConflictException(
        expectedRevision: expectedRevision,
        actualRevision: _revision,
      );
    }

    // 同批次重复 sourceKey 后者生效（保持首次出现顺序）。
    final upsertFinal = <String, BookSource>{};
    for (final source in upserts) {
      upsertFinal[source.sourceKey] = source;
    }

    final next = LinkedHashMap<String, BookSource>.from(_sources);
    var deleted = 0;
    for (final key in deleteSet) {
      if (next.remove(key) != null) deleted++;
    }
    var upserted = 0;
    var changed = deleted > 0;
    for (final entry in upsertFinal.entries) {
      final existing = next[entry.key];
      // 内容一致判定按 JSON 值树直接比较（键顺序不敏感），避免对每条 upsert
      // 重复 jsonEncode 两段文本再比字符串；语义见 [_jsonContentEquals]。
      final differs =
          existing == null ||
          !_jsonContentEquals(
            existing.toInternalJson(),
            entry.value.toInternalJson(),
          );
      if (differs) {
        upserted++;
        changed = true;
        // 仅在确实写入时复制入参，隔离调用方后续对传入对象的修改。
        next[entry.key] = _copy(entry.value);
      }
    }

    if (!changed && !forceWrite) {
      return BookSourceCommitResult(
        revision: _revision,
        upserted: 0,
        deleted: 0,
        changed: false,
        recoveredFromBackup: recoveredFromBackup,
      );
    }
    final nextRevision = _revision + 1;
    await _store.write(
      _envelope(next, nextRevision),
      isValid: _isEnvelopeReadable,
    );
    _sources
      ..clear()
      ..addAll(next);
    _revision = nextRevision;
    return BookSourceCommitResult(
      revision: nextRevision,
      upserted: upserted,
      deleted: deleted,
      changed: true,
      recoveredFromBackup: recoveredFromBackup,
    );
  });

  @override
  Future<bool> deleteByUrl(String bookSourceUrl) => _serialized(() async {
    final key = resolveSourceSelectorKey(_sources.values, bookSourceUrl);
    if (key == null) return false;
    final next = LinkedHashMap<String, BookSource>.from(_sources)..remove(key);
    await _commit(next);
    return true;
  });

  @override
  Future<bool> deleteBySourceKey(String sourceKey) => _serialized(() async {
    if (!_sources.containsKey(sourceKey)) return false;
    final next = LinkedHashMap<String, BookSource>.from(_sources)
      ..remove(sourceKey);
    await _commit(next);
    return true;
  });

  /// 条件删除（CAS）：revision 不符抛 [BookSourceConflictException]；
  /// 选择器（先 sourceKey 后首个同 url）不存在时返回 false 且不写盘、不递增 revision。
  Future<bool> deleteByUrlConditional(
    String bookSourceUrl, {
    required int expectedRevision,
  }) => _serialized(() async {
    _checkRevision(expectedRevision);
    final key = resolveSourceSelectorKey(_sources.values, bookSourceUrl);
    if (key == null) return false;
    final next = LinkedHashMap<String, BookSource>.from(_sources)..remove(key);
    await _commit(next);
    return true;
  });

  /// 按 sourceKey 精确条件删除（CAS）。
  Future<bool> deleteBySourceKeyConditional(
    String sourceKey, {
    required int expectedRevision,
  }) => _serialized(() async {
    _checkRevision(expectedRevision);
    if (!_sources.containsKey(sourceKey)) return false;
    final next = LinkedHashMap<String, BookSource>.from(_sources)
      ..remove(sourceKey);
    await _commit(next);
    return true;
  });

  @override
  Future<ImportResult> importJson(String jsonText) async {
    // 顶层结构/JSON 语法错误直接抛出 BookSourceFormatException。
    final rawItems = BookSourceCodec.decodeRawList(jsonText);
    return _serialized(() async {
      final next = LinkedHashMap<String, BookSource>.from(_sources);
      final imported = <BookSource>[];
      final failures = <ImportFailure>[];
      // 本批次已成功导入条目的（地址, 去空白名称）→ 首次成功导入下标。
      // 「同址同名解析出相同 sourceKey」在本批内等价于同名对重复（每个
      // sourceKey 唯一对应一个同名对），因此用同名对 O(1) 判定重复。
      final seenPairs = <(String, String), int>{};
      // 索引只建一次：每条只做常数次哈希查找与登记，整体线性（旧实现在循环内
      // 逐条重建索引，是 O(N²)）。
      final keyIndex = ImportedSourceKeyIndex(next.values);
      // 空/空白地址条目没有可判重的地址（不进 seenPairs），但仍需非空且唯一的
      // sourceKey；单独维护已占用键集合，走与导入预览一致的 digest 键分配。
      final occupiedKeys = <String>{
        for (final source in next.values) source.sourceKey,
      };

      for (var i = 0; i < rawItems.length; i++) {
        final raw = rawItems[i];
        if (raw is! Map) {
          failures.add(
            ImportFailure(
              index: i,
              issues: <ValidationIssue>[
                ValidationIssue(
                  field: 'bookSource',
                  message: '书源必须是 JSON 对象，实际为 ${describeJsonType(raw)}',
                ),
              ],
            ),
          );
          continue;
        }

        final json = Map<String, dynamic>.from(raw);
        final rawUrl = json['bookSourceUrl'];
        final urlKey = rawUrl is String && rawUrl.isNotEmpty ? rawUrl : null;
        final rawName = json['bookSourceName'];
        final name = rawName is String ? rawName : '';

        final pair = urlKey == null ? null : (urlKey, name.trim());
        // 重复判定保持在校验之前（与旧实现逐条重算索引时的失败原因口径一致）。
        // 未通过校验的条目不会调用 resolve，避免为最终不入库的条目分配并占用
        // 新键而影响后续条目的键分配。
        final firstIndex = pair == null ? null : seenPairs[pair];
        if (firstIndex != null) {
          failures.add(
            ImportFailure(
              index: i,
              bookSourceUrl: urlKey,
              issues: <ValidationIssue>[
                ValidationIssue(
                  field: 'bookSourceUrl',
                  message:
                      'bookSourceUrl 重复（与本批次第 ${firstIndex + 1} 项相同：$urlKey）',
                ),
              ],
            ),
          );
          continue;
        }

        // 先校验再解析 sourceKey：未通过校验的条目不会占用索引里的键，结果与
        // 「每轮按仓库状态重建索引」的逐条口径一致。
        final validation = _validator.validateJson(json);
        if (!validation.isValid) {
          failures.add(
            ImportFailure(
              index: i,
              bookSourceUrl: urlKey,
              issues: validation.errors,
            ),
          );
          continue;
        }

        final String candidateKey;
        if (urlKey != null) {
          candidateKey = keyIndex.resolve(canonicalUrl: urlKey, name: name);
          occupiedKeys.add(candidateKey);
        } else {
          // 空/空白 bookSourceUrl 时 sourceKey 会退化为 ''（多条互相覆盖），
          // 用 digest 键机制分配非空且唯一的本地键（与导入预览一致）。
          candidateKey = BookSource.allocateSourceKeyInto(
            '',
            name,
            occupiedKeys,
          );
        }

        final parsed = BookSource.fromJson(json);
        final source = candidateKey == parsed.sourceKey
            ? parsed
            : parsed.copyWith(sourceKey: candidateKey);
        next[source.sourceKey] = source;
        keyIndex.register(source);
        // 返回给调用方的是副本，避免其修改影响仓库内部状态。
        imported.add(_copy(source));
        if (pair != null) seenPairs[pair] = i;
      }

      // 只有实际导入条目时才落盘并递增 revision（全失败/空数组不写盘）。
      if (imported.isNotEmpty) {
        await _commit(next);
      }
      return ImportResult(imported: imported, failures: failures);
    });
  }

  @override
  Future<String> exportJson({
    Iterable<String>? urls,
    Iterable<String>? sourceKeys,
    bool pretty = true,
  }) async {
    final Iterable<BookSource> selected;
    if (sourceKeys != null) {
      selected = <BookSource>[
        for (final key in sourceKeys)
          if (_sources[key] case final BookSource source) source,
      ];
    } else if (urls == null) {
      selected = List<BookSource>.unmodifiable(_sources.values);
    } else {
      selected = <BookSource>[
        for (final url in urls)
          if (resolveSourceSelectorKey(_sources.values, url)
              case final String key)
            _sources[key]!,
      ];
    }
    return BookSourceCodec.encodeMany(selected, pretty: pretty);
  }

  @override
  Future<ValidationResult> validate(BookSource source) async =>
      _validator.validate(source);

  /// 深拷贝（尤其 `extra` 与规则 `extra` 内嵌套 Map/List），隔离调用方与仓库
  /// 内存态。
  ///
  /// 旧实现是 `jsonEncode + jsonDecode + fromInternalJson` 往返：批量提交时每条
  /// 都要把整条书源编码成 JSON 文本再解析回来。这里直接在已构建的 JSON 值树上
  /// 递归复制（不生成/解析文本），字段归一化与未知字段保留结果与旧往返一致。
  static BookSource _copy(BookSource source) =>
      BookSource.fromInternalJson(_copyJsonMap(source.toInternalJson()));

  static Map<String, dynamic> _copyJsonMap(Map<String, dynamic> source) {
    final copy = <String, dynamic>{};
    for (final entry in source.entries) {
      copy[entry.key] = _copyJsonValue(entry.value);
    }
    return copy;
  }

  static Object? _copyJsonValue(Object? value) {
    if (value is Map) {
      final copy = <String, dynamic>{};
      for (final entry in value.entries) {
        final key = entry.key;
        copy[key is String ? key : '$key'] = _copyJsonValue(entry.value);
      }
      return copy;
    }
    if (value is List) {
      return <Object?>[for (final item in value) _copyJsonValue(item)];
    }
    return value;
  }

  /// 比较两份 JSON 值树的内容是否一致：Map 键顺序不敏感、List 顺序敏感；
  /// 数值区分 int 与 double（与 `jsonEncode` 文本比较的差异口径一致）。
  static bool _jsonContentEquals(Object? a, Object? b) {
    if (identical(a, b)) return true;
    if (a is Map && b is Map) {
      if (a.length != b.length) return false;
      for (final entry in a.entries) {
        if (!b.containsKey(entry.key)) return false;
        if (!_jsonContentEquals(entry.value, b[entry.key])) return false;
      }
      return true;
    }
    if (a is List && b is List) {
      if (a.length != b.length) return false;
      for (var i = 0; i < a.length; i++) {
        if (!_jsonContentEquals(a[i], b[i])) return false;
      }
      return true;
    }
    if (a is num && b is num) {
      return a.runtimeType == b.runtimeType && a == b;
    }
    return a == b;
  }

  void _validateOrThrow(BookSource source) {
    final result = _validator.validate(source);
    if (!result.isValid) {
      throw BookSourceValidationException(result.errors);
    }
  }

  void _checkRevision(int expectedRevision) {
    if (expectedRevision != _revision) {
      throw BookSourceConflictException(
        expectedRevision: expectedRevision,
        actualRevision: _revision,
      );
    }
  }

  Map<String, Object?> _envelope(
    Map<String, BookSource> sources,
    int revision,
  ) => <String, Object?>{
    'schemaVersion': schemaVersion,
    'revision': revision,
    'sources': <Object?>[for (final s in sources.values) s.toInternalJson()],
  };

  /// 先写盘成功，再提交内存状态与 revision。
  Future<void> _commit(Map<String, BookSource> nextSources) async {
    final nextRevision = _revision + 1;
    await _store.write(
      _envelope(nextSources, nextRevision),
      isValid: _isEnvelopeReadable,
    );
    _sources
      ..clear()
      ..addAll(nextSources);
    _revision = nextRevision;
  }

  Future<T> _serialized<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _serial = _serial.then((_) async {
      try {
        completer.complete(await action());
      } catch (error, stack) {
        completer.completeError(error, stack);
      }
    });
    return completer.future;
  }
}

class _ParsedBookSourceEnvelope {
  const _ParsedBookSourceEnvelope(this.sources, this.revision);

  final Map<String, BookSource> sources;
  final int revision;
}
