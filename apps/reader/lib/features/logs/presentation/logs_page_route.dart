/// 「日志与诊断」页面路由接线（P2 · C3）：把真实数据与动作注入 [LogsPage]。
///
/// 本文件只做接线，不改日志协议、不改偏好写入语义：
/// - 记录开关：`<supportDir>/logs/preferences.json` 经 [LogPreferences] 读写；
///   持久化成功后经 [_BootstrapRecordingController] 调用
///   [LoggingBootstrap.setEnabled] 立即启停当前会话的落盘器（写入失败时不调用，
///   界面与运行状态保持原值）；未注入本地日志引导时退回
///   [LogPreferencesRecordingController]，只写偏好；
/// - 事件与统计：经 [LogExporter] 读取 `logs/` 与 `logs/crash/` 的现存事件文件并
///   二次白名单校验后转为 [LogEventSummary]；丢弃计数取统一 logger 的落盘端
///   （[RollingLogSink.droppedQueue]/[RollingLogSink.droppedInvalid]）与
///   [LoggingBootstrap.droppedPreBootstrap]；
/// - 导出：先 `bootstrap.flush()` 落盘已入队事件，再由 [LogExporter] 重建诊断包，
///   交给 [LogExportSaver] 保存（平台门禁与取消/失败由 saver 处理）；
/// - 清空：只清本模块命名匹配的事件文件（[RollingLogSink.clear] 同一实现与边界），
///   不动偏好与其它文件，随后重读快照刷新页面；[RollingLogSink.clear] 返回
///   真实成败（目录校验失败、删除失败或仍有残留即为失败），失败原样透传给页面
///   显示固定失败提示，绝不把失败当成功；
/// - 页面不展示原始文件、路径、URL 或堆栈（仅白名单字段与计数）。
///
/// 统一 logger 由入口（`main.dart` 的 `ReaderEntryLogging`）独占生命周期：本文件
/// 不 `close`、不写偏好授权，只在开关持久化成功后按授权调用
/// [LoggingBootstrap.setEnabled] 启停当前会话落盘，并在导出前 `flush`。未注入
/// 本地日志引导（如测试中的 NoopLogger）时，开关只写偏好，统计按 0 计，事件与
/// 清空仍直接读/清支持目录。
library;

import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart'
    show getApplicationSupportDirectory;

import '../../../app/logging_bootstrap.dart';
import '../../../core/logging/app_logger.dart';
import '../../../core/logging/log_event.dart';
import '../../../core/logging/log_export_saver.dart';
import '../../../core/logging/log_exporter.dart';
import '../../../core/logging/log_preferences.dart';
import '../../../core/logging/rolling_log_sink.dart';
import '../../../core/platform/platform_capabilities.dart';
import '../../../core/platform/platform_id.dart';
import '../../reader/presentation/reader_theme.dart';
import 'logs_page.dart';

/// 本模块事件文件命名（事件契约 §1：`logs/` 根 `app-*.jsonl`、`logs/crash/`
/// `crash-*.jsonl`），与 [RollingLogSink]/[LogExporter] 的匹配规则一致。
final RegExp _appEventFilePattern = RegExp(
  r'^app-\d{8}-\d{6}-\d{3}\.jsonl$',
);
final RegExp _crashEventFilePattern = RegExp(
  r'^crash-\d{8}-\d{6}-\d{3}\.jsonl$',
);

/// 以独立路由打开「日志与诊断」页（返回时 `Future` 完成）。
///
/// [logger] 传统一 logger（生产为 `AppServices.logger`，即 [LoggingBootstrap]）；
/// [appVersion] 为 `x.y.z+b` 形式的版本号，未知时诊断包省略该键；
/// [capabilities] 缺省 [PlatformCapabilities.current]；[saver] 与
/// [supportDirProvider] 可注入（测试替身），生产缺省分别为真实保存器与
/// `getApplicationSupportDirectory`。
Future<void> openLogsPage(
  BuildContext context, {
  AppLogger? logger,
  String? appVersion,
  PlatformCapabilities? capabilities,
  LogExportSaver? saver,
  Future<Directory> Function()? supportDirProvider,
}) {
  return Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      builder: (_) => LogsPageRoute(
        logger: logger,
        appVersion: appVersion,
        capabilities: capabilities,
        saver: saver,
        supportDirProvider: supportDirProvider,
      ),
    ),
  );
}

/// 「日志与诊断」路由页：读取真实记录后渲染 [LogsPage]，并注入导出/清空动作。
class LogsPageRoute extends StatefulWidget {
  const LogsPageRoute({
    super.key,
    this.logger,
    this.appVersion,
    this.capabilities,
    this.saver,
    this.supportDirProvider,
  });

  /// 统一 logger；为 [LoggingBootstrap] 时读取落盘端与丢弃统计，在导出前 flush，
  /// 并在记录开关切换时立即启停当前会话的落盘器。
  final AppLogger? logger;

  /// 应用版本（`x.y.z+b`）；未知或非法时诊断包省略 `appVersion`。
  final String? appVersion;

  /// 平台能力位；缺省 [PlatformCapabilities.current]（导出唯一门禁）。
  final PlatformCapabilities? capabilities;

  /// 保存器；缺省按能力位构造 [LogExportSaver]（真实 `file_picker.saveFile`）。
  final LogExportSaver? saver;

  /// 应用支持目录读取回调；缺省 `getApplicationSupportDirectory`。
  final Future<Directory> Function()? supportDirProvider;

  /// 读取中占位（尚未拿到支持目录与快照，不显示任何事件内容）。
  static const ValueKey<String> loadingKey = ValueKey<String>(
    'logs-page-loading',
  );

  /// 支持目录不可用时的占位说明。
  static const ValueKey<String> unavailableKey = ValueKey<String>(
    'logs-page-unavailable',
  );

  @override
  State<LogsPageRoute> createState() => _LogsPageRouteState();
}

class _LogsPageRouteState extends State<LogsPageRoute> {
  LoggingBootstrap? get _bootstrap {
    final logger = widget.logger;
    return logger is LoggingBootstrap ? logger : null;
  }

  PlatformCapabilities get _capabilities =>
      widget.capabilities ?? PlatformCapabilities.current;

  Directory? _logDirectory;
  Directory? _crashDirectory;
  LogPreferences? _preferences;
  List<LogEventSummary> _events = const <LogEventSummary>[];
  LogsStorageSummary _storage = const LogsStorageSummary();
  bool _unavailable = false;

  @override
  void initState() {
    super.initState();
    unawaited(_reload());
  }

  /// 读支持目录、授权偏好、现存事件与统计（只读，不写任何文件）。
  Future<void> _reload() async {
    final Directory supportDir;
    try {
      supportDir = await (widget.supportDirProvider ??
          getApplicationSupportDirectory)();
    } on Object {
      if (!mounted) return;
      setState(() {
        _unavailable = true;
      });
      return;
    }
    final logDirectory = Directory(
      _joinPath(supportDir.path, LogPreferences.directoryName),
    );
    final crashDirectory = Directory(_joinPath(logDirectory.path, 'crash'));
    final preferences = LogPreferences(supportDir: supportDir);
    await preferences.load();
    final exporter = _buildExporter(logDirectory, crashDirectory);
    final package = await exporter.export();
    final events = <LogEventSummary>[];
    for (final raw in package.events) {
      try {
        events.add(LogEventSummary.fromEvent(LogEvent.fromJson(raw)));
      } on Object {
        // 导出器已按同一白名单重建；个别异常行跳过，不外泄原始内容。
      }
    }
    final totalBytes =
        await _sumEventBytes(logDirectory, _appEventFilePattern) +
        await _sumEventBytes(crashDirectory, _crashEventFilePattern);
    if (!mounted) return;
    setState(() {
      _unavailable = false;
      _logDirectory = logDirectory;
      _crashDirectory = crashDirectory;
      _preferences = preferences;
      _events = events;
      _storage = LogsStorageSummary(
        fileCount: package.counts.files,
        totalBytes: totalBytes,
        droppedQueue: package.counts.droppedQueue,
        droppedInvalid: package.counts.droppedInvalid,
        droppedPreBootstrap: package.counts.droppedPreBootstrap,
      );
    });
  }

  /// 按当前落盘端统计构建导出器（`counts` 口径见事件契约 §8）。
  LogExporter _buildExporter(
    Directory logDirectory,
    Directory crashDirectory,
  ) {
    final bootstrap = _bootstrap;
    final sink = bootstrap?.sink;
    return LogExporter(
      logDirectory: logDirectory,
      crashDirectory: crashDirectory,
      platform: _logPlatformOf(_capabilities.platform),
      appVersion: widget.appVersion,
      sinkDroppedQueue: sink?.droppedQueue ?? 0,
      sinkDroppedInvalid: sink?.droppedInvalid ?? 0,
      preBootstrapDropped: bootstrap?.droppedPreBootstrap ?? 0,
      countEventFiles: sink?.countEventFiles,
    );
  }

  /// 导出：flush 已入队事件 → 重建诊断包 → 保存；取消不提示，失败固定错误码。
  Future<LogsExportOutcome> _export() async {
    final logDirectory = _logDirectory;
    final crashDirectory = _crashDirectory;
    if (logDirectory == null || crashDirectory == null) {
      return LogsExportOutcome.failed;
    }
    try {
      await _bootstrap?.flush();
    } on Object {
      // 落盘失败不影响导出已落盘的部分；结果仍由保存器决定。
    }
    final package = await _buildExporter(
      logDirectory,
      crashDirectory,
    ).export();
    final saver = widget.saver ?? LogExportSaver(capabilities: _capabilities);
    final result = await saver.save(package.toBytes());
    return switch (result.status) {
      LogExportSaveStatus.saved => LogsExportOutcome.saved,
      LogExportSaveStatus.cancelled => LogsExportOutcome.cancelled,
      LogExportSaveStatus.failed ||
      LogExportSaveStatus.disabled => LogsExportOutcome.failed,
    };
  }

  /// 清空：只删本模块命名匹配的事件文件，随后重读快照刷新页面。
  /// 返回 [RollingLogSink.clear] 的真实成败（失败透传，不吞错、不报成功）。
  Future<bool> _clear() async {
    final logDirectory = _logDirectory;
    final crashDirectory = _crashDirectory;
    if (logDirectory == null || crashDirectory == null) return false;
    final bootstrap = _bootstrap;
    final sink = bootstrap?.sink;
    var ok = false;
    try {
      if (sink != null) {
        // 先把已入队事件落盘，再清空；清空实现与边界由 sink 统一提供。
        try {
          await bootstrap?.flush();
        } on Object {
          // 落盘失败不阻断清空；清空只按现存匹配文件处理。
        }
        ok = await sink.clear();
      } else {
        // 未启用落盘（OFF）：直接按同一实现与边界清既有事件文件。
        final scratch = RollingLogSink(
          logDirectory: logDirectory,
          crashDirectory: crashDirectory,
          supportDirectory: logDirectory.parent,
        );
        ok = await scratch.clear();
      }
    } on Object {
      ok = false;
    }
    await _reload();
    return ok;
  }

  void _back() {
    final navigator = Navigator.of(context);
    if (navigator.canPop()) navigator.maybePop();
  }

  @override
  Widget build(BuildContext context) {
    final preferences = _preferences;
    if (preferences == null) {
      final palette = ModuPalette.of(context);
      return Scaffold(
        backgroundColor: palette.paper,
        appBar: AppBar(
          backgroundColor: palette.paper,
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          scrolledUnderElevation: 0,
          automaticallyImplyLeading: false,
          leading: BackButton(
            key: LogsPage.backKey,
            color: palette.ink,
            onPressed: _back,
          ),
          title: Text(
            '日志与诊断',
            style: TextStyle(
              fontFamilyFallback: kReaderSerifFallback,
              fontFamily: kReaderSerifFallback.first,
              fontSize: 20,
              fontWeight: FontWeight.w700,
              color: palette.ink,
              height: 1.3,
            ),
          ),
        ),
        body: SafeArea(
          top: false,
          child: Center(
            child: _unavailable
                ? Padding(
                    key: LogsPageRoute.unavailableKey,
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      '本地诊断目录不可用，无法读取诊断记录。',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontFamily: kShelfSansFallback.first,
                        fontFamilyFallback: kShelfSansFallback,
                        fontSize: 13,
                        color: palette.muted,
                        height: 1.5,
                      ),
                    ),
                  )
                : Padding(
                    key: LogsPageRoute.loadingKey,
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      '正在读取本机诊断记录…',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontFamily: kShelfSansFallback.first,
                        fontFamilyFallback: kShelfSansFallback,
                        fontSize: 13,
                        color: palette.muted,
                        height: 1.5,
                      ),
                    ),
                  ),
          ),
        ),
      );
    }
    final bootstrap = _bootstrap;
    return LogsPage(
      recordingController: bootstrap == null
          ? LogPreferencesRecordingController(preferences)
          : _BootstrapRecordingController(preferences, bootstrap),
      events: _events,
      storage: _storage,
      capabilities: _capabilities,
      onExport: _export,
      onClear: _clear,
      onBack: _back,
    );
  }
}

/// 记录开关的运行时适配：先经 [LogPreferences] 持久化授权，成功后立即调用
/// [LoggingBootstrap.setEnabled] 启停当前会话落盘器并校验其返回值；持久化失败
/// 返回 false 且不触碰运行状态；运行时启停未达到请求状态（返回值与请求不一致或
/// 抛出）时回滚刚写入的偏好并返回 false，使界面、偏好与运行状态保持一致。
class _BootstrapRecordingController implements LogsRecordingController {
  _BootstrapRecordingController(this._preferences, this._bootstrap);

  final LogPreferences _preferences;
  final LoggingBootstrap _bootstrap;

  @override
  bool get recording => _preferences.recording;

  @override
  Future<bool> setRecording(bool enabled) async {
    final bool saved;
    try {
      saved = await _preferences.setRecording(enabled);
    } on Object {
      return false;
    }
    if (!saved) return false;
    bool running;
    try {
      running = await _bootstrap.setEnabled(enabled);
    } on Object {
      running = !enabled;
    }
    if (running != enabled) {
      // 运行时切换未生效：回滚偏好，避免「界面显示保存失败但重启后被开启」。
      try {
        await _preferences.setRecording(!enabled);
      } on Object {
        // 回滚失败：偏好保留新值，本次仍返回 false（下次启动按偏好恢复）。
      }
      return false;
    }
    return true;
  }
}

/// 日志平台枚举：取能力矩阵的归一化平台（不另用平台名绕过能力位）。
LogPlatform _logPlatformOf(PlatformId platform) => switch (platform) {
  PlatformId.android => LogPlatform.android,
  PlatformId.ios => LogPlatform.ios,
  PlatformId.windows => LogPlatform.windows,
  PlatformId.macos => LogPlatform.macos,
  PlatformId.linux => LogPlatform.linux,
  PlatformId.ohos => LogPlatform.harmonyos,
  PlatformId.unknown => LogPlatform.unknown,
};

/// 统计目录下本模块命名匹配的现存普通文件字节数（不跟随符号链接）。
Future<int> _sumEventBytes(Directory directory, RegExp pattern) async {
  var total = 0;
  try {
    final dirType = await FileSystemEntity.type(
      directory.path,
      followLinks: false,
    );
    if (dirType != FileSystemEntityType.directory) return 0;
    await for (final entity in directory.list(followLinks: false)) {
      final normalized = entity.path.replaceAll('\\', '/');
      final name = normalized.substring(normalized.lastIndexOf('/') + 1);
      if (!_fullMatch(pattern, name)) continue;
      final entityType = await FileSystemEntity.type(
        entity.path,
        followLinks: false,
      );
      if (entityType != FileSystemEntityType.file) continue;
      try {
        total += await File(entity.path).length();
      } on Object {
        // 读取失败：跳过该文件。
      }
    }
  } on Object {
    // 目录不可读：按 0 计。
  }
  return total;
}

String _joinPath(String base, String child) {
  final separator = Platform.pathSeparator;
  final endsWithSeparator =
      base.endsWith(separator) || base.endsWith('/') || base.endsWith('\\');
  return endsWithSeparator ? '$base$child' : '$base$separator$child';
}

/// 完整匹配整个字符串（而非仅前缀匹配）。
bool _fullMatch(RegExp pattern, String value) {
  final match = pattern.firstMatch(value);
  return match != null && match.end == value.length;
}
