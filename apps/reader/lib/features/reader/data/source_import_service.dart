/// 书源导入与关键词搜索的界面层封装：把 core 的 repository / parser
/// 调用与异常转换成友好的中文提示。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

import '../../../core/legado_core.dart';
import '../../../core/models/static_source.dart';
import 'reader_models.dart';
import 'source_file_picker.dart';
import 'source_import_preview.dart';

export 'source_import_preview.dart';

/// 导入书源或搜索时面向界面的错误。
class SourceImportException implements Exception {
  const SourceImportException(
    this.message, {
    this.detail,
    this.canRetry = true,
    this.importedCount = 0,
  });

  final String message;

  /// 技术细节（原始错误信息），展示在「详情」里。
  final String? detail;

  /// 是否值得重试（网络类错误为 true，格式错误为 false）。
  final bool canRetry;

  /// 失败前已成功导入的书源数量（部分导入场景）。
  final int importedCount;

  @override
  String toString() =>
      'SourceImportException: $message${detail == null ? '' : ' ($detail)'}';
}

/// 一次书源导入的结果（全部成功或部分成功）。
class SourceImportOutcome {
  const SourceImportOutcome({
    required this.importedCount,
    required this.totalCount,
    this.failedCount = 0,
    this.addedCount = 0,
    this.updatedCount = 0,
    this.skippedCount = 0,
    this.messages = const <String>[],
  });

  /// 实际成功写入（新增或更新）的书源数量。
  final int importedCount;
  final int totalCount;
  final int failedCount;

  /// 实际成功新增的书源数量。
  final int addedCount;

  /// 实际成功更新的书源数量。
  final int updatedCount;

  /// 未勾选或内容无变化而未写入的可选书源数量。
  final int skippedCount;

  /// 失败条目的中文说明（最多 3 条）。
  final List<String> messages;

  bool get hasFailures => failedCount > 0;

  /// 给用户看的结果说明。
  String get summary {
    // 预览确认后的结果按实际新增、更新、失败与跳过回报。
    if (addedCount != 0 || updatedCount != 0 || skippedCount != 0) {
      if (updatedCount == 0 && skippedCount == 0) {
        if (!hasFailures) {
          return '成功导入 $addedCount 个书源。';
        }
        if (addedCount == 0) {
          return '没有导入任何书源，共 $failedCount 个书源未通过校验。';
        }
        return '成功导入 $addedCount 个书源，另有 $failedCount 个未通过校验。';
      }
      final parts = <String>[
        if (addedCount > 0) '成功新增 $addedCount 个',
        if (updatedCount > 0) '成功更新 $updatedCount 个',
        if (failedCount > 0) '失败 $failedCount 个',
        if (skippedCount > 0) '跳过 $skippedCount 个',
      ];
      if (parts.isEmpty) return '没有写入任何书源。';
      return '${parts.join('，')}。';
    }
    // 传统导入入口（不生成预览）沿用原有摘要。
    if (!hasFailures) {
      return '成功导入 $importedCount 个书源。';
    }
    if (importedCount == 0) {
      return '没有导入任何书源，共 $failedCount 个书源未通过校验。';
    }
    return '成功导入 $importedCount 个书源，另有 $failedCount 个未通过校验。';
  }
}

/// 搜索关键词错误（不经过网络层，关键词本身不合法）。
class SourceSearchException implements Exception {
  const SourceSearchException(this.message);

  final String message;

  @override
  String toString() => 'SourceSearchException: $message';
}

class SourceImportService {
  SourceImportService(
    this.services, {
    this.maxImportBytes = 2 * 1024 * 1024,
    this.maxFileImportBytes = defaultMaxFileImportBytes,
    this.pickFile,
    this.cacheDirectoryProvider,
  });

  /// 从本地文件导入书源时的默认字节上限（16 MiB）。
  static const int defaultMaxFileImportBytes = 16 * 1024 * 1024;

  final AppServices services;

  /// 单个书源 JSON 文本的体积上限，防止误粘贴超大内容。
  /// 仅用于粘贴/链接输入，不影响本地文件导入。
  final int maxImportBytes;

  /// 本地书源文件的字节上限。
  final int maxFileImportBytes;

  /// 可注入的文件选择回调；未注入时使用系统文件选择器。
  final SourceFilePicker? pickFile;

  /// 测试可注入的 Android 应用缓存目录；默认由 `path_provider` 提供。
  final AndroidCacheDirectoryProvider? cacheDirectoryProvider;

  // -------------------------------------------------------------------------
  // 导入
  // -------------------------------------------------------------------------

  /// 让用户从系统选择一个 `.json` 或 `.txt` 书源文件并导入。
  ///
  /// - 用户取消选择时返回 `null`；
  /// - 成功或部分成功返回 [SourceImportOutcome]，规则与 [importJsonText] 一致；
  /// - 失败抛出 [SourceImportException]。
  ///
  /// 文件内容只会按书源 JSON 解析，绝不会被当作书源下载地址。
  Future<SourceImportOutcome?> pickAndImportFile() async {
    final PlatformFile? file;
    try {
      file = await (pickFile ?? pickSourceFileFromSystem)();
    } catch (_) {
      throw const SourceImportException(
        '无法打开文件选择器，请确认系统支持选择文件后再试。',
        canRetry: false,
      );
    }
    if (file == null) return null;

    try {
      return await _importPickedFile(file);
    } finally {
      if (pickFile == null) {
        // 仅默认系统选择器在 Android 上会生成应用缓存副本，尽力清理本次副本。
        await cleanupAndroidPickedFileCopy(
          file,
          cacheDirectoryProvider: cacheDirectoryProvider,
        );
      }
    }
  }

  Future<SourceImportOutcome> _importPickedFile(PlatformFile file) async {
    if (!_isSupportedSourceFileName(file.name)) {
      throw const SourceImportException(
        '只支持导入 .json 或 .txt 格式的书源文件。',
        canRetry: false,
      );
    }

    final bytes = await _readSourceFileBytes(file);
    if (bytes.isEmpty) {
      throw const SourceImportException(
        '文件内容为空，请选择包含书源 JSON 的文件。',
        canRetry: false,
      );
    }

    final String decoded;
    try {
      decoded = utf8.decode(bytes);
    } on FormatException {
      throw const SourceImportException(
        '文件编码无法识别，请使用 UTF-8 编码的 JSON 或 TXT 文件。',
        canRetry: false,
      );
    }
    final text = decoded.startsWith('\uFEFF') ? decoded.substring(1) : decoded;
    if (text.trim().isEmpty) {
      throw const SourceImportException(
        '文件内容为空，请选择包含书源 JSON 的文件。',
        canRetry: false,
      );
    }
    try {
      return await _importJsonText(
        text,
        maxBytes: maxFileImportBytes,
        genericValidationFailure: true,
      );
    } on SourceImportException catch (error) {
      // 文件导入不透传底层解析器/仓库的原始错误细节，避免回显路径或源文本。
      throw SourceImportException(
        error.message,
        canRetry: error.canRetry,
        importedCount: error.importedCount,
      );
    }
  }

  /// 平台选择器可能只按 MIME 过滤，这里按文件名再次限制为 `.json` / `.txt`
  /// （忽略大小写）。文件名为空表示不可用，交给内容校验兜底。
  static bool _isSupportedSourceFileName(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return true;
    final dot = trimmed.lastIndexOf('.');
    if (dot <= 0 || dot == trimmed.length - 1) return false;
    final extension = trimmed.substring(dot + 1).toLowerCase();
    return extension == 'json' || extension == 'txt';
  }

  /// 按流读取文件字节，超过 [maxFileImportBytes] 时立即中断。
  Future<Uint8List> _readSourceFileBytes(PlatformFile file) async {
    final int? knownLength;
    try {
      knownLength = file.lengthSync();
    } catch (_) {
      throw _readFailedError;
    }
    if (knownLength != null && knownLength > maxFileImportBytes) {
      throw _fileTooLargeError();
    }

    final builder = BytesBuilder(copy: false);
    var total = 0;
    var exceeded = false;
    try {
      await for (final chunk in file.readAsByteStream()) {
        total += chunk.length;
        if (total > maxFileImportBytes) {
          exceeded = true;
          break;
        }
        builder.add(chunk);
      }
    } catch (_) {
      throw _readFailedError;
    }
    if (exceeded) throw _fileTooLargeError();
    return builder.takeBytes();
  }

  SourceImportException _fileTooLargeError() => SourceImportException(
    '文件过大，书源文件请控制在 ${_formatBytes(maxFileImportBytes)} 以内。',
    canRetry: false,
  );

  static const SourceImportException _readFailedError = SourceImportException(
    '读取文件失败，请确认文件可以访问后再试。',
    canRetry: false,
  );

  /// 导入书源：输入可以是书源 JSON 文本，也可以是 `http(s)://` 开头的书源地址。
  Future<SourceImportOutcome> importFromInput(String raw) async {
    final input = raw.trim();
    if (input.isEmpty) {
      throw const SourceImportException('请输入书源 JSON 文本或书源地址。', canRetry: false);
    }

    String jsonText;
    if (_looksLikeUrl(input)) {
      jsonText = await downloadSourceJson(input);
    } else {
      jsonText = input;
    }
    return importJsonText(jsonText);
  }

  /// 从书源地址下载 JSON 文本。
  Future<String> downloadSourceJson(String url) async {
    final SourceResponse response;
    try {
      response = await services.httpClient.send(SourceRequest(url: url));
    } catch (error) {
      throw SourceImportException(
        '下载书源失败：无法连接服务器，请检查地址与网络。',
        detail: error.toString(),
      );
    }
    final status = response.statusCode;
    if (status == 404) {
      throw SourceImportException(
        '下载书源失败：服务器返回 404，地址可能已经失效。',
        detail: 'GET $url -> 404',
        canRetry: false,
      );
    }
    if (!response.isSuccess) {
      throw SourceImportException(
        '下载书源失败：服务器返回 HTTP $status。',
        detail: 'GET $url -> $status',
      );
    }
    if (response.body.trim().isEmpty) {
      throw const SourceImportException('下载书源失败：返回内容为空。');
    }
    return response.body;
  }

  /// 导入 JSON 文本。支持单个书源对象或书源数组。
  Future<SourceImportOutcome> importJsonText(String jsonText) {
    return _importJsonText(jsonText, maxBytes: maxImportBytes);
  }

  // -------------------------------------------------------------------------
  // 导入预览 / 确认（不写盘 → 确认后原子落盘）
  // -------------------------------------------------------------------------

  /// 让用户从系统选择一个 `.json` 或 `.txt` 书源文件并生成导入预览。
  ///
  /// - 用户取消选择时返回 `null`；
  /// - 只读取与校验，不写入仓库；
  /// - 文件校验规则与 [pickAndImportFile] 一致，失败抛出 [SourceImportException]。
  Future<SourceImportPreview?> previewFromFile() async {
    final PlatformFile? file;
    try {
      file = await (pickFile ?? pickSourceFileFromSystem)();
    } catch (_) {
      throw const SourceImportException(
        '无法打开文件选择器，请确认系统支持选择文件后再试。',
        canRetry: false,
      );
    }
    if (file == null) return null;
    try {
      return await _previewPickedFile(file);
    } finally {
      if (pickFile == null) {
        await cleanupAndroidPickedFileCopy(
          file,
          cacheDirectoryProvider: cacheDirectoryProvider,
        );
      }
    }
  }

  Future<SourceImportPreview> _previewPickedFile(PlatformFile file) async {
    if (!_isSupportedSourceFileName(file.name)) {
      throw const SourceImportException(
        '只支持导入 .json 或 .txt 格式的书源文件。',
        canRetry: false,
      );
    }
    final bytes = await _readSourceFileBytes(file);
    if (bytes.isEmpty) {
      throw const SourceImportException(
        '文件内容为空，请选择包含书源 JSON 的文件。',
        canRetry: false,
      );
    }
    final String decoded;
    try {
      decoded = utf8.decode(bytes);
    } on FormatException {
      throw const SourceImportException(
        '文件编码无法识别，请使用 UTF-8 编码的 JSON 或 TXT 文件。',
        canRetry: false,
      );
    }
    final text = decoded.startsWith('\uFEFF') ? decoded.substring(1) : decoded;
    if (text.trim().isEmpty) {
      throw const SourceImportException(
        '文件内容为空，请选择包含书源 JSON 的文件。',
        canRetry: false,
      );
    }
    try {
      return await _previewJsonText(text, maxBytes: maxFileImportBytes);
    } on SourceImportException catch (error) {
      // 与文件导入一致：不透传底层解析器的原始错误细节。
      throw SourceImportException(error.message, canRetry: error.canRetry);
    }
  }

  /// 解析输入（书源 JSON 文本或 `http(s)://` 书源地址）并生成导入预览；
  /// 不写入仓库。
  Future<SourceImportPreview> previewFromInput(String raw) async {
    final input = raw.trim();
    if (input.isEmpty) {
      throw const SourceImportException('请输入书源 JSON 文本或书源地址。', canRetry: false);
    }
    final jsonText = _looksLikeUrl(input)
        ? await downloadSourceJson(input)
        : input;
    return previewJsonText(jsonText);
  }

  /// 解析书源 JSON 文本并生成导入预览（新增/可更新/已存在/冲突/无效）；
  /// 不写入仓库。
  Future<SourceImportPreview> previewJsonText(String jsonText) =>
      _previewJsonText(jsonText, maxBytes: maxImportBytes);

  Future<SourceImportPreview> _previewJsonText(
    String jsonText, {
    required int maxBytes,
  }) async {
    final text = jsonText.trim();
    if (text.isEmpty) {
      throw const SourceImportException('书源内容为空。', canRetry: false);
    }
    if (text.length > maxBytes) {
      throw SourceImportException(
        '书源内容过大（${_formatBytes(text.length)}），单个文件请控制在 ${_formatBytes(maxBytes)} 以内。',
        canRetry: false,
      );
    }

    final List<Object?> rawItems;
    try {
      rawItems = BookSourceCodec.decodeRawList(text);
    } on BookSourceFormatException catch (error) {
      throw SourceImportException(
        '书源格式不正确：不是合法的书源 JSON。',
        detail: error.toString(),
        canRetry: false,
      );
    } catch (error) {
      throw SourceImportException(
        '导入书源失败：解析书源时出现异常。',
        detail: error.toString(),
      );
    }
    if (rawItems.isEmpty) {
      throw const SourceImportException('没有在内容中找到任何书源。', canRetry: false);
    }

    final List<BookSource> existingSources;
    try {
      existingSources = await services.repository.getAll();
    } catch (error) {
      throw SourceImportException(
        '导入书源失败：读取现有书源时出现异常。',
        detail: error.toString(),
      );
    }
    final existingByUrl = <String, BookSource>{};
    for (final source in existingSources) {
      String key;
      try {
        key = canonicalSourceUrl(source.bookSourceUrl);
      } on FormatException {
        key = source.bookSourceUrl.trim();
      }
      existingByUrl.putIfAbsent(key, () => source);
    }

    final validator = services.validator;
    final seenUrls = <String, int>{};
    final items = <SourceImportPreviewItem>[];
    for (var i = 0; i < rawItems.length; i++) {
      final raw = rawItems[i];
      if (raw is! Map) {
        items.add(
          SourceImportPreviewItem(
            index: i,
            status: SourceImportPreviewStatus.invalid,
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
      final rawUrlValue = json['bookSourceUrl'];
      final rawUrl = rawUrlValue is String ? rawUrlValue.trim() : null;

      final validation = validator.validateJson(json);
      if (!validation.isValid) {
        items.add(
          SourceImportPreviewItem(
            index: i,
            status: SourceImportPreviewStatus.invalid,
            rawUrl: rawUrl,
            issues: <ValidationIssue>[
              for (final issue in validation.errors)
                _sanitizePreviewIssue(issue),
            ],
          ),
        );
        continue;
      }

      final String canonical;
      try {
        canonical = canonicalSourceUrl(rawUrlValue as String);
      } on FormatException catch (error) {
        items.add(
          SourceImportPreviewItem(
            index: i,
            status: SourceImportPreviewStatus.invalid,
            rawUrl: rawUrl,
            issues: <ValidationIssue>[
              ValidationIssue(field: 'bookSourceUrl', message: error.message),
            ],
          ),
        );
        continue;
      }

      final firstIndex = seenUrls[canonical];
      if (firstIndex != null) {
        items.add(
          SourceImportPreviewItem(
            index: i,
            status: SourceImportPreviewStatus.conflict,
            rawUrl: canonical,
            issues: <ValidationIssue>[
              ValidationIssue(
                field: 'bookSourceUrl',
                message:
                    'bookSourceUrl 重复（与本批次第 ${firstIndex + 1} 项相同：$canonical）',
              ),
            ],
          ),
        );
        continue;
      }
      seenUrls[canonical] = i;

      final parsed = BookSource.fromJson(<String, dynamic>{
        ...json,
        'bookSourceUrl': canonical,
      });
      final existing = existingByUrl[canonical];
      final SourceImportPreviewStatus status;
      if (existing == null) {
        status = SourceImportPreviewStatus.add;
      } else if (parsed.lastUpdateTime > existing.lastUpdateTime) {
        status = SourceImportPreviewStatus.update;
      } else {
        status = SourceImportPreviewStatus.existing;
      }
      items.add(
        SourceImportPreviewItem(
          index: i,
          status: status,
          source: parsed,
          existing: existing,
          rawUrl: rawUrl,
        ),
      );
    }
    return SourceImportPreview(items: items);
  }

  /// 按预览勾选结果一次性原子写入仓库（确认前不写盘）。
  ///
  /// - [selectedIndexes] 为勾选条目的 [SourceImportPreviewItem.index]；
  ///   选中无效/冲突或未知条目抛 [ArgumentError]；未勾选任何条目抛
  ///   [SourceImportException]；
  /// - [preserveLocal] 为 true 时，对已有书源保留本地名称、分组、搜索/发现开关，
  ///   `lastUpdateTime` 取较新值；
  /// - 落盘调用仓库批量原子提交；失败不产生部分写入。
  Future<SourceImportOutcome> confirmPreview(
    SourceImportPreview preview, {
    required Iterable<int> selectedIndexes,
    bool preserveLocal = false,
  }) async {
    final selected = selectedIndexes.toSet();
    final byIndex = <int, SourceImportPreviewItem>{
      for (final item in preview.items) item.index: item,
    };
    for (final index in selected) {
      if (!byIndex.containsKey(index)) {
        throw ArgumentError('所选条目不在预览结果中：第 ${index + 1} 项');
      }
    }
    final upserts = <BookSource>[];
    var selectedAddCount = 0;
    for (final item in preview.items) {
      if (!selected.contains(item.index)) continue;
      if (!item.isSelectable || item.source == null) {
        throw ArgumentError('不能保存无效或冲突的书源：第 ${item.index + 1} 项');
      }
      if (item.existing == null) selectedAddCount += 1;
      upserts.add(_sourceForCommit(item, preserveLocal: preserveLocal));
    }
    if (upserts.isEmpty) {
      throw const SourceImportException('请勾选至少一个需要保存的书源。', canRetry: false);
    }

    final current = services.repository;
    if (current is! BookSourceBatchRepository) {
      throw const SourceImportException(
        '导入书源失败：当前书源仓库不支持批量保存。',
        canRetry: false,
      );
    }
    final batchRepository = current as BookSourceBatchRepository;
    final BookSourceBatchCommitResult result;
    try {
      result = await batchRepository.commitBatch(upserts: upserts);
    } on BookSourceValidationException catch (error) {
      throw SourceImportException(
        '书源校验未通过：${_friendlyIssues(error.issues)}',
        detail: error.message,
        canRetry: false,
      );
    } catch (error) {
      throw SourceImportException(
        '导入书源失败：保存书源时出现异常。',
        detail: error.toString(),
      );
    }

    // 以仓库实际写入数为准，不把勾选数直接当作成功数。
    final rawUpserted = result.upserted;
    final actualUpserted = rawUpserted < 0
        ? 0
        : (rawUpserted > upserts.length ? upserts.length : rawUpserted);
    final addedCount = actualUpserted < selectedAddCount
        ? actualUpserted
        : selectedAddCount;
    final updatedCount = actualUpserted - addedCount;
    final skippedCount = preview.selectableCount - actualUpserted;
    final failures = preview.failures;
    return SourceImportOutcome(
      importedCount: actualUpserted,
      totalCount: actualUpserted + failures.length + skippedCount,
      failedCount: failures.length,
      addedCount: addedCount,
      updatedCount: updatedCount,
      skippedCount: skippedCount,
      messages: <String>[
        for (final failure in failures.take(3))
          '第 ${failure.index + 1} 个：${_friendlyIssues(failure.issues)}',
      ],
    );
  }

  /// 生成要写入仓库的最终书源。
  ///
  /// 只要已有同址书源（[SourceImportPreviewItem.existing] 非空），写入键一律沿用
  /// 仓库中已有的 `bookSourceUrl`，避免既有非规范 URL 因规范化后键不同而重复；
  /// [preserveLocal] 为 true 时再合并本地名称、分组、开关与更新时间。
  static BookSource _sourceForCommit(
    SourceImportPreviewItem item, {
    required bool preserveLocal,
  }) {
    final incoming = item.source!;
    final existing = item.existing;
    if (existing == null) return incoming;
    final json = incoming.toJson();
    json['bookSourceUrl'] = existing.bookSourceUrl;
    if (!preserveLocal) return BookSource.fromJson(json);
    json['lastUpdateTime'] = incoming.lastUpdateTime > existing.lastUpdateTime
        ? incoming.lastUpdateTime
        : existing.lastUpdateTime;
    final existingName = existing.bookSourceName;
    json['bookSourceName'] = existingName.trim().isNotEmpty
        ? existingName
        : incoming.bookSourceName;
    json['bookSourceGroup'] = existing.bookSourceGroup;
    json['enabled'] =
        existing.enabled &&
        sourceHasSearchCapability(existing) &&
        sourceHasSearchCapability(incoming);
    json['enabledExplore'] =
        existing.enabledExplore &&
        sourceHasDiscoverCapability(existing) &&
        sourceHasDiscoverCapability(incoming);
    return BookSource.fromJson(json);
  }

  /// 不把校验信息里的字段原始值展示给用户。
  static ValidationIssue _sanitizePreviewIssue(ValidationIssue issue) {
    if (issue.field == 'bookSourceUrl' &&
        issue.message.startsWith('必须是有效的 http/https URL')) {
      return ValidationIssue(
        field: issue.field,
        message: '必须是有效的 http/https URL（含协议与主机名）',
        severity: issue.severity,
      );
    }
    return issue;
  }

  Future<SourceImportOutcome> _importJsonText(
    String jsonText, {
    required int maxBytes,
    bool genericValidationFailure = false,
  }) async {
    final text = jsonText.trim();
    if (text.isEmpty) {
      throw const SourceImportException('书源内容为空。', canRetry: false);
    }
    if (text.length > maxBytes) {
      throw SourceImportException(
        '书源内容过大（${_formatBytes(text.length)}），单个文件请控制在 ${_formatBytes(maxBytes)} 以内。',
        canRetry: false,
      );
    }

    final ImportResult result;
    try {
      result = await services.repository.importJson(text);
    } on BookSourceFormatException catch (error) {
      throw SourceImportException(
        '书源格式不正确：不是合法的书源 JSON。',
        detail: error.toString(),
        canRetry: false,
      );
    } catch (error) {
      throw SourceImportException(
        '导入书源失败：保存书源时出现异常。',
        detail: error.toString(),
      );
    }

    final importedCount = result.imported.length;
    final failures = result.failures;
    if (importedCount == 0 && failures.isEmpty) {
      throw const SourceImportException('没有在内容中找到任何书源。', canRetry: false);
    }
    if (importedCount == 0) {
      if (genericValidationFailure) {
        // 文件导入不把校验问题里的字段原始值展示给用户。
        throw const SourceImportException(
          '书源校验未通过，请检查文件中的书源内容是否符合格式要求。',
          canRetry: false,
        );
      }
      final first = failures.first;
      throw SourceImportException(
        failures.length == 1
            ? '书源校验未通过：${_friendlyIssues(first.issues)}'
            : '这 ${failures.length} 个书源都没有通过校验：${_friendlyIssues(first.issues)}',
        detail: failureDetail(failures),
        canRetry: false,
      );
    }

    final messages = <String>[
      for (final failure in failures.take(3))
        '第 ${failure.index + 1} 个：${_friendlyIssues(failure.issues)}',
    ];
    return SourceImportOutcome(
      importedCount: importedCount,
      totalCount: importedCount + failures.length,
      failedCount: failures.length,
      addedCount: importedCount,
      messages: messages,
    );
  }

  /// 导入失败条目的「详情」文本（测试与界面共用）。
  static String failureDetail(List<ImportFailure> failures) {
    final lines = <String>[];
    for (final failure in failures.take(5)) {
      final rawUrl = (failure.bookSourceUrl ?? '').trim();
      final label = rawUrl.isEmpty ? '第 ${failure.index + 1} 项' : rawUrl;
      final issues = failure.issues.map((issue) => issue.formatted).join('；');
      lines.add('$label：$issues');
    }
    return lines.join('\n');
  }

  static String _friendlyIssues(List<ValidationIssue> issues) {
    final list = issues
        .map((issue) => issue.formatted.trim())
        .where((item) => item.isNotEmpty)
        .toList();
    if (list.isEmpty) return '未说明具体原因';
    return list.take(3).join('；');
  }

  // -------------------------------------------------------------------------
  // 搜索
  // -------------------------------------------------------------------------

  /// 用某个书源按关键词搜索。
  Future<List<SearchBook>> search(BookSource source, String keyword) async {
    final key = keyword.trim();
    if (key.isEmpty) {
      throw const SourceSearchException('请输入要搜索的关键词。');
    }
    if (key.length > 60) {
      throw const SourceSearchException('关键词太长了，请控制在 60 个字以内。');
    }
    if (services.staticExternalSources && isStaticExternalSource(source)) {
      throw const SourceSearchException('这个书源仅静态记录，尚未连接书源，无法搜索。');
    }
    if ((source.searchUrl ?? '').trim().isEmpty) {
      throw const SourceSearchException('这个书源不支持关键词搜索，无法按关键词找书。');
    }
    try {
      return await services.parser.search(source, key);
    } on ParserException catch (error) {
      throw _fromParser(error, phase: '搜索');
    } catch (error) {
      throw SourceImportException('搜索失败：出现未预期的错误。', detail: error.toString());
    }
  }

  /// 把搜索结果转成书架条目。
  BookshelfBook buildShelfBook({
    required SearchBook book,
    required BookSource source,
    required String keyword,
    DateTime? now,
  }) {
    final bookUrl = book.bookUrl.trim();
    final title = book.name.trim();
    final author = book.author.trim();
    final intro = book.intro.trim().isNotEmpty
        ? book.intro.trim()
        : '搜索关键词：${keyword.trim()}';
    return BookshelfBook(
      id: BookshelfBook.networkId(source.bookSourceUrl, bookUrl),
      title: title.isEmpty ? '未命名书籍' : title,
      author: author.isEmpty ? '佚名' : author,
      intro: intro,
      origin: BookOrigin.network,
      sourceUrl: source.bookSourceUrl,
      bookUrl: bookUrl,
      addedAt: now ?? DateTime.now(),
    );
  }

  // -------------------------------------------------------------------------
  // 内部
  // -------------------------------------------------------------------------

  static bool _looksLikeUrl(String input) {
    if (input.contains('\n') || input.contains('{') || input.contains('[')) {
      return false;
    }
    return input.startsWith('http://') || input.startsWith('https://');
  }

  static String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes 字节';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  SourceImportException _fromParser(
    ParserException error, {
    required String phase,
  }) {
    final detailParts = <String>[
      error.kind.name,
      error.phase,
      if (error.field != null) error.field!,
      error.message,
      if (error.url != null) error.url!,
    ];
    final message = switch (error.kind) {
      ParserErrorKind.http =>
        error.statusCode != null
            ? '$phase失败：服务器返回 HTTP ${error.statusCode}。'
            : '$phase失败：网络连接异常，请检查网络后重试。',
      ParserErrorKind.ruleMissing => '$phase失败：书源缺少搜索规则，无法按关键词找书。',
      ParserErrorKind.emptyResult => '没有找到相关书籍，换个关键词试试。',
      ParserErrorKind.invalidFormat => '$phase失败：搜索页面格式无法解析。',
      ParserErrorKind.ruleEvaluation => '$phase失败：书源规则执行出错。',
    };
    return SourceImportException(
      message,
      detail: detailParts.join(' · '),
      canRetry: error.kind == ParserErrorKind.http,
    );
  }
}
