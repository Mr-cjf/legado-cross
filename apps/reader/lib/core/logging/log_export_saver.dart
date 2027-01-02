import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

import '../platform/platform_capabilities.dart';

/// 平台保存能力位非 `available` 时的固定说明（不随平台名或系统错误变化）。
const String logExportDisabledMessage = '当前平台暂不支持导出诊断包';

/// 保存失败时的固定错误码（不暴露路径或系统错误原文，可重试）。
const String logExportFailedCode = 'EXPORT_FAILED';

/// 诊断包保存使用的 MIME 类型。
const String logExportMimeType = 'application/json';

/// `file_picker` 保存调用签名（注入点，便于测试）。
///
/// 返回值是保存结果的 [Uri]；用户取消返回 `null`。
typedef LogExportSaveFile = Future<Uri?> Function({
  required String fileName,
  required Uint8List bytes,
  required String mimeType,
});

Future<Uri?> _saveFileWithPicker({
  required String fileName,
  required Uint8List bytes,
  required String mimeType,
}) {
  return FilePicker.saveFile(
    fileName: fileName,
    bytes: bytes,
    mimeType: mimeType,
    dialogTitle: '导出诊断包',
  );
}

/// 诊断包保存结果状态。
enum LogExportSaveStatus {
  /// 用户选定位置且保存调用成功返回。
  saved,

  /// 用户在系统保存对话框中取消（`saveFile` 返回 `null`），无错误副作用。
  cancelled,

  /// 保存失败（含空字节）；固定错误码 [logExportFailedCode]，可重试。
  failed,

  /// 平台门禁不允许（`diagnosticsSave` 非 `available`），未触发系统对话框。
  disabled,
}

/// 诊断包保存结果（不携带保存路径或系统错误文本）。
class LogExportSaveResult {
  const LogExportSaveResult._(this.status, {this.errorCode, this.message});

  const LogExportSaveResult.saved() : this._(LogExportSaveStatus.saved);

  const LogExportSaveResult.cancelled() : this._(LogExportSaveStatus.cancelled);

  const LogExportSaveResult.failed()
    : this._(LogExportSaveStatus.failed, errorCode: logExportFailedCode);

  const LogExportSaveResult.disabled()
    : this._(LogExportSaveStatus.disabled, message: logExportDisabledMessage);

  /// 结果状态。
  final LogExportSaveStatus status;

  /// 失败时的固定错误码（仅 [LogExportSaveStatus.failed] 非 null）。
  final String? errorCode;

  /// 禁用时的固定说明（仅 [LogExportSaveStatus.disabled] 非 null）。
  final String? message;

  bool get isSaved => status == LogExportSaveStatus.saved;

  bool get isCancelled => status == LogExportSaveStatus.cancelled;

  bool get isFailed => status == LogExportSaveStatus.failed;

  bool get isDisabled => status == LogExportSaveStatus.disabled;

  @override
  String toString() {
    final code = errorCode;
    return 'LogExportSaveResult(${status.name}'
        '${code == null ? '' : ', errorCode: $code'})';
  }
}

/// 诊断包保存适配：平台门禁 + `file_picker.saveFile`（事件契约 §13）。
///
/// - 平台门禁**唯一**读取 [PlatformCapabilities.diagnosticsSave]：仅
///   [CapabilityStatus.available] 触发系统保存对话框；`planned`（如 macOS）与
///   `unavailable`（如 HarmonyOS/unknown）直接返回 [LogExportSaveResult.disabled]
///   并给固定说明 [logExportDisabledMessage]，不调用保存回调、不崩溃、不静默降级。
/// - 保存调用 `fileName` 始终带 `.json`、`mimeType = application/json`、`bytes`
///   为诊断包 UTF-8 字节。
/// - 用户取消（回调返回 `null`）→ [LogExportSaveResult.cancelled]，无错误提示；
///   回调抛错或空字节 → [LogExportSaveResult.failed]（固定码 `EXPORT_FAILED`），
///   可重试；不向调用方抛出任何原始异常。
///
/// 保存回调可注入（测试替身）；生产默认 `FilePicker.saveFile`。
class LogExportSaver {
  LogExportSaver({
    PlatformCapabilities? capabilities,
    LogExportSaveFile? saveFile,
    DateTime Function()? clock,
  }) : _capabilities = capabilities ?? PlatformCapabilities.current,
       _saveFile = saveFile ?? _saveFileWithPicker,
       _clock = clock ?? DateTime.now;

  final PlatformCapabilities _capabilities;
  final LogExportSaveFile _saveFile;
  final DateTime Function() _clock;

  /// 唯一平台门禁能力位（只读）。
  CapabilityStatus get saveCapability => _capabilities.diagnosticsSave;

  /// 当前平台是否允许导出（仅 `available` 为 true）。
  bool get isEnabled => _capabilities.diagnosticsSave.isAvailable;

  /// 禁用时的固定说明；可用时为 null。
  String? get disabledMessage => isEnabled ? null : logExportDisabledMessage;

  /// 默认文件名（UTC）：`diagnostics-<yyyyMMdd-HHmmss>.json`。
  String buildDefaultFileName() {
    final utc = _clock().toUtc();
    String pad(int value, int width) => value.toString().padLeft(width, '0');
    return 'diagnostics-${pad(utc.year, 4)}${pad(utc.month, 2)}'
        '${pad(utc.day, 2)}-${pad(utc.hour, 2)}${pad(utc.minute, 2)}'
        '${pad(utc.second, 2)}.json';
  }

  /// 保存诊断包字节；从不抛出。
  ///
  /// [bytes] 为 [LogExporter] 产出的诊断包 UTF-8 字节；[fileName] 可覆盖默认
  /// 文件名（只取最后一段路径，缺少 `.json` 时自动补齐）。
  Future<LogExportSaveResult> save(Uint8List bytes, {String? fileName}) async {
    if (!isEnabled) return const LogExportSaveResult.disabled();
    if (bytes.isEmpty) return const LogExportSaveResult.failed();
    final name = _normalizeFileName(fileName);
    try {
      final Uri? saved = await _saveFile(
        fileName: name,
        bytes: bytes,
        mimeType: logExportMimeType,
      );
      if (saved == null) return const LogExportSaveResult.cancelled();
      return const LogExportSaveResult.saved();
    } on Object {
      return const LogExportSaveResult.failed();
    }
  }

  String _normalizeFileName(String? fileName) {
    var name = (fileName ?? '').trim();
    if (name.isNotEmpty) {
      final normalized = name.replaceAll('\\', '/');
      final index = normalized.lastIndexOf('/');
      name = index < 0 ? normalized : normalized.substring(index + 1);
    }
    if (name.isEmpty) name = buildDefaultFileName();
    if (!name.toLowerCase().endsWith('.json')) name = '$name.json';
    return name;
  }
}
