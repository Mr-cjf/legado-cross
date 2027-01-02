/// 书源导入与关键词搜索的界面层封装：把 core 的 repository / parser
/// 调用与异常转换成友好的中文提示。
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

import '../../../core/legado_core.dart';
import '../../../core/models/static_source.dart';
import '../../../core/services/source_diagnostic_context.dart';
import '../../../core/services/source_diagnostic_models.dart';
import '../../../core/services/source_diagnostic_store.dart';
import '../../../core/services/source_operation_log.dart';
import 'reader_models.dart';
import 'source_file_picker.dart';
import 'source_import_limits.dart';
import 'source_import_preview.dart';

export 'source_import_limits.dart';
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

/// 预览确认时单个所选书源的实际落库操作。
enum SourceImportItemAction { added, updated, skipped }

/// 预览确认后一个所选书源的实际结果（含最终 sourceKey 与操作类型）。
class SourceImportOutcomeItem {
  const SourceImportOutcomeItem({
    required this.sourceKey,
    required this.source,
    required this.action,
  });

  /// 实际写入仓库或命中的书源键。
  final String sourceKey;

  /// 实际写入仓库或命中的书源对象。
  final BookSource source;

  /// 实际操作结果。
  final SourceImportItemAction action;

  bool get isAdded => action == SourceImportItemAction.added;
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
    this.itemResults = const <SourceImportOutcomeItem>[],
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

  /// 预览确认时每个所选书源的实际结果（按预览顺序）；传统整包导入为空。
  final List<SourceImportOutcomeItem> itemResults;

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

/// 搜索输入、书源能力或执行错误。
class SourceSearchException implements Exception {
  const SourceSearchException(this.message) : _safeToDisplay = false;

  const SourceSearchException._safe(this.message) : _safeToDisplay = true;

  final String message;
  final bool _safeToDisplay;

  @override
  String toString() => 'SourceSearchException: $message';
}

const staticSourceSearchUnavailableMessage = '这个书源仅静态记录，尚未连接书源，无法搜索。';

/// 仅根据已知错误类别生成界面提示；正常无匹配返回 null。
String? sourceSearchFailureMessage(Object error) {
  const unexpected = '搜索时出了点问题，请稍后重试。';
  const timeout = '搜索超时，请稍后重试。';
  if (error is SourceSearchException && error._safeToDisplay) {
    return error.message;
  }
  if (error is TimeoutException) return timeout;
  if (error is SourceImportException &&
      error.detail?.startsWith('emptyResult · ') == true) {
    // 兼容旧版单源服务用异常报告零条匹配。
    return null;
  }
  if (error is! ParserException) return unexpected;
  if (error.cause is TimeoutException) return timeout;

  switch (error.outcome) {
    case RuleOutcome.noMatch:
      return switch ((error.phase, error.field)) {
        ('search', 'ruleSearch.name') => '搜索结果缺少书名。',
        ('search', 'ruleSearch.bookUrl') => '搜索结果缺少书目链接。',
        _ => null,
      };
    case RuleOutcome.ruleMissing:
      return '书源缺少搜索规则。';
    case RuleOutcome.capabilityUnsupported:
      return '当前版本不支持该书源的搜索规则。';
    case RuleOutcome.timeout:
      return timeout;
    case RuleOutcome.executionError:
    case RuleOutcome.matched:
      final status = error.statusCode;
      return switch (error.kind) {
        ParserErrorKind.http
            when status != null && status >= 100 && status < 600 =>
          '服务器返回 HTTP $status。',
        ParserErrorKind.http => '网络连接异常，请检查网络后重试。',
        ParserErrorKind.invalidFormat => '搜索页面格式无法解析。',
        ParserErrorKind.ruleEvaluation => '书源搜索规则执行出错。',
        _ => unexpected,
      };
  }
}

class SourceImportService {
  SourceImportService(
    this.services, {
    this.maxImportBytes = 2 * 1024 * 1024,
    this.maxFileImportBytes = defaultMaxFileImportBytes,
    this.pickFile,
    this.cacheDirectoryProvider,
    this.searchRetryPolicy = searchParserRetryPolicy,
  });

  /// 从本地文件导入书源时的默认字节上限（64 MiB）。
  static const int defaultMaxFileImportBytes = 64 * 1024 * 1024;

  /// 从书源地址下载 JSON 时的默认超时（300 秒）；下载响应体上限与
  /// [maxFileImportBytes] 同口径。
  static const Duration defaultDownloadTimeout = Duration(seconds: 300);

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

  /// 逐源搜索的超时与有限重试策略；默认 30s 超时、最多重试 1 次、
  /// 间隔 500ms，仅对可重试（瞬态）错误重试。
  final ParserRetryPolicy searchRetryPolicy;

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
    '文件过大，书源文件请控制在 '
    '${formatSourceImportBytes(maxFileImportBytes)} 以内。',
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

    if (!_looksLikeUrl(input)) return importJsonText(input);
    // 地址下载与本地文件导入同一体积口径：按 UTF-8 字节数限制到
    // [maxFileImportBytes]，不再受粘贴文本的 2 MiB 限制。
    final jsonText = await downloadSourceJson(input);
    return _importJsonText(jsonText, maxBytes: maxFileImportBytes);
  }

  /// 从书源地址下载 JSON 文本。
  ///
  /// 响应体上限为 [maxFileImportBytes]（与本地文件导入一致），单次下载最多等待
  /// [defaultDownloadTimeout]。
  Future<String> downloadSourceJson(String url) async {
    final SourceResponse response;
    try {
      response = await services.httpClient.send(
        SourceRequest(
          url: url,
          timeout: defaultDownloadTimeout,
          maxResponseBytes: maxFileImportBytes,
        ),
      );
    } catch (error) {
      if (error is SourceResponseLimitException) {
        throw SourceImportException(
          '下载的书源内容过大（超过 ${formatSourceImportBytes(error.limit)}），'
          '请改用本地文件导入。',
          detail: error.toString(),
          canRetry: false,
        );
      }
      if (error is TimeoutException) {
        throw SourceImportException(
          '下载书源超时，请检查网络后重试。',
          detail: error.toString(),
        );
      }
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
    if (!_looksLikeUrl(input)) return previewJsonText(input);
    // 与 [importFromInput] 一致：地址下载按 [maxFileImportBytes] 判定体积。
    final jsonText = await downloadSourceJson(input);
    return _previewJsonText(jsonText, maxBytes: maxFileImportBytes);
  }

  /// 解析书源 JSON 文本并生成导入预览（新增/可更新/已存在/无效）；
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
    // 体积按 UTF-8 字节口径判定，不用 UTF-16 码元数（`String.length`）。
    final byteLength = utf8ByteLengthOf(text);
    if (byteLength > maxBytes) {
      throw SourceImportException(
        '书源内容过大（${formatSourceImportBytes(byteLength)}），'
        '单个文件请控制在 ${formatSourceImportBytes(maxBytes)} 以内。',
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
    // 身份按（原始地址去空白, 去空白名称）匹配；同一身份可能对应多条历史记录
    // （同批重复条目各自落盘），按输入顺序逐条配对。没有原始地址的旧版本记录
    // 另按（规范化地址, 去空白名称）建立一次性认领队列，升级后再次导入原文
    // 写法不同的同一条目时认领旧记录，避免重复新增。占用键同时包含既有
    // sourceKey 与本次预览已规划的新键，避免同址异名分配到同一个本地键。
    final existingIndex = _ExistingSourceIndex(existingSources);

    final validator = services.validator;
    final items = <SourceImportPreviewItem>[];
    for (var i = 0; i < rawItems.length; i++) {
      final raw = rawItems[i];
      // 立即松开列表对该条原始 JSON 的引用，预览大文件时不必同时持有全部条目。
      rawItems[i] = null;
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

      // 每条只解析一次书源模型：默认校验器复用该模型完成类型与取值校验。
      BookSource? parsedForValidation;
      final ValidationResult validation;
      if (validator is DefaultBookSourceValidator) {
        final parsed = BookSource.fromJson(json);
        parsedForValidation = parsed;
        validation = validator.validateParsedJson(json, parsed);
      } else {
        validation = validator.validateJson(json);
      }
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

      // 外部注入的校验器可能放行非字符串地址；按无效书源处理，避免
      // `as String` 抛出 TypeError 中断整批预览。
      if (rawUrlValue is! String) {
        items.add(
          SourceImportPreviewItem(
            index: i,
            status: SourceImportPreviewStatus.invalid,
            rawUrl: rawUrl,
            issues: <ValidationIssue>[
              ValidationIssue(
                field: 'bookSourceUrl',
                message: '书源地址必须是字符串',
              ),
            ],
          ),
        );
        continue;
      }

      // 非法地址不再中断预览：canonicalSourceUrl 回退为去空白原文，由校验器
      // 给出 warning；导入原文另行保留在 rawBookSourceUrl，用于判重与再导入。
      final canonical = canonicalSourceUrl(rawUrlValue);

      final BookSource parsed;
      if (parsedForValidation == null) {
        parsed = BookSource.fromJson(<String, dynamic>{
          ...json,
          'bookSourceUrl': canonical,
        }).copyWith(rawBookSourceUrl: rawUrlValue);
      } else if (parsedForValidation.bookSourceUrl == canonical) {
        parsed = parsedForValidation.copyWith(rawBookSourceUrl: rawUrlValue);
      } else {
        // 与重新 fromJson 等价：只把地址换成规范化值，其余字段与原解析一致。
        parsed = parsedForValidation.copyWith(
          bookSourceUrl: canonical,
          rawBookSourceUrl: rawUrlValue,
        );
      }
      final name = parsed.bookSourceName.trim();
      // 判重身份用导入原文（去空白）+ 去空白名称；同批重复条目按同站变体全部
      // 保留，由 allocateSourceKeyInto 分配 `~2`、`~3`… 变体键。原文未命中时
      // 按规范化地址认领无原文的旧记录（每组只认领一条）。
      final existing = existingIndex.claim(rawUrlValue.trim(), name);
      final SourceImportPreviewStatus status;
      final BookSource previewSource;
      if (existing == null) {
        status = SourceImportPreviewStatus.add;
        // 复用同一个可变占用键集合，线性分配新键。
        final key = BookSource.allocateSourceKeyInto(
          canonical,
          name,
          existingIndex.occupiedKeys,
        );
        previewSource = _sourceWithKey(parsed, key);
      } else {
        status = parsed.lastUpdateTime > existing.lastUpdateTime
            ? SourceImportPreviewStatus.update
            : SourceImportPreviewStatus.existing;
        previewSource = _sourceWithKey(parsed, existing.sourceKey);
      }
      items.add(
        SourceImportPreviewItem(
          index: i,
          status: status,
          source: previewSource,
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
  ///   选中无效或未知条目抛 [ArgumentError]；未勾选任何条目抛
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
    final selectedItems = <SourceImportPreviewItem>[];
    for (final item in preview.items) {
      if (!selected.contains(item.index)) continue;
      if (!item.isSelectable || item.source == null) {
        throw ArgumentError('不能保存无效的书源：第 ${item.index + 1} 项');
      }
      selectedItems.add(item);
    }
    if (selectedItems.isEmpty) {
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

    // 提交时按仓库当前状态重新核对（原始地址, 名称）身份与键占用：
    // 过期预览不得覆盖并发出现的异名书源，也不会重复写入同名书源。
    final List<BookSource> currentSources;
    try {
      currentSources = await current.getAll();
    } catch (error) {
      throw SourceImportException(
        '导入书源失败：读取现有书源时出现异常。',
        detail: error.toString(),
      );
    }
    // 与预览同一口径：带原文记录按原文匹配，无原文旧记录按规范化地址认领
    // （每次确认重建，不持久化认领状态）。
    final currentIndex = _ExistingSourceIndex(currentSources);

    final upserts = <BookSource>[];
    final itemResults = <SourceImportOutcomeItem>[];
    var plannedAddCount = 0;
    for (final item in selectedItems) {
      final incoming = item.source!;
      // 预览产物已把地址规范化为 bookSourceUrl，导入原文保留在 rawBookSourceUrl。
      final canonical = incoming.bookSourceUrl;
      final name = incoming.bookSourceName.trim();
      final currentExisting = currentIndex.claim(_rawUrlOf(incoming), name);
      if (currentExisting != null) {
        final commitSource = _sourceForCommit(
          item,
          existing: currentExisting,
          preserveLocal: preserveLocal,
        );
        upserts.add(commitSource);
        itemResults.add(
          SourceImportOutcomeItem(
            sourceKey: commitSource.sourceKey,
            source: commitSource,
            action:
                jsonEncode(currentExisting.toInternalJson()) ==
                    jsonEncode(commitSource.toInternalJson())
                ? SourceImportItemAction.skipped
                : SourceImportItemAction.updated,
          ),
        );
      } else {
        // 按实际提交顺序重新分配新键：首个未占用地址用规范 URL，后续同址名称
        // 用 variantKey，并避开仓库当前键与本次已规划的键（含过期预览重排）。
        final key = BookSource.allocateSourceKeyInto(
          canonical,
          name,
          currentIndex.occupiedKeys,
        );
        final source = _sourceWithKey(incoming, key);
        upserts.add(source);
        itemResults.add(
          SourceImportOutcomeItem(
            sourceKey: key,
            source: source,
            action: SourceImportItemAction.added,
          ),
        );
        plannedAddCount += 1;
      }
    }

    final BookSourceBatchCommitResult result;
    try {
      // 导入确认只写入 upsert（键为 source.sourceKey），不传 deleteUrls，
      // 避免按 bookSourceUrl 兼容选择器误删同址其他名称的书源。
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
    final addedCount = actualUpserted < plannedAddCount
        ? actualUpserted
        : plannedAddCount;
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
      itemResults: itemResults,
    );
  }

  /// 生成要写入仓库的最终书源。
  ///
  /// 更新已有记录时沿用其 `bookSourceUrl` 与本地 `sourceKey`（旧记录保持原键），
  /// 避免既有非规范 URL 因规范化后键不同而重复；[preserveLocal] 为 true 时再合并
  /// 本地名称、分组、开关与更新时间。
  static BookSource _sourceForCommit(
    SourceImportPreviewItem item, {
    required BookSource existing,
    required bool preserveLocal,
  }) {
    final incoming = item.source!;
    final json = incoming.toJson();
    json['bookSourceUrl'] = existing.bookSourceUrl;
    if (preserveLocal) {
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
          sourceHasSearchConfiguration(existing) &&
          sourceHasSearchConfiguration(incoming);
      json['enabledExplore'] =
          existing.enabledExplore &&
          sourceHasDiscoverCapability(existing) &&
          sourceHasDiscoverCapability(incoming);
    }
    // 重建会丢掉内部原始地址字段，更新时补回导入原文以便再次导入仍按原文判重。
    // 若导入的是规范化/导出形式（原文与规范化地址相同），且旧记录已保存过
    // 原文，则保留旧记录原文，避免被规范化形式覆盖后再次导入原文时失配。
    final incomingRaw = incoming.rawBookSourceUrl;
    final keepExistingRaw =
        incomingRaw != null &&
        incomingRaw == incoming.bookSourceUrl &&
        existing.rawBookSourceUrl != null;
    final rawForCommit = keepExistingRaw
        ? existing.rawBookSourceUrl
        : incomingRaw;
    return _sourceWithKey(
      BookSource.fromJson(json).copyWith(
        rawBookSourceUrl: rawForCommit,
      ),
      existing.sourceKey,
    );
  }

  /// 返回携带指定本地键的书源；键与默认值相同时保留原对象。
  static BookSource _sourceWithKey(BookSource source, String key) {
    if (source.sourceKey == key) return source;
    return source.copyWith(sourceKey: key);
  }

  /// 判重用的原始地址：导入原文优先，旧记录退回去空白后的 bookSourceUrl。
  static String _rawUrlOf(BookSource source) =>
      (source.rawBookSourceUrl ?? source.bookSourceUrl).trim();

  /// 导入身份：原始地址（去空白）+ 去空白名称。
  static String _sourcePairKey(String rawUrl, String name) =>
      '$rawUrl\u0000$name';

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
    // 体积按 UTF-8 字节口径判定，不用 UTF-16 码元数（`String.length`）。
    final byteLength = utf8ByteLengthOf(text);
    if (byteLength > maxBytes) {
      throw SourceImportException(
        '书源内容过大（${formatSourceImportBytes(byteLength)}），'
        '单个文件请控制在 ${formatSourceImportBytes(maxBytes)} 以内。',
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
      throw const SourceSearchException._safe('请输入要搜索的关键词。');
    }
    if (key.length > 60) {
      throw const SourceSearchException._safe('关键词太长了，请控制在 60 个字以内。');
    }
    if (services.staticExternalSources && isStaticExternalSource(source)) {
      throw const SourceSearchException._safe(
        staticSourceSearchUnavailableMessage,
      );
    }
    final unavailable = sourceSearchUnavailableReason(source);
    if (unavailable != null) {
      throw SourceSearchException._safe(unavailable);
    }
    // 逐源超时 + 有限重试：仅对瞬态（HTTP / 超时）错误重试，重试次数写入日志
    // 与失败信息。使用期诊断在整个重试结束后按最终结果只记录一次。
    final outcome = await _searchWithDiagnostics(source, key);
    final error = outcome.error;
    if (error == null) return outcome.value!;
    final message = sourceSearchFailureMessage(error);
    final label = sourceSearchDisplayName(source);
    final stack = outcome.stackTrace ?? StackTrace.current;
    final detailPrefix = '$label ${message == null ? '无匹配' : '出错'} '
        '重试${outcome.retries}次';
    if (message == null) {
      // 正常无匹配：与真正的搜索出错分开记录，不当作失败。
      SourceOperationLog.mark(
        '搜索解析',
        code: '无结果',
        field: label,
        error: error,
        detail: SourceOperationLog.describeError(error, prefix: detailPrefix),
        stack: stack.toString(),
      );
      return const [];
    }
    SourceOperationLog.mark(
      '搜索解析',
      code: '失败',
      field: label,
      error: error,
      detail: SourceOperationLog.describeError(error, prefix: detailPrefix),
      stack: stack.toString(),
    );
    final retryNote = outcome.retries > 0 ? '（已重试 ${outcome.retries} 次）' : '';
    throw SourceSearchException._safe('$message$retryNote');
  }

  /// 在诊断上下文中执行逐源搜索：重试的多次尝试归并到同一条阶段记录，
  /// 只在最终结果处写入一次；正常无匹配记为 `empty`。
  ///
  /// parser 调用期间由 [SourceDiagnosticContext] 当前上下文收集 HTTP 线索，
  /// 上下文只在调用期间有效。parser 自身阶段埋点写入临时归并存储，业务层
  /// 按最终业务判定（成功 / 空 / 失败）统一写入 [AppServices.diagnosticStore]，
  /// 避免重试产生多条诊断。
  Future<ParserRetryOutcome<List<SearchBook>>> _searchWithDiagnostics(
    BookSource source,
    String key,
  ) async {
    final staging = SourceDiagnosticStore();
    final context = SourceDiagnosticContext(
      store: staging,
      sourceKey: source.sourceKey,
      bookSourceUrl: source.bookSourceUrl,
      sourceRevision: sourceRepositoryRevision(services.repository),
      origin: SourceDiagnosticOrigins.user,
    );
    final stopwatch = Stopwatch()..start();
    final ParserRetryOutcome<List<SearchBook>> outcome;
    try {
      outcome = await SourceDiagnosticContext.runAsync(
        context,
        () => runWithParserRetry(
          () => services.parser.search(source, key),
          policy: searchRetryPolicy,
          phase: 'search',
        ),
      );
    } catch (error, stack) {
      stopwatch.stop();
      _recordSearchDiagnostic(
        source: source,
        traceId: context.traceId,
        status: SourceDiagnosticStatus.failure,
        durationMs: stopwatch.elapsedMilliseconds,
        requests: _collectDiagnosticRequests(staging, context),
        parse: _unexpectedDiagnosticParse(),
      );
      Error.throwWithStackTrace(error, stack);
    }
    stopwatch.stop();
    final requests = _collectDiagnosticRequests(staging, context);
    final error = outcome.error;
    final SourceDiagnosticStatus status;
    final SourceDiagnosticParse parse;
    if (error == null) {
      final books = outcome.value ?? const <SearchBook>[];
      final isEmpty = books.isEmpty;
      status = isEmpty
          ? SourceDiagnosticStatus.empty
          : SourceDiagnosticStatus.success;
      parse = isEmpty
          ? _emptyDiagnosticParse(field: 'bookList')
          : SourceDiagnosticParse(
              field: 'bookList',
              outcome: RuleOutcome.matched.name,
              count: books.length,
              empty: false,
              isComplete: true,
            );
    } else if (sourceSearchFailureMessage(error) == null) {
      // 正常无匹配：业务按空结果处理，仍记录诊断，但状态为 empty。
      status = SourceDiagnosticStatus.empty;
      parse = _emptyDiagnosticParseFromError(error, fallbackField: 'bookList');
    } else {
      status = _diagnosticStatusForError(error, treatNoMatchAsEmpty: false);
      parse = _failureDiagnosticParse(error);
    }
    _recordSearchDiagnostic(
      source: source,
      traceId: context.traceId,
      status: status,
      durationMs: stopwatch.elapsedMilliseconds,
      requests: requests,
      parse: parse,
    );
    return outcome;
  }

  /// 把一次搜索的最终诊断写入全局存储；记录失败不影响搜索结果。
  void _recordSearchDiagnostic({
    required BookSource source,
    required String traceId,
    required SourceDiagnosticStatus status,
    required int durationMs,
    required List<SourceDiagnosticRequest> requests,
    required SourceDiagnosticParse parse,
  }) {
    try {
      final context = SourceDiagnosticContext(
        store: services.diagnosticStore,
        traceId: traceId,
        sourceKey: source.sourceKey,
        bookSourceUrl: source.bookSourceUrl,
        sourceRevision: sourceRepositoryRevision(services.repository),
        origin: SourceDiagnosticOrigins.user,
      );
      context.recordStage(
        stage: SourceDiagnosticStages.search,
        status: status,
        durationMs: durationMs,
        requests: requests,
        parse: parse,
      );
    } catch (_) {
      // 诊断采集失败不得影响搜索主流程。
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
      id: BookshelfBook.networkId(source.sourceKey, bookUrl),
      title: title.isEmpty ? '未命名书籍' : title,
      author: author.isEmpty ? '佚名' : author,
      intro: intro,
      origin: BookOrigin.network,
      sourceUrl: source.sourceKey,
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

}

/// 判重索引：带导入原文的记录按（原文去空白, 去空白名称）直接匹配；没有
/// 导入原文的旧版本记录按（规范化地址, 去空白名称）建立一次性认领队列，
/// 让升级后再次导入原文写法不同的同一条目认领旧记录，且每条旧记录只被
/// 认领一次。带原文的记录不建认领队列，避免新库被误认领。
class _ExistingSourceIndex {
  _ExistingSourceIndex(Iterable<BookSource> sources) {
    for (final source in sources) {
      occupiedKeys.add(source.sourceKey);
      final name = source.bookSourceName.trim();
      final rawBookSourceUrl = source.rawBookSourceUrl;
      if (rawBookSourceUrl == null) {
        _legacyClaimQueues
            .putIfAbsent(
              SourceImportService._sourcePairKey(
                canonicalSourceUrl(source.bookSourceUrl),
                name,
              ),
              Queue<BookSource>.new,
            )
            .add(source);
      } else {
        _pairQueues
            .putIfAbsent(
              SourceImportService._sourcePairKey(
                rawBookSourceUrl.trim(),
                name,
              ),
              Queue<BookSource>.new,
            )
            .add(source);
      }
    }
  }

  final Map<String, Queue<BookSource>> _pairQueues =
      <String, Queue<BookSource>>{};
  final Map<String, Queue<BookSource>> _legacyClaimQueues =
      <String, Queue<BookSource>>{};

  /// 仓库现有键与本次已规划键的占用集合（随新增分配实时更新）。
  final Set<String> occupiedKeys = <String>{};

  /// 认领与（原始地址去空白, 去空白名称）对应的已有记录：先按原文直接匹配，
  /// 未命中再按规范化地址认领无原文的旧记录；命中即出队（一组只认领一条）。
  BookSource? claim(String rawUrl, String name) {
    final direct = _pairQueues[SourceImportService._sourcePairKey(rawUrl, name)];
    if (direct != null && direct.isNotEmpty) return direct.removeFirst();
    final legacy = _legacyClaimQueues[SourceImportService._sourcePairKey(
      canonicalSourceUrl(rawUrl),
      name,
    )];
    if (legacy != null && legacy.isNotEmpty) return legacy.removeFirst();
    return null;
  }
}

// ---------------------------------------------------------------------------
// 使用期诊断：业务层归并记录辅助
// ---------------------------------------------------------------------------

/// 收集一次操作期间 parser 临时记录与上下文尚存的 HTTP 线索（按发生顺序）。
List<SourceDiagnosticRequest> _collectDiagnosticRequests(
  SourceDiagnosticStore staging,
  SourceDiagnosticContext context,
) {
  final collected = <SourceDiagnosticRequest>[];
  try {
    final records = staging
        .query(limit: SourceDiagnosticStore.maxQueryLimit)
        .records;
    for (final record in records.reversed) {
      collected.addAll(record.requests);
    }
  } catch (_) {
    // 诊断线索收集失败不影响主流程。
  }
  try {
    collected.addAll(context.takeRequests());
  } catch (_) {
    // 诊断线索收集失败不影响主流程。
  }
  return collected;
}

/// 解析层字段路径（如 `ruleSearch.bookList`）只取末段短名。
String? _diagnosticFieldLeaf(String? field) {
  if (field == null) return null;
  final segments = field.split('.');
  return segments.isEmpty ? null : segments.last;
}

/// 正常空结果的解析摘要（规则无匹配 / 过滤后无可读内容）。
SourceDiagnosticParse _emptyDiagnosticParse({required String field}) =>
    SourceDiagnosticParse(
      field: field,
      outcome: RuleOutcome.noMatch.name,
      count: 0,
      empty: true,
      isComplete: true,
      errorCode: 'E_EMPTY_RESULT',
      safeMessage: SourceDiagnosticSanitizer.safeMessage('E_EMPTY_RESULT'),
    );

/// 由「无匹配」类解析异常构造正常空结果的摘要（编码为 E_NO_MATCH）。
SourceDiagnosticParse _emptyDiagnosticParseFromError(
  ParserException error, {
  String? fallbackField,
}) {
  final diagnostic = error.diagnostic;
  final errorCode =
      SourceDiagnosticSanitizer.sanitizeErrorCode(diagnostic?.code) ??
      RuleDiagnosticCode.noMatch;
  final reasonCode = SourceDiagnosticSanitizer.sanitizeReasonCode(
    diagnostic?.reasonCode,
  );
  return SourceDiagnosticParse(
    field:
        SourceDiagnosticSanitizer.sanitizeField(
          _diagnosticFieldLeaf(error.field),
        ) ??
        fallbackField,
    outcome: RuleOutcome.noMatch.name,
    count: 0,
    empty: true,
    isComplete: true,
    errorCode: errorCode,
    reasonCode: reasonCode,
    safeMessage: SourceDiagnosticSanitizer.safeMessage(
      errorCode,
      reasonCode: reasonCode,
    ),
  );
}

/// 失败阶段的解析摘要：错误码优先取结构化诊断码，否则回落 [ParserException.kind]
/// 名称；字段、原因码与安全文案均经白名单收敛。
SourceDiagnosticParse _failureDiagnosticParse(ParserException error) {
  final diagnostic = error.diagnostic;
  // 结构化诊断码优先；无诊断码时按错误类别映射为 E_*，重试层超时
  // （kind=http + cause=TimeoutException，无 diagnostic）归为 E_TIMEOUT。
  final mappedCode = SourceDiagnosticErrorCodes.fromKind(error.kind.name);
  final fallbackCode = error.cause is TimeoutException
      ? 'E_TIMEOUT'
      : mappedCode ?? error.kind.name;
  final errorCode = SourceDiagnosticSanitizer.sanitizeErrorCode(
    diagnostic?.code ?? fallbackCode,
  );
  final reasonCode = SourceDiagnosticSanitizer.sanitizeReasonCode(
    diagnostic?.reasonCode,
  );
  return SourceDiagnosticParse(
    field: SourceDiagnosticSanitizer.sanitizeField(
      _diagnosticFieldLeaf(error.field),
    ),
    outcome: error.outcome.name,
    errorCode: errorCode,
    reasonCode: reasonCode,
    safeMessage: SourceDiagnosticSanitizer.safeMessage(
      errorCode,
      reasonCode: reasonCode,
    ),
  );
}

/// 失败状态判定：正常无匹配是否记为 empty 由调用方按业务口径决定。
SourceDiagnosticStatus _diagnosticStatusForError(
  ParserException error, {
  bool treatNoMatchAsEmpty = true,
}) {
  if (treatNoMatchAsEmpty && error.outcome == RuleOutcome.noMatch) {
    return SourceDiagnosticStatus.empty;
  }
  if (error.diagnostic?.code == RuleDiagnosticCode.cancelled) {
    return SourceDiagnosticStatus.cancelled;
  }
  return SourceDiagnosticStatus.failure;
}

/// 非 [ParserException] 意外异常的通用失败摘要（不含原始异常文本）。
SourceDiagnosticParse _unexpectedDiagnosticParse() =>
    const SourceDiagnosticParse(
      outcome: 'failure',
      empty: false,
      safeMessage: '解析失败',
    );
