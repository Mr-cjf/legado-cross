import 'dart:convert';

import '../codec/book_source_codec.dart';
import '../contracts/book_source_repository.dart';
import '../contracts/book_source_validator.dart';
import '../json_reader.dart';
import '../models/book_source.dart';
import 'default_book_source_validator.dart';
import 'source_key_policy.dart';

/// 内存书源仓库（占位/测试实现，接口稳定，可替换为本地持久化实现）。
///
/// 内部以 [BookSource.sourceKey] 为键：旧数据/唯一 url 条目的键为
/// `bookSourceUrl`，同址异名条目使用 [BookSource.allocateSourceKey] 分配的键。
class InMemoryBookSourceRepository
    implements
        BookSourceRepository,
        BookSourceMultiSourceRepository,
        BookSourceBatchRepository {
  InMemoryBookSourceRepository({
    BookSourceValidator? validator,
    Iterable<BookSource> initialSources = const <BookSource>[],
  }) : _validator = validator ?? const DefaultBookSourceValidator() {
    for (final source in initialSources) {
      _sources[source.sourceKey] = source;
    }
  }

  final BookSourceValidator _validator;
  final Map<String, BookSource> _sources = <String, BookSource>{};

  @override
  Future<BookSource?> getByUrl(String bookSourceUrl) async {
    final key = resolveSourceSelectorKey(_sources.values, bookSourceUrl);
    return key == null ? null : _sources[key];
  }

  @override
  Future<BookSource?> getBySourceKey(String sourceKey) async =>
      _sources[sourceKey];

  @override
  Future<List<BookSource>> getAll() async =>
      List<BookSource>.unmodifiable(_sources.values);

  @override
  Future<void> save(BookSource source) async {
    final result = _validator.validate(source);
    if (!result.isValid) {
      throw BookSourceValidationException(result.errors);
    }
    final targetKey = resolveSaveTargetKey(_sources, source);
    _sources[targetKey] = targetKey == source.sourceKey
        ? source
        : source.copyWith(sourceKey: targetKey);
  }

  @override
  Future<bool> deleteByUrl(String bookSourceUrl) async {
    final key = resolveSourceSelectorKey(_sources.values, bookSourceUrl);
    if (key == null) return false;
    return _sources.remove(key) != null;
  }

  @override
  Future<bool> deleteBySourceKey(String sourceKey) async =>
      _sources.remove(sourceKey) != null;

  @override
  Future<ImportResult> importJson(String jsonText) async {
    // 顶层结构/JSON 语法错误直接抛出 BookSourceFormatException。
    final rawItems = BookSourceCodec.decodeRawList(jsonText);
    final imported = <BookSource>[];
    final failures = <ImportFailure>[];
    final seenKeys = <String, int>{};
    // 空/空白地址条目没有可判重的地址（不进 seenKeys），但仍需非空且唯一的
    // sourceKey；单独维护已占用键集合，走与导入预览一致的 digest 键分配。
    final occupiedKeys = <String>{
      for (final source in _sources.values) source.sourceKey,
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

      String? candidateKey;
      if (urlKey != null) {
        candidateKey = resolveImportedSourceKey(
          canonicalUrl: urlKey,
          name: name,
          existingSources: _sources.values,
        );
        final firstIndex = seenKeys[candidateKey];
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
      }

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

      final parsed = BookSource.fromJson(json);
      final sourceKey = candidateKey ??
          // 空/空白 bookSourceUrl 时 sourceKey 会退化为 ''（多条互相覆盖），
          // 用 digest 键机制分配非空且唯一的本地键（与导入预览一致）。
          BookSource.allocateSourceKeyInto('', name, occupiedKeys);
      final source = sourceKey == parsed.sourceKey
          ? parsed
          : parsed.copyWith(sourceKey: sourceKey);
      _sources[source.sourceKey] = source;
      occupiedKeys.add(source.sourceKey);
      imported.add(source);
      if (candidateKey != null) seenKeys[candidateKey] = i;
    }

    return ImportResult(imported: imported, failures: failures);
  }

  @override
  Future<BookSourceBatchCommitResult> commitBatch({
    List<BookSource> upserts = const <BookSource>[],
    List<String> deleteUrls = const <String>[],
  }) async {
    // deleteUrls 项按仓库键（sourceKey）精确匹配，不做同 bookSourceUrl 回退。
    final deleteKeys = deleteUrls.toSet();
    final overlap = <String>{
      for (final source in upserts)
        if (deleteKeys.contains(source.sourceKey)) source.sourceKey,
    };
    if (overlap.isNotEmpty) {
      throw ArgumentError('upserts 与删除目标的 sourceKey 不能相交：${overlap.join('、')}');
    }
    for (final source in upserts) {
      final result = _validator.validate(source);
      if (!result.isValid) {
        throw BookSourceValidationException(result.errors);
      }
    }

    final upsertFinal = <String, BookSource>{};
    for (final source in upserts) {
      upsertFinal[source.sourceKey] = source;
    }
    var removed = 0;
    for (final key in deleteKeys) {
      if (_sources.remove(key) != null) removed++;
    }
    var upserted = 0;
    for (final entry in upsertFinal.entries) {
      final existing = _sources[entry.key];
      final differs =
          existing == null ||
          jsonEncode(existing.toInternalJson()) !=
              jsonEncode(entry.value.toInternalJson());
      if (differs) upserted++;
      _sources[entry.key] = entry.value;
    }
    return BookSourceBatchCommitResult(upserted: upserted, removed: removed);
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
      selected = _sources.values;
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
}
