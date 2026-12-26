import 'dart:convert';

import '../codec/book_source_codec.dart';
import '../contracts/book_source_repository.dart';
import '../contracts/book_source_validator.dart';
import '../json_reader.dart';
import '../models/book_source.dart';
import 'default_book_source_validator.dart';

/// 内存书源仓库（占位/测试实现，接口稳定，可替换为本地持久化实现）。
class InMemoryBookSourceRepository
    implements BookSourceRepository, BookSourceBatchRepository {
  InMemoryBookSourceRepository({
    BookSourceValidator? validator,
    Iterable<BookSource> initialSources = const <BookSource>[],
  }) : _validator = validator ?? const DefaultBookSourceValidator() {
    for (final source in initialSources) {
      _sources[source.bookSourceUrl] = source;
    }
  }

  final BookSourceValidator _validator;
  final Map<String, BookSource> _sources = <String, BookSource>{};

  @override
  Future<BookSource?> getByUrl(String bookSourceUrl) async =>
      _sources[bookSourceUrl];

  @override
  Future<List<BookSource>> getAll() async =>
      List<BookSource>.unmodifiable(_sources.values);

  @override
  Future<void> save(BookSource source) async {
    final result = _validator.validate(source);
    if (!result.isValid) {
      throw BookSourceValidationException(result.errors);
    }
    _sources[source.bookSourceUrl] = source;
  }

  @override
  Future<bool> deleteByUrl(String bookSourceUrl) async =>
      _sources.remove(bookSourceUrl) != null;

  @override
  Future<ImportResult> importJson(String jsonText) async {
    // 顶层结构/JSON 语法错误直接抛出 BookSourceFormatException。
    final rawItems = BookSourceCodec.decodeRawList(jsonText);
    final imported = <BookSource>[];
    final failures = <ImportFailure>[];
    final seenUrls = <String, int>{};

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

      final firstIndex = urlKey == null ? null : seenUrls[urlKey];
      if (firstIndex != null) {
        failures.add(
          ImportFailure(
            index: i,
            bookSourceUrl: urlKey,
            issues: <ValidationIssue>[
              ValidationIssue(
                field: 'bookSourceUrl',
                message: 'bookSourceUrl 重复（与本批次第 ${firstIndex + 1} 项相同：$urlKey）',
              ),
            ],
          ),
        );
        continue;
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

      final source = BookSource.fromJson(json);
      _sources[source.bookSourceUrl] = source;
      imported.add(source);
      if (urlKey != null) seenUrls[urlKey] = i;
    }

    return ImportResult(imported: imported, failures: failures);
  }

  @override
  Future<BookSourceBatchCommitResult> commitBatch({
    List<BookSource> upserts = const <BookSource>[],
    List<String> deleteUrls = const <String>[],
  }) async {
    final deleteSet = deleteUrls.toSet();
    final overlap = <String>{
      for (final source in upserts)
        if (deleteSet.contains(source.bookSourceUrl)) source.bookSourceUrl,
    };
    if (overlap.isNotEmpty) {
      throw ArgumentError('upserts 与 deleteUrls 的 URL 不能相交：${overlap.join('、')}');
    }
    for (final source in upserts) {
      final result = _validator.validate(source);
      if (!result.isValid) {
        throw BookSourceValidationException(result.errors);
      }
    }

    final upsertFinal = <String, BookSource>{};
    for (final source in upserts) {
      upsertFinal[source.bookSourceUrl] = source;
    }
    var removed = 0;
    for (final url in deleteUrls) {
      if (_sources.remove(url) != null) removed++;
    }
    var upserted = 0;
    for (final entry in upsertFinal.entries) {
      final existing = _sources[entry.key];
      final differs =
          existing == null ||
          jsonEncode(existing.toJson()) != jsonEncode(entry.value.toJson());
      if (differs) upserted++;
      _sources[entry.key] = entry.value;
    }
    return BookSourceBatchCommitResult(upserted: upserted, removed: removed);
  }

  @override
  Future<String> exportJson({
    Iterable<String>? urls,
    bool pretty = true,
  }) async {
    final Iterable<BookSource> selected;
    if (urls == null) {
      selected = _sources.values;
    } else {
      selected = <BookSource>[
        for (final url in urls)
          if (_sources[url] case final BookSource source) source,
      ];
    }
    return BookSourceCodec.encodeMany(selected, pretty: pretty);
  }

  @override
  Future<ValidationResult> validate(BookSource source) async =>
      _validator.validate(source);
}
