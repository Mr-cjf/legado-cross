/// 日志与诊断独立页面（P2 · C2a）：页面 UI 与对外接口类型。
///
/// 本文件不读取日志文件、不执行导出或清空：
/// - 记录开关委托 [LogsRecordingController]（生产适配
///   [LogPreferencesRecordingController] 委托 [LogPreferences.setRecording]）；
/// - 事件摘要与存储统计由调用方注入，只展示白名单字段（时间、级别、事件码
///   与固定中文释义），不显示原文、URL、路径或堆栈；
/// - 筛选只影响列表；导出、清空均针对全部记录；导出确认层展示内容与隐私说明，
///   清空需二次确认并提示不可恢复；
/// - 平台门禁唯一读取 [PlatformCapabilities.diagnosticsSave]，仅 `available`
///   允许导出，其余状态禁用导出并显示固定说明。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../core/logging/log_event.dart';
import '../../../core/logging/log_preferences.dart';
import '../../../core/platform/platform_capabilities.dart';
import '../../reader/presentation/reader_theme.dart';

/// 平台能力位非 `available` 时的固定说明。
const String logsExportUnsupportedMessage =
    '当前平台暂不支持导出诊断包。macOS 默认禁用导出，仍可查看或清空已有记录；'
    'HarmonyOS 不启用导出与本地诊断记录。';

/// 保存失败时的固定提示（不显示路径或系统错误原文，可重试）。
const String logsExportFailedMessage =
    '保存失败（EXPORT_FAILED）。请重新选择导出诊断包。';

/// 导出保存成功提示。
const String logsExportSavedMessage = '诊断包已保存。';

/// 清空成功提示。
const String logsClearedMessage = '已清空本机诊断记录。记录开关保持不变。';

/// 清空失败提示。
const String logsClearFailedMessage = '清空失败，请稍后重试。';

/// 记录开关保存失败提示。
const String logsRecordingFailedMessage = '本地诊断记录设置保存失败，请稍后重试。';

/// 本地诊断记录开关控制器。
abstract interface class LogsRecordingController {
  /// 当前是否已授权本地诊断记录（生产默认 false）。
  bool get recording;

  /// 设置记录开关，返回是否持久化成功。
  Future<bool> setRecording(bool enabled);
}

/// [LogsRecordingController] 的生产适配器，委托 [LogPreferences]。
class LogPreferencesRecordingController implements LogsRecordingController {
  LogPreferencesRecordingController(this._preferences);

  final LogPreferences _preferences;

  @override
  bool get recording => _preferences.recording;

  @override
  Future<bool> setRecording(bool enabled) => _preferences.setRecording(enabled);
}

/// 列表展示用的事件摘要（仅白名单字段，无自由文本）。
class LogEventSummary {
  const LogEventSummary({
    required this.timestamp,
    required this.level,
    required this.module,
    required this.code,
  });

  /// 从已校验的 [LogEvent] 提取展示字段。
  factory LogEventSummary.fromEvent(LogEvent event) => LogEventSummary(
    timestamp: event.timestamp,
    level: event.level,
    module: event.module,
    code: event.code,
  );

  final DateTime timestamp;
  final LogLevel level;
  final LogModule module;
  final LogCode code;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LogEventSummary &&
          other.timestamp == timestamp &&
          other.level == level &&
          other.module == module &&
          other.code == code;

  @override
  int get hashCode => Object.hash(timestamp, level, module, code);
}

/// 本机诊断存储摘要（仅计数，不含路径）。
class LogsStorageSummary {
  const LogsStorageSummary({
    this.fileCount = 0,
    this.totalBytes = 0,
    this.droppedQueue = 0,
    this.droppedInvalid = 0,
    this.droppedPreBootstrap = 0,
  });

  final int fileCount;
  final int totalBytes;
  final int droppedQueue;
  final int droppedInvalid;
  final int droppedPreBootstrap;
}

/// 导出回调的界面结果。
enum LogsExportOutcome { saved, cancelled, failed }

/// 列表级别筛选；`all` 展示信息及以上（正式版不显示 debug）。
enum LogsLevelFilter {
  all('全部'),
  info('信息'),
  warn('警告'),
  error('错误'),
  fatal('致命');

  const LogsLevelFilter(this.label);

  final String label;

  bool matches(LogLevel level) => switch (this) {
    LogsLevelFilter.all => level != LogLevel.debug,
    LogsLevelFilter.info => level == LogLevel.info,
    LogsLevelFilter.warn => level == LogLevel.warn,
    LogsLevelFilter.error => level == LogLevel.error,
    LogsLevelFilter.fatal => level == LogLevel.fatal,
  };
}

/// 日志与诊断页。
class LogsPage extends StatefulWidget {
  const LogsPage({
    super.key,
    required this.recordingController,
    required this.events,
    this.storage = const LogsStorageSummary(),
    this.capabilities,
    this.onExport,
    this.onClear,
    this.onBack,
  });

  final LogsRecordingController recordingController;
  final List<LogEventSummary> events;
  final LogsStorageSummary storage;
  final PlatformCapabilities? capabilities;
  final Future<LogsExportOutcome> Function()? onExport;
  final Future<bool> Function()? onClear;
  final VoidCallback? onBack;

  static const ValueKey<String> pageKey = ValueKey<String>('logs-page');
  static const ValueKey<String> backKey = ValueKey<String>('logs-back');
  static const ValueKey<String> recordingSwitchKey =
      ValueKey<String>('logs-recording-switch');
  static const ValueKey<String> recordingStateKey =
      ValueKey<String>('logs-recording-state');
  static const ValueKey<String> storageSummaryKey =
      ValueKey<String>('logs-storage-summary');
  static const ValueKey<String> droppedSummaryKey =
      ValueKey<String>('logs-dropped-summary');
  static const ValueKey<String> eventsCountKey =
      ValueKey<String>('logs-events-count');
  static const ValueKey<String> eventsListKey =
      ValueKey<String>('logs-events-list');
  static const ValueKey<String> emptyKey = ValueKey<String>('logs-empty');
  static const ValueKey<String> emptyTitleKey =
      ValueKey<String>('logs-empty-title');
  static const ValueKey<String> emptyHintKey =
      ValueKey<String>('logs-empty-hint');
  static const ValueKey<String> scopeHintKey =
      ValueKey<String>('logs-scope-hint');
  static const ValueKey<String> platformHintKey =
      ValueKey<String>('logs-platform-hint');
  static const ValueKey<String> feedbackKey = ValueKey<String>('logs-feedback');
  static const ValueKey<String> exportButtonKey =
      ValueKey<String>('logs-export-button');
  static const ValueKey<String> clearButtonKey =
      ValueKey<String>('logs-clear-button');
  static const ValueKey<String> exportDialogKey =
      ValueKey<String>('logs-export-dialog');
  static const ValueKey<String> exportCancelKey =
      ValueKey<String>('logs-export-cancel');
  static const ValueKey<String> exportConfirmKey =
      ValueKey<String>('logs-export-confirm');
  static const ValueKey<String> clearDialogKey =
      ValueKey<String>('logs-clear-dialog');
  static const ValueKey<String> clearCancelKey =
      ValueKey<String>('logs-clear-cancel');
  static const ValueKey<String> clearConfirmKey =
      ValueKey<String>('logs-clear-confirm');

  /// 级别筛选按钮的 ValueKey：`logs-filter-<name>`。
  static ValueKey<String> filterKey(LogsLevelFilter filter) =>
      ValueKey<String>('logs-filter-${filter.name}');

  @override
  State<LogsPage> createState() => _LogsPageState();
}

class _LogsPageState extends State<LogsPage> {
  late bool _recording;
  bool _locallyCleared = false;
  LogsLevelFilter _filter = LogsLevelFilter.all;
  bool _savingRecording = false;
  bool _exporting = false;
  bool _clearing = false;
  String? _feedback;
  bool _feedbackIsError = false;
  final FocusNode _switchFocusNode = FocusNode(
    debugLabel: 'logs-recording-switch',
  );

  @override
  void initState() {
    super.initState();
    _recording = widget.recordingController.recording;
  }

  @override
  void didUpdateWidget(covariant LogsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.recordingController != widget.recordingController) {
      _recording = widget.recordingController.recording;
    }
    if (_locallyCleared) {
      final eventsChanged = !_sameEventList(oldWidget.events, widget.events);
      final newFiles = widget.storage.fileCount > oldWidget.storage.fileCount;
      if ((eventsChanged && widget.events.isNotEmpty) || newFiles) {
        _locallyCleared = false;
      }
    }
  }

  @override
  void dispose() {
    _switchFocusNode.dispose();
    super.dispose();
  }

  List<LogEventSummary> get _sourceEvents =>
      _locallyCleared ? const <LogEventSummary>[] : widget.events;

  /// 确认层展示的记录数：与列表「全部」口径一致，不含正式版不显示、不导出的 debug。
  int get _confirmableRecordCount =>
      _sourceEvents.where((event) => event.level != LogLevel.debug).length;

  LogsStorageSummary get _effectiveStorage {
    final summary = widget.storage;
    if (!_locallyCleared) return summary;
    return LogsStorageSummary(
      droppedQueue: summary.droppedQueue,
      droppedInvalid: summary.droppedInvalid,
      droppedPreBootstrap: summary.droppedPreBootstrap,
    );
  }

  bool get _hasRecords =>
      _sourceEvents.isNotEmpty || _effectiveStorage.fileCount > 0;

  bool get _exportSupported =>
      (widget.capabilities ?? PlatformCapabilities.current)
          .diagnosticsSave
          .isAvailable;

  bool get _canExport =>
      _hasRecords &&
      widget.onExport != null &&
      _exportSupported &&
      !_exporting &&
      !_clearing;

  bool get _canClear =>
      _hasRecords && widget.onClear != null && !_clearing && !_exporting;

  void _clearFeedback() {
    _feedback = null;
    _feedbackIsError = false;
  }

  Future<void> _setRecording(bool next) async {
    if (_savingRecording || next == _recording) return;
    setState(() {
      _savingRecording = true;
      _clearFeedback();
    });
    bool ok = false;
    try {
      ok = await widget.recordingController.setRecording(next);
    } catch (_) {
      ok = false;
    }
    if (!mounted) return;
    setState(() {
      _savingRecording = false;
      if (ok) {
        _recording = next;
      } else {
        _feedback = logsRecordingFailedMessage;
        _feedbackIsError = true;
      }
    });
  }

  Future<void> _confirmExport() async {
    if (!_canExport) return;
    final palette = ModuPalette.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => _ExportConfirmDialog(
        palette: palette,
        recordCount: _confirmableRecordCount,
      ),
    );
    if (confirmed != true || !mounted || !_canExport) return;
    await _runExport();
  }

  Future<void> _runExport() async {
    final onExport = widget.onExport;
    if (onExport == null || _exporting || _clearing) return;
    setState(() {
      _exporting = true;
      _clearFeedback();
    });
    LogsExportOutcome outcome;
    try {
      outcome = await onExport();
    } catch (_) {
      outcome = LogsExportOutcome.failed;
    }
    if (!mounted) return;
    setState(() {
      _exporting = false;
      switch (outcome) {
        case LogsExportOutcome.saved:
          _feedback = logsExportSavedMessage;
          _feedbackIsError = false;
        case LogsExportOutcome.cancelled:
          _clearFeedback();
        case LogsExportOutcome.failed:
          _feedback = logsExportFailedMessage;
          _feedbackIsError = true;
      }
    });
  }

  Future<void> _confirmClear() async {
    if (!_canClear) return;
    final palette = ModuPalette.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => _ClearConfirmDialog(
        palette: palette,
        recordCount: _confirmableRecordCount,
      ),
    );
    if (confirmed != true || !mounted) return;
    final onClear = widget.onClear;
    if (onClear == null || _clearing || _exporting) return;
    setState(() {
      _clearing = true;
      _clearFeedback();
    });
    bool ok = false;
    try {
      ok = await onClear();
    } catch (_) {
      ok = false;
    }
    if (!mounted) return;
    setState(() {
      _clearing = false;
      if (ok) {
        _locallyCleared = true;
        _filter = LogsLevelFilter.all;
        _feedback = logsClearedMessage;
        _feedbackIsError = false;
      } else {
        _feedback = logsClearFailedMessage;
        _feedbackIsError = true;
      }
    });
    if (ok) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _switchFocusNode.requestFocus();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    final width = MediaQuery.sizeOf(context).width;
    final double horizontal;
    final double maxWidth;
    if (width >= 1200) {
      horizontal = 20;
      maxWidth = 420;
    } else if (width >= 600) {
      horizontal = 30;
      maxWidth = 640;
    } else if (width < 360) {
      horizontal = 16;
      maxWidth = double.infinity;
    } else {
      horizontal = 20;
      maxWidth = double.infinity;
    }

    final events = _sourceEvents;
    final storage = _effectiveStorage;
    final filteredEvents = events
        .where((event) => _filter.matches(event.level))
        .toList(growable: false);
    final exportSupported = _exportSupported;

    return Scaffold(
      key: LogsPage.pageKey,
      backgroundColor: palette.paper,
      appBar: AppBar(
        backgroundColor: palette.paper,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        automaticallyImplyLeading: false,
        leading: widget.onBack == null
            ? null
            : BackButton(
                key: LogsPage.backKey,
                color: palette.ink,
                onPressed: widget.onBack,
              ),
        title: Text(
          '日志与诊断',
          style: _serif(palette, size: 20, weight: FontWeight.w700),
        ),
      ),
      body: SafeArea(
        top: false,
        child: Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth),
            child: ListView(
              padding: EdgeInsets.fromLTRB(horizontal, 12, horizontal, 24),
              children: <Widget>[
                _buildRecordCard(palette),
                _buildStorageSummary(palette, storage),
                const SizedBox(height: 4),
                _buildEventsHeader(palette, filteredEvents.length),
                const SizedBox(height: 10),
                _buildFilters(palette),
                if (filteredEvents.isEmpty)
                  _buildEmpty(palette)
                else
                  Column(
                    key: LogsPage.eventsListKey,
                    children: <Widget>[
                      for (var i = 0; i < filteredEvents.length; i++)
                        _EventRow(
                          key: ValueKey<String>('logs-event-$i'),
                          event: filteredEvents[i],
                          palette: palette,
                        ),
                    ],
                  ),
                const SizedBox(height: 16),
                Text(
                  '筛选仅影响列表。导出和清空均针对本机全部诊断记录。',
                  key: LogsPage.scopeHintKey,
                  style: _sans(palette, size: 12, color: palette.muted),
                ),
                if (!exportSupported) ...<Widget>[
                  const SizedBox(height: 10),
                  Container(
                    key: LogsPage.platformHintKey,
                    padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                    decoration: BoxDecoration(
                      color: palette.soft,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      logsExportUnsupportedMessage,
                      style: _sans(
                        palette,
                        size: 12,
                        color: palette.errorInk,
                      ).copyWith(height: 1.5),
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                _buildActions(palette),
                if (_feedback != null) ...<Widget>[
                  const SizedBox(height: 12),
                  Semantics(
                    liveRegion: true,
                    child: Container(
                      key: LogsPage.feedbackKey,
                      width: double.infinity,
                      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                      decoration: BoxDecoration(
                        color: _feedbackIsError
                            ? palette.soft
                            : palette.greenSoft,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        _feedback!,
                        style: _sans(
                          palette,
                          size: 13,
                          color: _feedbackIsError
                              ? palette.errorInk
                              : palette.green,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildRecordCard(ModuPalette palette) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
      decoration: BoxDecoration(
        color: palette.hero,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 4,
            children: <Widget>[
              Text(
                '本地诊断记录',
                style: _serif(palette, size: 17, weight: FontWeight.w700),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    _recording ? '已开启' : '已关闭',
                    key: LogsPage.recordingStateKey,
                    style: _sans(palette, size: 13, color: palette.muted),
                  ),
                  const SizedBox(width: 4),
                  Semantics(
                    label: '本地诊断记录',
                    child: Switch(
                      key: LogsPage.recordingSwitchKey,
                      focusNode: _switchFocusNode,
                      value: _recording,
                      onChanged: _savingRecording
                          ? null
                          : (value) => unawaited(_setRecording(value)),
                    ),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '开启后仅在本机保存普通与异常事件，最多保留 7 天，不自动上传。'
            '关闭后停止新增，保留已有记录。',
            style: _sans(palette, size: 13, color: palette.text),
          ),
        ],
      ),
    );
  }

  Widget _buildStorageSummary(ModuPalette palette, LogsStorageSummary storage) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 12, 2, 4),
      child: Wrap(
        spacing: 8,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: <Widget>[
          Text(
            '本机诊断目录 · ${storage.fileCount} 个文件 · '
            '${_formatBytes(storage.totalBytes)}',
            key: LogsPage.storageSummaryKey,
            style: _sans(palette, size: 12, color: palette.muted),
          ),
          Text(
            '队列丢弃 ${storage.droppedQueue} 条 · '
            '无效丢弃 ${storage.droppedInvalid} 条 · '
            '启动前丢弃 ${storage.droppedPreBootstrap} 条',
            key: LogsPage.droppedSummaryKey,
            style: _sans(palette, size: 12, color: palette.muted),
          ),
        ],
      ),
    );
  }

  Widget _buildEventsHeader(ModuPalette palette, int count) {
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 8,
      runSpacing: 2,
      children: <Widget>[
        Text(
          '最近事件',
          style: _serif(palette, size: 16, weight: FontWeight.w700),
        ),
        Semantics(
          liveRegion: true,
          child: Text(
            '共 $count 条',
            key: LogsPage.eventsCountKey,
            style: _sans(palette, size: 12, color: palette.muted),
          ),
        ),
      ],
    );
  }

  Widget _buildFilters(ModuPalette palette) {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: palette.soft,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Wrap(
        spacing: 4,
        runSpacing: 4,
        children: <Widget>[
          for (final filter in LogsLevelFilter.values)
            _LevelFilterButton(
              key: LogsPage.filterKey(filter),
              label: filter.label,
              selected: _filter == filter,
              palette: palette,
              onTap: () {
                if (_filter == filter) return;
                setState(() => _filter = filter);
              },
            ),
        ],
      ),
    );
  }

  Widget _buildEmpty(ModuPalette palette) {
    final filtered = _filter != LogsLevelFilter.all;
    final title = filtered ? '没有符合筛选的事件' : '暂无诊断记录';
    final hint = filtered
        ? '选择「全部」查看其他级别。'
        : _recording
        ? '下次出现事件时会列在这里。'
        : '如需排查问题，请先开启记录，再复现问题。';
    return Padding(
      key: LogsPage.emptyKey,
      padding: const EdgeInsets.fromLTRB(12, 34, 12, 30),
      child: Column(
        children: <Widget>[
          Icon(Icons.receipt_long_outlined, size: 30, color: palette.muted),
          const SizedBox(height: 10),
          Text(
            title,
            key: LogsPage.emptyTitleKey,
            textAlign: TextAlign.center,
            style: _serif(palette, size: 14, weight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          Text(
            hint,
            key: LogsPage.emptyHintKey,
            textAlign: TextAlign.center,
            style: _sans(palette, size: 12, color: palette.muted),
          ),
        ],
      ),
    );
  }

  Widget _buildActions(ModuPalette palette) {
    final canExport = _canExport;
    final canClear = _canClear;
    return Row(
      children: <Widget>[
        Expanded(
          flex: 3,
          child: FilledButton(
            key: LogsPage.exportButtonKey,
            onPressed: canExport ? () => unawaited(_confirmExport()) : null,
            style: FilledButton.styleFrom(
              backgroundColor: palette.green,
              foregroundColor: palette.onGreen,
              minimumSize: const Size.fromHeight(46),
              padding: const EdgeInsets.symmetric(horizontal: 12),
            ),
            child: Text(_exporting ? '正在导出…' : '导出诊断包'),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          flex: 2,
          child: OutlinedButton(
            key: LogsPage.clearButtonKey,
            onPressed: canClear ? () => unawaited(_confirmClear()) : null,
            style: OutlinedButton.styleFrom(
              foregroundColor: palette.errorInk,
              side: BorderSide(
                color: canClear ? palette.errorInk : palette.line,
              ),
              minimumSize: const Size.fromHeight(46),
              padding: const EdgeInsets.symmetric(horizontal: 12),
            ),
            child: Text(_clearing ? '正在清空…' : '清空记录'),
          ),
        ),
      ],
    );
  }
}

class _LevelFilterButton extends StatelessWidget {
  const _LevelFilterButton({
    super.key,
    required this.label,
    required this.selected,
    required this.palette,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final ModuPalette palette;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: '按级别筛选：$label',
      excludeSemantics: true,
      child: Material(
        color: selected ? palette.green : Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: Center(
                child: Text(
                  label,
                  style: _sans(
                    palette,
                    size: 13,
                    weight: FontWeight.w600,
                    color: selected ? palette.onGreen : palette.green,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _EventRow extends StatelessWidget {
  const _EventRow({super.key, required this.event, required this.palette});

  final LogEventSummary event;
  final ModuPalette palette;

  @override
  Widget build(BuildContext context) {
    final local = event.timestamp.toLocal();
    final time =
        '${_pad2(local.hour)}:${_pad2(local.minute)}:${_pad2(local.second)}';
    final date = '${local.month} 月 ${local.day} 日';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 11),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: palette.line)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: <Widget>[
          SizedBox(
            width: 76,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  time,
                  style: _sans(palette, size: 14, color: palette.text),
                ),
                const SizedBox(height: 2),
                Text(
                  date,
                  style: _sans(palette, size: 12, color: palette.muted),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  _eventLabel(event.code),
                  style: _serif(palette, size: 14, weight: FontWeight.w700),
                ),
                const SizedBox(height: 2),
                Text(
                  event.code.wireName,
                  style: _mono(palette, size: 13, color: palette.ink),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          _LevelBadge(level: event.level, palette: palette),
        ],
      ),
    );
  }
}

class _LevelBadge extends StatelessWidget {
  const _LevelBadge({required this.level, required this.palette});

  final LogLevel level;
  final ModuPalette palette;

  @override
  Widget build(BuildContext context) {
    final Color background;
    final Color foreground;
    final Color? border;
    switch (level) {
      case LogLevel.info:
        background = palette.greenSoft;
        foreground = palette.green;
        border = null;
      case LogLevel.warn:
        background = palette.accentSoft;
        foreground = palette.ink;
        border = null;
      case LogLevel.error:
        background = Colors.transparent;
        foreground = palette.errorInk;
        border = palette.errorInk;
      case LogLevel.fatal:
        background = palette.errorInk;
        foreground = palette.onGreen;
        border = null;
      case LogLevel.debug:
        background = palette.soft;
        foreground = palette.muted;
        border = null;
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(6),
        border: border == null ? null : Border.all(color: border),
      ),
      child: Text(
        _levelLabel(level),
        style: _sans(
          palette,
          size: 12,
          weight: FontWeight.w600,
          color: foreground,
        ),
      ),
    );
  }
}

class _ExportConfirmDialog extends StatelessWidget {
  const _ExportConfirmDialog({
    required this.palette,
    required this.recordCount,
  });

  final ModuPalette palette;
  final int recordCount;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      key: LogsPage.exportDialogKey,
      backgroundColor: palette.surface,
      surfaceTintColor: Colors.transparent,
      scrollable: true,
      title: Text(
        '导出诊断包？',
        style: _serif(palette, size: 19, weight: FontWeight.w700),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            '将本机全部 $recordCount 条记录和统计信息保存为一个 UTF-8 JSON 文件，不限当前筛选级别。',
            style: _sans(palette, size: 14, color: palette.text),
          ),
          const SizedBox(height: 14),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            decoration: BoxDecoration(
              color: palette.paper,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  '普通与异常事件',
                  style: _serif(palette, size: 13, weight: FontWeight.w700),
                ),
                const SizedBox(height: 3),
                Text(
                  '时间、级别、模块、事件码，以及适用的请求或任务编号、状态码、'
                  '耗时、重试次数和错误类别。',
                  style: _sans(
                    palette,
                    size: 13,
                    color: palette.muted,
                  ).copyWith(height: 1.5),
                ),
                const SizedBox(height: 10),
                Text(
                  '版本与统计',
                  style: _serif(palette, size: 13, weight: FontWeight.w700),
                ),
                const SizedBox(height: 3),
                Text(
                  '应用版本、平台、格式版本、生成时间、文件数、事件数和丢弃统计。',
                  style: _sans(
                    palette,
                    size: 13,
                    color: palette.muted,
                  ).copyWith(height: 1.5),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Text(
            '导出前会再次检查字段。文件不含网址、路径、请求头、正文、账号凭据、'
            '书名、书源内容、异常原文或堆栈。',
            style: _sans(
              palette,
              size: 13,
              color: palette.text,
            ).copyWith(height: 1.5),
          ),
          const SizedBox(height: 10),
          Text(
            '仅保存到你选择的位置，不会自动发送。时间和平台信息可能透露使用习惯，'
            '请只分享给可信的人。',
            style: _sans(
              palette,
              size: 13,
              color: palette.green,
            ).copyWith(height: 1.5),
          ),
        ],
      ),
      actions: <Widget>[
        TextButton(
          key: LogsPage.exportCancelKey,
          autofocus: true,
          onPressed: () => Navigator.of(context).pop(false),
          style: TextButton.styleFrom(foregroundColor: palette.green),
          child: const Text('取消'),
        ),
        FilledButton(
          key: LogsPage.exportConfirmKey,
          onPressed: () => Navigator.of(context).pop(true),
          style: FilledButton.styleFrom(
            backgroundColor: palette.green,
            foregroundColor: palette.onGreen,
          ),
          child: const Text('确认导出'),
        ),
      ],
    );
  }
}

class _ClearConfirmDialog extends StatelessWidget {
  const _ClearConfirmDialog({
    required this.palette,
    required this.recordCount,
  });

  final ModuPalette palette;
  final int recordCount;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      key: LogsPage.clearDialogKey,
      backgroundColor: palette.surface,
      surfaceTintColor: Colors.transparent,
      scrollable: true,
      title: Text(
        '清空全部诊断记录？',
        style: _serif(palette, size: 19, weight: FontWeight.w700),
      ),
      content: Text(
        '将删除本机全部 $recordCount 条普通与异常记录，无法恢复。记录开关、书架、下载和已导出的文件不受影响。',
        style: _sans(palette, size: 14, color: palette.text),
      ),
      actions: <Widget>[
        TextButton(
          key: LogsPage.clearCancelKey,
          autofocus: true,
          onPressed: () => Navigator.of(context).pop(false),
          style: TextButton.styleFrom(foregroundColor: palette.green),
          child: const Text('取消'),
        ),
        FilledButton(
          key: LogsPage.clearConfirmKey,
          onPressed: () => Navigator.of(context).pop(true),
          style: FilledButton.styleFrom(
            backgroundColor: palette.errorInk,
            foregroundColor: palette.onGreen,
          ),
          child: const Text('确认清空'),
        ),
      ],
    );
  }
}

bool _sameEventList(List<LogEventSummary> a, List<LogEventSummary> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

String _pad2(int value) => value.toString().padLeft(2, '0');

String _trimBytes(double value) {
  final fixed = value.toStringAsFixed(1);
  return fixed.endsWith('.0') ? fixed.substring(0, fixed.length - 2) : fixed;
}

/// 字节数格式化：`0 B` / `1023 B` / `86.4 MiB` / `512 MiB` / `1 GiB`。
String _formatBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  const int kib = 1024;
  const int mib = 1024 * 1024;
  const int gib = 1024 * 1024 * 1024;
  if (bytes < kib) return '$bytes B';
  if (bytes < mib) return '${_trimBytes(bytes / kib)} KiB';
  if (bytes < gib) return '${_trimBytes(bytes / mib)} MiB';
  return '${_trimBytes(bytes / gib)} GiB';
}

String _levelLabel(LogLevel level) => switch (level) {
  LogLevel.debug => '调试',
  LogLevel.info => '信息',
  LogLevel.warn => '警告',
  LogLevel.error => '错误',
  LogLevel.fatal => '致命',
};

String _eventLabel(LogCode code) => switch (code) {
  LogCode.appStarted => '应用启动',
  LogCode.bootFailed => '启动失败',
  LogCode.httpCompleted => '请求结束',
  LogCode.sourceFailed => '书源失败',
  LogCode.parseFailed => '解析失败',
  LogCode.jsFailed => '脚本执行失败',
  LogCode.uiStall => '界面卡顿',
  LogCode.unhandledError => '未捕获异常',
};

TextStyle _sans(
  ModuPalette palette, {
  double size = 14,
  FontWeight weight = FontWeight.w400,
  Color? color,
}) {
  return TextStyle(
    fontFamily: kShelfSansFallback.first,
    fontFamilyFallback: kShelfSansFallback,
    fontSize: size,
    fontWeight: weight,
    color: color ?? palette.text,
    height: 1.4,
  );
}

TextStyle _serif(
  ModuPalette palette, {
  double size = 16,
  FontWeight weight = FontWeight.w700,
  Color? color,
}) {
  return TextStyle(
    fontFamily: kReaderSerifFallback.first,
    fontFamilyFallback: kReaderSerifFallback,
    fontSize: size,
    fontWeight: weight,
    color: color ?? palette.ink,
    height: 1.3,
  );
}

TextStyle _mono(ModuPalette palette, {double size = 13, Color? color}) {
  return TextStyle(
    fontFamily: 'Consolas',
    fontFamilyFallback: const <String>['Courier New', 'monospace'],
    fontSize: size,
    fontWeight: FontWeight.w500,
    color: color ?? palette.ink,
    height: 1.4,
  );
}
