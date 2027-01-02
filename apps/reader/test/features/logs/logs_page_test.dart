/// 日志与诊断页组件测试（P2 · C2b）：
/// - 记录开关默认 OFF、保存中禁用、成功切换、失败与异常保持；
/// - 级别筛选只影响列表（「全部」隐藏 debug），导出/清空仍针对全部记录；
/// - 空态文案随开关与筛选变化；
/// - 导出确认（取消/确认/失败重试）、清空二次确认（取消/确认/失败）；
/// - 平台门禁 `diagnosticsSave` 非 available 时禁用导出并显示固定说明；
/// - 未注入回调、无记录时按钮禁用。
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/logging/log_event.dart';
import 'package:legado_cross/core/platform/platform_capabilities.dart';
import 'package:legado_cross/core/platform/platform_id.dart';
import 'package:legado_cross/features/logs/presentation/logs_page.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:material_ui/material_ui.dart';

/// 可编程的记录开关控制器：成功/失败/抛异常，或经 [gate] 挂起保存。
class _FakeRecordingController implements LogsRecordingController {
  _FakeRecordingController({this.recording = false, this.succeed = true});

  @override
  bool recording;
  bool succeed;
  bool throwOnSave = false;
  Completer<bool>? gate;
  final List<bool> calls = <bool>[];

  @override
  Future<bool> setRecording(bool enabled) async {
    calls.add(enabled);
    final pending = gate;
    if (pending != null) {
      final ok = await pending.future;
      if (ok) recording = enabled;
      return ok;
    }
    if (throwOnSave) throw StateError('save failed');
    if (!succeed) return false;
    recording = enabled;
    return true;
  }
}

LogEventSummary _summary({
  required LogLevel level,
  required LogModule module,
  required LogCode code,
  required int minute,
}) {
  return LogEventSummary(
    timestamp: DateTime.utc(2027, 1, 2, 9, minute),
    level: level,
    module: module,
    code: code,
  );
}

final LogEventSummary _infoEvent = _summary(
  level: LogLevel.info,
  module: LogModule.app,
  code: LogCode.appStarted,
  minute: 30,
);
final LogEventSummary _debugEvent = _summary(
  level: LogLevel.debug,
  module: LogModule.http,
  code: LogCode.httpCompleted,
  minute: 31,
);
final LogEventSummary _warnEvent = _summary(
  level: LogLevel.warn,
  module: LogModule.performance,
  code: LogCode.uiStall,
  minute: 32,
);
final LogEventSummary _errorEvent = _summary(
  level: LogLevel.error,
  module: LogModule.bootstrap,
  code: LogCode.bootFailed,
  minute: 33,
);
final LogEventSummary _fatalEvent = _summary(
  level: LogLevel.fatal,
  module: LogModule.app,
  code: LogCode.unhandledError,
  minute: 34,
);
final List<LogEventSummary> _allLevels = <LogEventSummary>[
  _infoEvent,
  _debugEvent,
  _warnEvent,
  _errorEvent,
  _fatalEvent,
];

PlatformCapabilities _caps(PlatformId platform) =>
    PlatformCapabilities.forPlatform(platform);

LogsPage _page({
  LogsRecordingController? controller,
  List<LogEventSummary> events = const <LogEventSummary>[],
  LogsStorageSummary storage = const LogsStorageSummary(),
  PlatformCapabilities? capabilities,
  Future<LogsExportOutcome> Function()? onExport,
  Future<bool> Function()? onClear,
  VoidCallback? onBack,
}) {
  return LogsPage(
    recordingController: controller ?? _FakeRecordingController(),
    events: events,
    storage: storage,
    capabilities: capabilities ?? _caps(PlatformId.android),
    onExport: onExport,
    onClear: onClear,
    onBack: onBack,
  );
}

/// 挂载日志页：统一窄桌面视口（高度足够让列表与底部按钮同屏可见）。
Future<void> _pumpLogs(WidgetTester tester, LogsPage page) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(800, 1600);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(theme: buildModuTheme(), home: page));
  await tester.pumpAndSettle();
}

String _textOf(WidgetTester tester, Key key) =>
    tester.widget<Text>(find.byKey(key)).data ?? '';

Switch _recordingSwitch(WidgetTester tester) =>
    tester.widget<Switch>(find.byKey(LogsPage.recordingSwitchKey));

bool _exportEnabled(WidgetTester tester) =>
    tester
        .widget<FilledButton>(find.byKey(LogsPage.exportButtonKey))
        .onPressed !=
    null;

bool _clearEnabled(WidgetTester tester) =>
    tester
        .widget<OutlinedButton>(find.byKey(LogsPage.clearButtonKey))
        .onPressed !=
    null;

void main() {
  group('记录开关', () {
    testWidgets('默认 OFF：开关关闭并显示「已关闭」', (tester) async {
      final controller = _FakeRecordingController();
      await _pumpLogs(tester, _page(controller: controller));

      expect(_recordingSwitch(tester).value, isFalse);
      expect(_textOf(tester, LogsPage.recordingStateKey), '已关闭');
      expect(controller.calls, isEmpty);
    });

    testWidgets('切换成功：保存期间禁用开关，完成后显示「已开启」，可再关闭', (tester) async {
      final controller = _FakeRecordingController()..gate = Completer<bool>();
      await _pumpLogs(tester, _page(controller: controller));

      await tester.tap(find.byKey(LogsPage.recordingSwitchKey));
      await tester.pump();
      expect(controller.calls, <bool>[true]);
      expect(_recordingSwitch(tester).onChanged, isNull);
      expect(_textOf(tester, LogsPage.recordingStateKey), '已关闭');

      controller.gate!.complete(true);
      await tester.pumpAndSettle();
      expect(_recordingSwitch(tester).value, isTrue);
      expect(_recordingSwitch(tester).onChanged, isNotNull);
      expect(_textOf(tester, LogsPage.recordingStateKey), '已开启');

      controller.gate = null;
      await tester.tap(find.byKey(LogsPage.recordingSwitchKey));
      await tester.pumpAndSettle();
      expect(controller.calls, <bool>[true, false]);
      expect(_recordingSwitch(tester).value, isFalse);
      expect(_textOf(tester, LogsPage.recordingStateKey), '已关闭');
      expect(find.byKey(LogsPage.feedbackKey), findsNothing);
    });

    testWidgets('切换失败：保持关闭并显示固定失败提示', (tester) async {
      final controller = _FakeRecordingController(succeed: false);
      await _pumpLogs(tester, _page(controller: controller));

      await tester.tap(find.byKey(LogsPage.recordingSwitchKey));
      await tester.pumpAndSettle();

      expect(controller.calls, <bool>[true]);
      expect(_recordingSwitch(tester).value, isFalse);
      expect(_textOf(tester, LogsPage.recordingStateKey), '已关闭');
      expect(find.byKey(LogsPage.feedbackKey), findsOneWidget);
      expect(find.text(logsRecordingFailedMessage), findsOneWidget);
    });

    testWidgets('切换抛异常：同样保持关闭并显示固定失败提示', (tester) async {
      final controller = _FakeRecordingController()..throwOnSave = true;
      await _pumpLogs(tester, _page(controller: controller));

      await tester.tap(find.byKey(LogsPage.recordingSwitchKey));
      await tester.pumpAndSettle();

      expect(_recordingSwitch(tester).value, isFalse);
      expect(_textOf(tester, LogsPage.recordingStateKey), '已关闭');
      expect(find.text(logsRecordingFailedMessage), findsOneWidget);
    });

    testWidgets('由开启切到关闭失败：保持开启并显示固定失败提示', (tester) async {
      final controller = _FakeRecordingController(
        recording: true,
        succeed: false,
      );
      await _pumpLogs(tester, _page(controller: controller));

      expect(_textOf(tester, LogsPage.recordingStateKey), '已开启');
      await tester.tap(find.byKey(LogsPage.recordingSwitchKey));
      await tester.pumpAndSettle();

      expect(controller.calls, <bool>[false]);
      expect(_recordingSwitch(tester).value, isTrue);
      expect(_textOf(tester, LogsPage.recordingStateKey), '已开启');
      expect(find.text(logsRecordingFailedMessage), findsOneWidget);
    });
  });

  group('级别筛选', () {
    const LogsStorageSummary storage = LogsStorageSummary(
      fileCount: 3,
      totalBytes: 2048,
      droppedQueue: 2,
      droppedInvalid: 1,
      droppedPreBootstrap: 4,
    );

    testWidgets('筛选只影响查看：「全部」隐藏 debug，切换级别只改列表与计数', (tester) async {
      final controller = _FakeRecordingController();
      var exportCalls = 0;
      var clearCalls = 0;
      await _pumpLogs(
        tester,
        _page(
          controller: controller,
          events: _allLevels,
          storage: storage,
          onExport: () async {
            exportCalls++;
            return LogsExportOutcome.saved;
          },
          onClear: () async {
            clearCalls++;
            return true;
          },
        ),
      );

      expect(_textOf(tester, LogsPage.eventsCountKey), '共 4 条');
      expect(find.text('APP_STARTED'), findsOneWidget);
      expect(find.text('HTTP_COMPLETED'), findsNothing);
      expect(find.text('UI_STALL'), findsOneWidget);
      expect(find.text('BOOT_FAILED'), findsOneWidget);
      expect(find.text('UNHANDLED_ERROR'), findsOneWidget);
      expect(
        _textOf(tester, LogsPage.storageSummaryKey),
        '本机诊断目录 · 3 个文件 · 2 KiB',
      );

      await tester.tap(find.byKey(LogsPage.filterKey(LogsLevelFilter.warn)));
      await tester.pumpAndSettle();
      expect(_textOf(tester, LogsPage.eventsCountKey), '共 1 条');
      expect(find.text('UI_STALL'), findsOneWidget);
      expect(find.text('APP_STARTED'), findsNothing);
      expect(find.text('HTTP_COMPLETED'), findsNothing);
      // 筛选只影响列表：摘要、「全部记录」提示与两个操作均不变。
      expect(
        _textOf(tester, LogsPage.storageSummaryKey),
        '本机诊断目录 · 3 个文件 · 2 KiB',
      );
      expect(
        _textOf(tester, LogsPage.scopeHintKey),
        '筛选仅影响列表。导出和清空均针对本机全部诊断记录。',
      );
      expect(_exportEnabled(tester), isTrue);
      expect(_clearEnabled(tester), isTrue);

      await tester.tap(find.byKey(LogsPage.filterKey(LogsLevelFilter.fatal)));
      await tester.pumpAndSettle();
      expect(_textOf(tester, LogsPage.eventsCountKey), '共 1 条');
      expect(find.text('UNHANDLED_ERROR'), findsOneWidget);
      expect(find.text('UI_STALL'), findsNothing);

      await tester.tap(find.byKey(LogsPage.filterKey(LogsLevelFilter.all)));
      await tester.pumpAndSettle();
      expect(_textOf(tester, LogsPage.eventsCountKey), '共 4 条');
      expect(find.text('APP_STARTED'), findsOneWidget);
      expect(find.text('HTTP_COMPLETED'), findsNothing);

      // 筛选不触发导出/清空，也不改动开关。
      expect(exportCalls, 0);
      expect(clearCalls, 0);
      expect(controller.calls, isEmpty);
    });

    testWidgets('筛选后导出确认层仍声明导出全部记录，取消不调用回调', (tester) async {
      var exportCalls = 0;
      await _pumpLogs(
        tester,
        _page(
          events: _allLevels,
          onExport: () async {
            exportCalls++;
            return LogsExportOutcome.saved;
          },
        ),
      );

      await tester.tap(find.byKey(LogsPage.filterKey(LogsLevelFilter.warn)));
      await tester.pumpAndSettle();
      expect(_textOf(tester, LogsPage.eventsCountKey), '共 1 条');

      await tester.tap(find.byKey(LogsPage.exportButtonKey));
      await tester.pumpAndSettle();
      expect(find.byKey(LogsPage.exportDialogKey), findsOneWidget);
      // 筛选只影响列表：确认层计数仍为本机全部记录（不含 debug）。
      expect(
        find.text(
          '将本机全部 4 条记录和统计信息保存为一个 UTF-8 JSON 文件，不限当前筛选级别。',
        ),
        findsOneWidget,
      );
      expect(exportCalls, 0);

      await tester.tap(find.byKey(LogsPage.exportCancelKey));
      await tester.pumpAndSettle();
      expect(find.byKey(LogsPage.exportDialogKey), findsNothing);
      expect(exportCalls, 0);
      expect(find.text('UI_STALL'), findsOneWidget);
      expect(_textOf(tester, LogsPage.eventsCountKey), '共 1 条');
    });

    testWidgets('仅有 debug 记录时「全部」列表为空，但仍视为有记录', (tester) async {
      await _pumpLogs(
        tester,
        _page(
          events: <LogEventSummary>[_debugEvent],
          onExport: () async => LogsExportOutcome.saved,
          onClear: () async => true,
        ),
      );

      expect(_textOf(tester, LogsPage.eventsCountKey), '共 0 条');
      expect(find.byKey(LogsPage.emptyKey), findsOneWidget);
      expect(_textOf(tester, LogsPage.emptyTitleKey), '暂无诊断记录');
      expect(find.text('HTTP_COMPLETED'), findsNothing);
      expect(_exportEnabled(tester), isTrue);
      expect(_clearEnabled(tester), isTrue);
    });
  });

  group('空态文案', () {
    testWidgets('无记录且开关关闭：提示先开启记录', (tester) async {
      await _pumpLogs(tester, _page(controller: _FakeRecordingController()));

      expect(find.byKey(LogsPage.emptyKey), findsOneWidget);
      expect(_textOf(tester, LogsPage.emptyTitleKey), '暂无诊断记录');
      expect(
        _textOf(tester, LogsPage.emptyHintKey),
        '如需排查问题，请先开启记录，再复现问题。',
      );
      expect(_textOf(tester, LogsPage.eventsCountKey), '共 0 条');
    });

    testWidgets('无记录且开关开启：提示下次出现事件会列出', (tester) async {
      await _pumpLogs(
        tester,
        _page(controller: _FakeRecordingController(recording: true)),
      );

      expect(_textOf(tester, LogsPage.emptyTitleKey), '暂无诊断记录');
      expect(_textOf(tester, LogsPage.emptyHintKey), '下次出现事件时会列在这里。');
    });

    testWidgets('有记录但筛选无匹配：提示选择「全部」', (tester) async {
      await _pumpLogs(tester, _page(events: <LogEventSummary>[_infoEvent]));

      await tester.tap(find.byKey(LogsPage.filterKey(LogsLevelFilter.fatal)));
      await tester.pumpAndSettle();
      expect(_textOf(tester, LogsPage.eventsCountKey), '共 0 条');
      expect(_textOf(tester, LogsPage.emptyTitleKey), '没有符合筛选的事件');
      expect(_textOf(tester, LogsPage.emptyHintKey), '选择「全部」查看其他级别。');

      await tester.tap(find.byKey(LogsPage.filterKey(LogsLevelFilter.all)));
      await tester.pumpAndSettle();
      expect(find.byKey(LogsPage.emptyKey), findsNothing);
      expect(find.text('APP_STARTED'), findsOneWidget);
    });
  });

  group('导出确认', () {
    testWidgets('点击导出先弹确认层，取消不调用回调', (tester) async {
      var exportCalls = 0;
      await _pumpLogs(
        tester,
        _page(
          events: <LogEventSummary>[_infoEvent],
          onExport: () async {
            exportCalls++;
            return LogsExportOutcome.saved;
          },
        ),
      );

      await tester.tap(find.byKey(LogsPage.exportButtonKey));
      await tester.pumpAndSettle();
      expect(find.byKey(LogsPage.exportDialogKey), findsOneWidget);
      expect(find.text('导出诊断包？'), findsOneWidget);
      expect(
        find.text(
          '将本机全部 1 条记录和统计信息保存为一个 UTF-8 JSON 文件，不限当前筛选级别。',
        ),
        findsOneWidget,
      );
      expect(
        find.textContaining('文件不含网址、路径、请求头、正文、账号凭据'),
        findsOneWidget,
      );
      expect(find.textContaining('请只分享给可信的人'), findsOneWidget);
      expect(exportCalls, 0);

      await tester.tap(find.byKey(LogsPage.exportCancelKey));
      await tester.pumpAndSettle();
      expect(find.byKey(LogsPage.exportDialogKey), findsNothing);
      expect(exportCalls, 0);
      expect(find.byKey(LogsPage.feedbackKey), findsNothing);
      expect(_exportEnabled(tester), isTrue);
    });

    testWidgets('确认导出后调用回调并显示已保存', (tester) async {
      var exportCalls = 0;
      await _pumpLogs(
        tester,
        _page(
          events: <LogEventSummary>[_infoEvent],
          onExport: () async {
            exportCalls++;
            return LogsExportOutcome.saved;
          },
        ),
      );

      await tester.tap(find.byKey(LogsPage.exportButtonKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(LogsPage.exportConfirmKey));
      await tester.pumpAndSettle();

      expect(exportCalls, 1);
      expect(find.byKey(LogsPage.exportDialogKey), findsNothing);
      expect(find.byKey(LogsPage.feedbackKey), findsOneWidget);
      expect(find.text(logsExportSavedMessage), findsOneWidget);
      expect(_exportEnabled(tester), isTrue);
    });

    testWidgets('导出失败显示固定错误码，再次确认可重试成功', (tester) async {
      final List<LogsExportOutcome> outcomes = <LogsExportOutcome>[
        LogsExportOutcome.failed,
        LogsExportOutcome.saved,
      ];
      var calls = 0;
      await _pumpLogs(
        tester,
        _page(
          events: <LogEventSummary>[_infoEvent],
          onExport: () async => outcomes[calls++],
        ),
      );

      await tester.tap(find.byKey(LogsPage.exportButtonKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(LogsPage.exportConfirmKey));
      await tester.pumpAndSettle();
      expect(calls, 1);
      expect(find.text(logsExportFailedMessage), findsOneWidget);
      expect(_exportEnabled(tester), isTrue);

      await tester.tap(find.byKey(LogsPage.exportButtonKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(LogsPage.exportConfirmKey));
      await tester.pumpAndSettle();
      expect(calls, 2);
      expect(find.text(logsExportSavedMessage), findsOneWidget);
    });
  });

  group('清空二次确认', () {
    const LogsStorageSummary storage = LogsStorageSummary(
      fileCount: 3,
      totalBytes: 2048,
      droppedQueue: 2,
      droppedInvalid: 1,
      droppedPreBootstrap: 4,
    );
    const String droppedText = '队列丢弃 2 条 · 无效丢弃 1 条 · 启动前丢弃 4 条';

    testWidgets('取消清空：不调用回调，摘要与列表保持不变', (tester) async {
      var clearCalls = 0;
      await _pumpLogs(
        tester,
        _page(
          events: <LogEventSummary>[_infoEvent],
          storage: storage,
          onClear: () async {
            clearCalls++;
            return true;
          },
        ),
      );

      await tester.tap(find.byKey(LogsPage.clearButtonKey));
      await tester.pumpAndSettle();
      expect(find.byKey(LogsPage.clearDialogKey), findsOneWidget);
      expect(find.text('清空全部诊断记录？'), findsOneWidget);
      expect(
        find.text('将删除本机全部 1 条普通与异常记录，无法恢复。记录开关、书架、下载和已导出的文件不受影响。'),
        findsOneWidget,
      );
      expect(
        find.textContaining('记录开关、书架、下载和已导出的文件不受影响'),
        findsOneWidget,
      );
      expect(clearCalls, 0);

      await tester.tap(find.byKey(LogsPage.clearCancelKey));
      await tester.pumpAndSettle();
      expect(find.byKey(LogsPage.clearDialogKey), findsNothing);
      expect(clearCalls, 0);
      expect(find.text('APP_STARTED'), findsOneWidget);
      expect(
        _textOf(tester, LogsPage.storageSummaryKey),
        '本机诊断目录 · 3 个文件 · 2 KiB',
      );
      expect(_textOf(tester, LogsPage.droppedSummaryKey), droppedText);
      expect(find.byKey(LogsPage.feedbackKey), findsNothing);
      expect(_clearEnabled(tester), isTrue);
    });

    testWidgets('确认清空：列表置空、文件数与占用清零、丢弃计数保留，筛选复位且焦点回开关', (
      tester,
    ) async {
      final controller = _FakeRecordingController(recording: true);
      var clearCalls = 0;
      await _pumpLogs(
        tester,
        _page(
          controller: controller,
          events: _allLevels,
          storage: storage,
          onClear: () async {
            clearCalls++;
            return true;
          },
        ),
      );

      await tester.tap(find.byKey(LogsPage.filterKey(LogsLevelFilter.error)));
      await tester.pumpAndSettle();
      expect(_textOf(tester, LogsPage.eventsCountKey), '共 1 条');

      await tester.tap(find.byKey(LogsPage.clearButtonKey));
      await tester.pumpAndSettle();
      // 筛选只影响列表：确认层计数仍为本机全部记录（不含 debug）。
      expect(
        find.text('将删除本机全部 4 条普通与异常记录，无法恢复。记录开关、书架、下载和已导出的文件不受影响。'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(LogsPage.clearConfirmKey));
      await tester.pumpAndSettle();

      expect(clearCalls, 1);
      expect(_textOf(tester, LogsPage.eventsCountKey), '共 0 条');
      expect(find.byKey(LogsPage.eventsListKey), findsNothing);
      expect(find.byKey(LogsPage.emptyKey), findsOneWidget);
      // 筛选复位到「全部」，空态按无记录且开关开启的文案显示。
      expect(_textOf(tester, LogsPage.emptyTitleKey), '暂无诊断记录');
      expect(_textOf(tester, LogsPage.emptyHintKey), '下次出现事件时会列在这里。');
      expect(_textOf(tester, LogsPage.storageSummaryKey), '本机诊断目录 · 0 个文件 · 0 B');
      expect(_textOf(tester, LogsPage.droppedSummaryKey), droppedText);
      expect(find.text(logsClearedMessage), findsOneWidget);
      // 开关保持不变，焦点移到开关。
      expect(_textOf(tester, LogsPage.recordingStateKey), '已开启');
      expect(_recordingSwitch(tester).value, isTrue);
      expect(_recordingSwitch(tester).focusNode?.hasFocus, isTrue);
      expect(controller.calls, isEmpty);
      // 无记录后两按钮禁用。
      expect(_exportEnabled(tester), isFalse);
      expect(_clearEnabled(tester), isFalse);
    });

    testWidgets('清空失败：显示固定失败提示且数据保持不变', (tester) async {
      var clearCalls = 0;
      await _pumpLogs(
        tester,
        _page(
          events: <LogEventSummary>[_infoEvent],
          storage: storage,
          onClear: () async {
            clearCalls++;
            return false;
          },
        ),
      );

      await tester.tap(find.byKey(LogsPage.clearButtonKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(LogsPage.clearConfirmKey));
      await tester.pumpAndSettle();

      expect(clearCalls, 1);
      expect(find.text(logsClearFailedMessage), findsOneWidget);
      expect(find.text('APP_STARTED'), findsOneWidget);
      expect(
        _textOf(tester, LogsPage.storageSummaryKey),
        '本机诊断目录 · 3 个文件 · 2 KiB',
      );
      expect(_textOf(tester, LogsPage.droppedSummaryKey), droppedText);
      expect(_clearEnabled(tester), isTrue);
    });
  });

  group('平台门禁 diagnosticsSave', () {
    testWidgets('available 时不显示平台说明且导出可用', (tester) async {
      await _pumpLogs(
        tester,
        _page(
          events: <LogEventSummary>[_infoEvent],
          capabilities: _caps(PlatformId.android),
          onExport: () async => LogsExportOutcome.saved,
          onClear: () async => true,
        ),
      );

      expect(find.byKey(LogsPage.platformHintKey), findsNothing);
      expect(find.text(logsExportUnsupportedMessage), findsNothing);
      expect(_exportEnabled(tester), isTrue);
      expect(_clearEnabled(tester), isTrue);
    });

    for (final PlatformId platform in <PlatformId>[
      PlatformId.macos,
      PlatformId.ohos,
    ]) {
      final CapabilityStatus status = _caps(platform).diagnosticsSave;
      testWidgets('${status.name}（${platform.name}）时禁用导出并显示固定说明', (
        tester,
      ) async {
        var exportCalls = 0;
        await _pumpLogs(
          tester,
          _page(
            events: <LogEventSummary>[_infoEvent],
            capabilities: _caps(platform),
            onExport: () async {
              exportCalls++;
              return LogsExportOutcome.saved;
            },
            onClear: () async => true,
          ),
        );

        expect(status.isAvailable, isFalse);
        expect(find.byKey(LogsPage.platformHintKey), findsOneWidget);
        expect(find.text(logsExportUnsupportedMessage), findsOneWidget);
        expect(find.text('导出诊断包'), findsOneWidget);
        expect(_exportEnabled(tester), isFalse);
        // 导出被禁用，但仍可查看或清空已有记录。
        expect(_clearEnabled(tester), isTrue);
        expect(exportCalls, 0);

        await tester.tap(
          find.byKey(LogsPage.exportButtonKey),
          warnIfMissed: false,
        );
        await tester.pumpAndSettle();
        expect(find.byKey(LogsPage.exportDialogKey), findsNothing);
        expect(exportCalls, 0);
      });
    }
  });

  group('操作按钮禁用', () {
    testWidgets('未注入导出与清空回调时两按钮禁用', (tester) async {
      await _pumpLogs(tester, _page(events: _allLevels));

      expect(_exportEnabled(tester), isFalse);
      expect(_clearEnabled(tester), isFalse);
    });

    testWidgets('仅注入一个回调时只启用对应按钮', (tester) async {
      final controller = _FakeRecordingController();
      await _pumpLogs(
        tester,
        _page(
          controller: controller,
          events: <LogEventSummary>[_infoEvent],
          onExport: () async => LogsExportOutcome.saved,
        ),
      );
      expect(_exportEnabled(tester), isTrue);
      expect(_clearEnabled(tester), isFalse);

      await tester.pumpWidget(const SizedBox.shrink());
      await _pumpLogs(
        tester,
        _page(
          controller: controller,
          events: <LogEventSummary>[_infoEvent],
          onClear: () async => true,
        ),
      );
      expect(_exportEnabled(tester), isFalse);
      expect(_clearEnabled(tester), isTrue);
    });

    testWidgets('无记录（无事件且存储为零）时按钮禁用，点击不触发回调或弹层', (tester) async {
      var exportCalls = 0;
      var clearCalls = 0;
      await _pumpLogs(
        tester,
        _page(
          onExport: () async {
            exportCalls++;
            return LogsExportOutcome.saved;
          },
          onClear: () async {
            clearCalls++;
            return true;
          },
        ),
      );

      expect(_exportEnabled(tester), isFalse);
      expect(_clearEnabled(tester), isFalse);

      await tester.tap(find.byKey(LogsPage.exportButtonKey), warnIfMissed: false);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(LogsPage.clearButtonKey), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(exportCalls, 0);
      expect(clearCalls, 0);
      expect(find.byKey(LogsPage.exportDialogKey), findsNothing);
      expect(find.byKey(LogsPage.clearDialogKey), findsNothing);
    });

    testWidgets('仅有存储文件、无事件时仍视为有记录，两按钮可用', (tester) async {
      await _pumpLogs(
        tester,
        _page(
          storage: const LogsStorageSummary(fileCount: 1, totalBytes: 1023),
          onExport: () async => LogsExportOutcome.saved,
          onClear: () async => true,
        ),
      );

      expect(find.byKey(LogsPage.emptyKey), findsOneWidget);
      expect(_exportEnabled(tester), isTrue);
      expect(_clearEnabled(tester), isTrue);
    });
  });

  group('返回入口', () {
    testWidgets('注入 onBack 时显示返回并回调，未注入时不显示', (tester) async {
      var backs = 0;
      final controller = _FakeRecordingController();
      await _pumpLogs(
        tester,
        _page(
          controller: controller,
          events: <LogEventSummary>[_infoEvent],
          onBack: () => backs++,
        ),
      );

      await tester.tap(find.byKey(LogsPage.backKey));
      await tester.pumpAndSettle();
      expect(backs, 1);

      await tester.pumpWidget(const SizedBox.shrink());
      await _pumpLogs(
        tester,
        _page(controller: controller, events: <LogEventSummary>[_infoEvent]),
      );
      expect(find.byKey(LogsPage.backKey), findsNothing);
    });
  });
}
