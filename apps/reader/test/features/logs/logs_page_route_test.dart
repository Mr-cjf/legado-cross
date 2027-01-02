/// 「日志与诊断」路由接线测试（P2 · C3）：
/// - 打开页面注入真实偏好、事件摘要与存储统计，返回可回退；
/// - 导出前 `bootstrap.flush()`，诊断包经 `LogExporter`/`LogExportSaver` 保存；
/// - 清空只删本模块匹配事件文件并刷新页面，不动偏好与其它文件；
/// - 未启用落盘（OFF）时仍可读取并清空既有事件文件；
/// - 能力位门禁透传：非 `available` 时导出禁用并显示固定说明。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/app/logging_bootstrap.dart';
import 'package:legado_cross/core/logging/log_event.dart';
import 'package:legado_cross/core/logging/log_export_saver.dart';
import 'package:legado_cross/core/logging/log_preferences.dart';
import 'package:legado_cross/core/platform/platform_capabilities.dart';
import 'package:legado_cross/core/platform/platform_id.dart';
import 'package:legado_cross/features/logs/presentation/logs_page.dart';
import 'package:legado_cross/features/logs/presentation/logs_page_route.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:material_ui/material_ui.dart';

/// 记录 `flush` 次数的本地日志引导（其余行为与生产一致）。
class _CountingBootstrap extends LoggingBootstrap {
  _CountingBootstrap({required super.supportDirProvider});

  int flushes = 0;
  final List<bool> setEnabledCalls = <bool>[];

  @override
  Future<void> flush() {
    flushes++;
    return super.flush();
  }

  @override
  Future<bool> setEnabled(bool enabled) {
    setEnabledCalls.add(enabled);
    return super.setEnabled(enabled);
  }
}

Future<Directory> _tempDir(WidgetTester tester) async {
  final dir = await tester.runAsync(
    () => Directory.systemTemp.createTemp('logs_route_test_'),
  );
  addTearDown(() {
    try {
      if (dir!.existsSync()) dir.deleteSync(recursive: true);
    } catch (_) {
      // 清理临时目录失败不影响测试结论。
    }
  });
  return dir!;
}

Future<_CountingBootstrap> _enabledBootstrap(
  WidgetTester tester,
  Directory dir, {
  List<LogEvent> events = const <LogEvent>[],
}) async {
  final result = await tester.runAsync(() async {
    final prefs = LogPreferences(supportDir: dir);
    expect(await prefs.setRecording(true), isTrue);
    final bootstrap = _CountingBootstrap(supportDirProvider: () async => dir);
    expect(await bootstrap.start(), isTrue);
    for (final event in events) {
      bootstrap.emit(event);
    }
    await bootstrap.flush();
    return bootstrap;
  });
  return result!;
}

bool _visible(Finder finder) => finder.evaluate().isNotEmpty;

/// 交替推进真实磁盘 IO（`runAsync`）与假时钟下的路由动画/写入定时器，
/// 直到 [done] 成立（最多约 3 秒真实时间），最后等待界面稳定。
Future<void> _settleUntil(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 150; i++) {
    if (done()) break;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  await tester.pumpAndSettle();
}

Future<void> _showLogs(
  WidgetTester tester, {
  required Directory supportDir,
  LoggingBootstrap? bootstrap,
  PlatformCapabilities? capabilities,
  LogExportSaver? saver,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(800, 1400);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildModuTheme(),
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(
              key: const ValueKey<String>('open-logs'),
              onPressed: () => openLogsPage(
                context,
                logger: bootstrap,
                appVersion: '1.2.3+45',
                capabilities:
                    capabilities ??
                    PlatformCapabilities.forPlatform(PlatformId.windows),
                saver: saver,
                supportDirProvider: () async => supportDir,
              ),
              child: const Text('打开日志与诊断'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey<String>('open-logs')));
  await tester.pump();
  await _settleUntil(
    tester,
    () =>
        _visible(find.byKey(LogsPage.pageKey)) ||
        _visible(find.byKey(LogsPageRoute.unavailableKey)),
  );
}

String _storageText(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(LogsPage.storageSummaryKey)).data ?? '';

String _recordingText(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(LogsPage.recordingStateKey)).data ?? '';

LogExportSaver _saver(
  PlatformCapabilities capabilities, {
  required Future<Uri?> Function({
    required String fileName,
    required Uint8List bytes,
    required String mimeType,
  }) onSave,
}) {
  return LogExportSaver(capabilities: capabilities, saveFile: onSave);
}

void main() {
  group('日志与诊断路由接线', () {
    testWidgets('打开页面注入真实偏好、事件摘要与存储统计，并可回退', (tester) async {
      final dir = await _tempDir(tester);
      final bootstrap = await _enabledBootstrap(
        tester,
        dir,
        events: <LogEvent>[
          LogEvent.appStarted(platform: LogPlatform.windows),
        ],
      );
      await _showLogs(tester, supportDir: dir, bootstrap: bootstrap);

      expect(find.byKey(LogsPage.pageKey), findsOneWidget);
      expect(_recordingText(tester), '已开启');
      expect(find.text('APP_STARTED'), findsOneWidget);
      expect(_storageText(tester), contains('1 个文件'));
      expect(_storageText(tester), isNot(contains('0 B')));
      expect(tester.takeException(), isNull);

      await tester.tap(find.byKey(LogsPage.backKey));
      await tester.pumpAndSettle();
      expect(find.byKey(LogsPage.pageKey), findsNothing);
      expect(find.byKey(const ValueKey<String>('open-logs')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('导出先 flush 再由 saver 保存白名单诊断包并回显成功', (tester) async {
      final dir = await _tempDir(tester);
      final bootstrap = await _enabledBootstrap(
        tester,
        dir,
        events: <LogEvent>[
          LogEvent.appStarted(platform: LogPlatform.windows),
        ],
      );
      Uint8List? saved;
      String? savedName;
      String? savedMime;
      final windows = PlatformCapabilities.forPlatform(PlatformId.windows);
      final saver = _saver(
        windows,
        onSave:
            ({
              required String fileName,
              required Uint8List bytes,
              required String mimeType,
            }) async {
              savedName = fileName;
              savedMime = mimeType;
              saved = bytes;
              return Uri.parse('file:///tmp/$fileName');
            },
      );
      await _showLogs(
        tester,
        supportDir: dir,
        bootstrap: bootstrap,
        capabilities: windows,
        saver: saver,
      );

      // 导出前新入队一条尚未落盘的事件：必须经 flush 后进入诊断包。
      bootstrap.emit(LogEvent.appStarted(platform: LogPlatform.windows));
      final flushesBefore = bootstrap.flushes;
      await tester.tap(find.byKey(LogsPage.exportButtonKey));
      await tester.pumpAndSettle();
      expect(find.byKey(LogsPage.exportDialogKey), findsOneWidget);
      await tester.tap(find.byKey(LogsPage.exportConfirmKey));
      await tester.pump();
      await _settleUntil(
        tester,
        () => saved != null || _visible(find.byKey(LogsPage.feedbackKey)),
      );

      expect(saved, isNotNull);
      expect(savedName, endsWith('.json'));
      expect(savedMime, 'application/json');
      expect(bootstrap.flushes, greaterThan(flushesBefore));
      final decoded = jsonDecode(utf8.decode(saved!)) as Map<String, dynamic>;
      expect(decoded['schemaVersion'], 1);
      expect(decoded['appVersion'], '1.2.3+45');
      expect(decoded['platform'], 'windows');
      final counts = decoded['counts'] as Map<String, dynamic>;
      expect(counts['events'], 2);
      expect(counts['files'], 1);
      expect((decoded['events'] as List<dynamic>).length, 2);
      expect(find.text(logsExportSavedMessage), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('用户取消保存时无成功提示，也不产生失败提示', (tester) async {
      final dir = await _tempDir(tester);
      final bootstrap = await _enabledBootstrap(
        tester,
        dir,
        events: <LogEvent>[
          LogEvent.appStarted(platform: LogPlatform.windows),
        ],
      );
      var saveCalls = 0;
      final windows = PlatformCapabilities.forPlatform(PlatformId.windows);
      final saver = _saver(
        windows,
        onSave:
            ({
              required String fileName,
              required Uint8List bytes,
              required String mimeType,
            }) async {
              saveCalls++;
              return null;
            },
      );
      await _showLogs(
        tester,
        supportDir: dir,
        bootstrap: bootstrap,
        capabilities: windows,
        saver: saver,
      );

      await tester.tap(find.byKey(LogsPage.exportButtonKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(LogsPage.exportConfirmKey));
      await tester.pump();
      await _settleUntil(
        tester,
        () =>
            saveCalls >= 1 &&
            find.text('正在导出…').evaluate().isEmpty,
      );

      expect(saveCalls, 1);
      expect(find.byKey(LogsPage.feedbackKey), findsNothing);
      expect(find.text(logsExportSavedMessage), findsNothing);
      expect(find.text(logsExportFailedMessage), findsNothing);
      expect(find.byKey(LogsPage.pageKey), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('清空只删除匹配事件文件并刷新页面，不动偏好与其它文件', (tester) async {
      final dir = await _tempDir(tester);
      final bootstrap = await _enabledBootstrap(
        tester,
        dir,
        events: <LogEvent>[
          LogEvent.appStarted(platform: LogPlatform.windows),
        ],
      );
      final logsDir = Directory(
        '${dir.path}${Platform.pathSeparator}${LogPreferences.directoryName}',
      );
      final keepFile = File(
        '${logsDir.path}${Platform.pathSeparator}notes.txt',
      );
      await tester.runAsync(() async {
        await keepFile.writeAsString('keep');
      });
      await _showLogs(tester, supportDir: dir, bootstrap: bootstrap);

      List<String> names() => logsDir
          .listSync()
          .map((e) => e.path.split(Platform.pathSeparator).last)
          .toList();
      expect(names().where((n) => n.startsWith('app-')), hasLength(1));

      await tester.tap(find.byKey(LogsPage.clearButtonKey));
      await tester.pumpAndSettle();
      expect(find.byKey(LogsPage.clearDialogKey), findsOneWidget);
      await tester.tap(find.byKey(LogsPage.clearConfirmKey));
      await tester.pump();
      await _settleUntil(tester, () => _visible(find.text(logsClearedMessage)));

      expect(find.text(logsClearedMessage), findsOneWidget);
      expect(find.byKey(LogsPage.emptyKey), findsOneWidget);
      expect(_recordingText(tester), '已开启');
      final after = names();
      expect(after.where((n) => n.startsWith('app-')), isEmpty);
      expect(after, contains(LogPreferences.fileName));
      expect(after, contains('notes.txt'));
      expect(keepFile.existsSync(), isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('未启用落盘（OFF）时仍可读取并清空既有事件文件', (tester) async {
      final dir = await _tempDir(tester);
      final first = await _enabledBootstrap(
        tester,
        dir,
        events: <LogEvent>[
          LogEvent.appStarted(platform: LogPlatform.windows),
        ],
      );
      final off = await tester.runAsync(() async {
        await first.close();
        expect(
          await LogPreferences(supportDir: dir).setRecording(false),
          isTrue,
        );
        final bootstrap = LoggingBootstrap(supportDirProvider: () async => dir);
        expect(await bootstrap.start(), isFalse);
        expect(bootstrap.sink, isNull);
        return bootstrap;
      });
      await _showLogs(tester, supportDir: dir, bootstrap: off);

      expect(_recordingText(tester), '已关闭');
      expect(find.text('APP_STARTED'), findsOneWidget);
      expect(_storageText(tester), contains('1 个文件'));

      await tester.tap(find.byKey(LogsPage.clearButtonKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(LogsPage.clearConfirmKey));
      await tester.pump();
      await _settleUntil(tester, () => _visible(find.text(logsClearedMessage)));

      expect(find.text(logsClearedMessage), findsOneWidget);
      final logsDir = Directory(
        '${dir.path}${Platform.pathSeparator}${LogPreferences.directoryName}',
      );
      final remaining = logsDir
          .listSync()
          .map((e) => e.path.split(Platform.pathSeparator).last)
          .where((n) => n.startsWith('app-'))
          .toList();
      expect(remaining, isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('清空失败（crash 路径被普通文件占住）：透传失败并显示固定失败提示', (tester) async {
      final dir = await _tempDir(tester);
      final logsDir = Directory(
        '${dir.path}${Platform.pathSeparator}${LogPreferences.directoryName}',
      );
      final appFile = File(
        '${logsDir.path}${Platform.pathSeparator}'
        'app-20270102-083000-001.jsonl',
      );
      final crashBlocker = File(
        '${logsDir.path}${Platform.pathSeparator}crash',
      );
      await tester.runAsync(() async {
        await logsDir.create(recursive: true);
        await appFile.writeAsString(
          LogEvent.appStarted(platform: LogPlatform.windows).toJsonLine(),
          flush: true,
        );
        // logs/crash 是普通文件而非目录：crash 目录校验失败，清空必然失败。
        await crashBlocker.writeAsString('blocked', flush: true);
      });
      await _showLogs(tester, supportDir: dir);

      expect(find.text('APP_STARTED'), findsOneWidget);
      await tester.tap(find.byKey(LogsPage.clearButtonKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(LogsPage.clearConfirmKey));
      await tester.pump();
      await _settleUntil(
        tester,
        () => _visible(find.text(logsClearFailedMessage)),
      );

      expect(find.text(logsClearFailedMessage), findsOneWidget);
      expect(find.text(logsClearedMessage), findsNothing);
      expect(crashBlocker.existsSync(), isTrue);
      expect(crashBlocker.readAsStringSync(), 'blocked');
      expect(tester.takeException(), isNull);
    });

    testWidgets('运行时未达到请求状态：回滚偏好、提示保存失败且不启用 sink', (tester) async {
      final dir = await _tempDir(tester);
      final logsDir = Directory(
        '${dir.path}${Platform.pathSeparator}${LogPreferences.directoryName}',
      );
      final crashBlocker = File(
        '${logsDir.path}${Platform.pathSeparator}crash',
      );
      late final _CountingBootstrap bootstrap;
      await tester.runAsync(() async {
        await logsDir.create(recursive: true);
        await crashBlocker.writeAsString('blocked', flush: true);
        bootstrap = _CountingBootstrap(supportDirProvider: () async => dir);
        expect(await bootstrap.start(), isFalse);
      });
      await _showLogs(tester, supportDir: dir, bootstrap: bootstrap);
      expect(_recordingText(tester), '已关闭');

      await tester.tap(find.byKey(LogsPage.recordingSwitchKey));
      await tester.pump();
      await _settleUntil(
        tester,
        () => _visible(find.text(logsRecordingFailedMessage)),
      );

      expect(bootstrap.setEnabledCalls, [true]);
      expect(bootstrap.isEnabled, isFalse);
      expect(bootstrap.sink, isNull);
      expect(_recordingText(tester), '已关闭');
      expect(find.text(logsRecordingFailedMessage), findsOneWidget);
      final prefsFile = File(
        '${logsDir.path}${Platform.pathSeparator}${LogPreferences.fileName}',
      );
      final prefs =
          jsonDecode(
                (await tester.runAsync(() => prefsFile.readAsString()))!,
              )
              as Map<String, dynamic>;
      expect(prefs['diagnosticsEnabled'], isFalse);
      expect(crashBlocker.existsSync(), isTrue);
      expect(tester.takeException(), isNull);
      await tester.runAsync(bootstrap.close);
    });

    testWidgets('开关切换立即启停当前会话 sink：开启落盘、关闭停新增且保留历史', (tester) async {
      final dir = await _tempDir(tester);
      late final _CountingBootstrap bootstrap;
      await tester.runAsync(() async {
        bootstrap = _CountingBootstrap(supportDirProvider: () async => dir);
        expect(await bootstrap.start(), isFalse);
      });
      await _showLogs(tester, supportDir: dir, bootstrap: bootstrap);
      expect(_recordingText(tester), '已关闭');
      expect(bootstrap.setEnabledCalls, isEmpty);
      expect(bootstrap.isEnabled, isFalse);

      // 开启：偏好持久化成功后立即调用 setEnabled(true)，新事件马上落盘。
      await tester.tap(find.byKey(LogsPage.recordingSwitchKey));
      await tester.pump();
      await _settleUntil(
        tester,
        () => _recordingText(tester) == '已开启' && bootstrap.isEnabled,
      );
      expect(bootstrap.setEnabledCalls, [true]);
      expect(_recordingText(tester), '已开启');
      expect(bootstrap.sink, isNotNull);
      await tester.runAsync(() async {
        bootstrap.emit(LogEvent.appStarted(platform: LogPlatform.windows));
        await bootstrap.flush();
      });

      final logsDir = Directory(
        '${dir.path}${Platform.pathSeparator}${LogPreferences.directoryName}',
      );
      List<String> eventLines() {
        final lines = <String>[];
        for (final entity in logsDir.listSync()) {
          if (entity is! File || !entity.path.endsWith('.jsonl')) continue;
          for (final line in entity.readAsStringSync().split('\n')) {
            if (line.trim().isNotEmpty) lines.add(line);
          }
        }
        return lines;
      }

      expect(eventLines(), hasLength(1));
      expect(
        (jsonDecode(eventLines().single) as Map<String, dynamic>)['code'],
        'APP_STARTED',
      );

      // 关闭：立即调用 setEnabled(false) 并关闭 sink；已有事件文件与偏好保留。
      final sink = bootstrap.sink!;
      await tester.tap(find.byKey(LogsPage.recordingSwitchKey));
      await tester.pump();
      await _settleUntil(
        tester,
        () => _recordingText(tester) == '已关闭' && !bootstrap.isEnabled,
      );
      expect(bootstrap.setEnabledCalls, [true, false]);
      expect(_recordingText(tester), '已关闭');
      expect(sink.isClosed, isTrue);
      expect(bootstrap.sink, isNull);
      await tester.runAsync(() async {
        bootstrap.emit(LogEvent.appStarted(platform: LogPlatform.windows));
        bootstrap.emit(
          LogEvent.unhandledError(
            level: LogLevel.error,
            errorCategory: LogErrorCategory.unknown,
          ),
        );
        await bootstrap.flush();
      });
      expect(eventLines(), hasLength(1));
      final names = logsDir
          .listSync()
          .map((e) => e.path.split(Platform.pathSeparator).last)
          .toList();
      expect(names, contains(LogPreferences.fileName));
      final prefs =
          jsonDecode(
                File(
                  '${logsDir.path}${Platform.pathSeparator}'
                  '${LogPreferences.fileName}',
                ).readAsStringSync(),
              )
              as Map<String, dynamic>;
      // 页面开关把授权持久化为 OFF：重启后保持 OFF，历史文件仍保留。
      expect(prefs['diagnosticsEnabled'], isFalse);
      expect(find.byKey(LogsPage.pageKey), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.runAsync(bootstrap.close);
    });

    testWidgets('偏好写入失败时不启停 sink，开关保持关闭并提示保存失败', (tester) async {
      final dir = await _tempDir(tester);
      // 用普通文件占住 logs/：偏好原子写入必然失败。
      final logsPath =
          '${dir.path}${Platform.pathSeparator}${LogPreferences.directoryName}';
      await tester.runAsync(() async {
        await File(logsPath).writeAsString('blocked', flush: true);
      });
      late final _CountingBootstrap bootstrap;
      await tester.runAsync(() async {
        bootstrap = _CountingBootstrap(supportDirProvider: () async => dir);
        expect(await bootstrap.start(), isFalse);
      });
      await _showLogs(tester, supportDir: dir, bootstrap: bootstrap);
      expect(_recordingText(tester), '已关闭');

      await tester.tap(find.byKey(LogsPage.recordingSwitchKey));
      await tester.pump();
      await _settleUntil(
        tester,
        () => _visible(find.text(logsRecordingFailedMessage)),
      );

      expect(bootstrap.setEnabledCalls, isEmpty);
      expect(bootstrap.isEnabled, isFalse);
      expect(bootstrap.sink, isNull);
      expect(_recordingText(tester), '已关闭');
      expect(find.text(logsRecordingFailedMessage), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.runAsync(bootstrap.close);
    });

    testWidgets('能力位非 available 时透传门禁：导出禁用并显示固定说明', (tester) async {
      final dir = await _tempDir(tester);
      final bootstrap = await _enabledBootstrap(
        tester,
        dir,
        events: <LogEvent>[
          LogEvent.appStarted(platform: LogPlatform.windows),
        ],
      );
      final macos = PlatformCapabilities.forPlatform(PlatformId.macos);
      var saveCalls = 0;
      final saver = _saver(
        macos,
        onSave:
            ({
              required String fileName,
              required Uint8List bytes,
              required String mimeType,
            }) async {
              saveCalls++;
              return null;
            },
      );
      await _showLogs(
        tester,
        supportDir: dir,
        bootstrap: bootstrap,
        capabilities: macos,
        saver: saver,
      );

      expect(find.byKey(LogsPage.platformHintKey), findsOneWidget);
      final exportButton = tester.widget<FilledButton>(
        find.byKey(LogsPage.exportButtonKey),
      );
      expect(exportButton.onPressed, isNull);
      expect(saveCalls, 0);
      expect(tester.takeException(), isNull);
    });

    testWidgets('支持目录不可用时显示占位说明，不显示事件内容', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(800, 1400);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildModuTheme(),
          home: LogsPageRoute(
            supportDirProvider: () async => throw StateError('unavailable'),
          ),
        ),
      );
      await _settleUntil(
        tester,
        () => _visible(find.byKey(LogsPageRoute.unavailableKey)),
      );

      expect(find.byKey(LogsPageRoute.unavailableKey), findsOneWidget);
      expect(find.byKey(LogsPage.pageKey), findsNothing);
      expect(find.text('本地诊断目录不可用，无法读取诊断记录。'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
