import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/data/reader_cache_stats.dart';
import 'package:legado_cross/features/reader/data/reader_settings.dart';
import 'package:legado_cross/features/reader/presentation/reader_cache_management_page.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:material_ui/material_ui.dart';

const int _mib = 1024 * 1024;

Future<void> _pump(
  WidgetTester tester, {
  required ReaderCacheStatsReader statsReader,
  ReaderSettings settings = ReaderSettings.defaults,
  Future<void> Function()? clearEvictable,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(600, 1200);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildModuTheme(),
      home: ReaderCacheManagementPage(
        statsReader: statsReader,
        settingsReader: () => settings,
        clearEvictable: clearEvictable,
      ),
    ),
  );
}

String _textOf(WidgetTester tester, Key key) =>
    tester.widget<Text>(find.byKey(key)).data!;

void main() {
  group('缓存管理页', () {
    testWidgets('显示总占用与三类占用（含可淘汰 / 固定保留上限）', (tester) async {
      await _pump(
        tester,
        statsReader: () async => const ReaderCacheStats(
          evictableImageBytes: 86 * _mib,
          pinnedImageBytes: 412 * _mib,
          chapterBodyBytes: 326 * _mib,
        ),
        clearEvictable: () async {},
      );
      await tester.pumpAndSettle();

      expect(find.text('缓存管理'), findsOneWidget);
      expect(_textOf(tester, ReaderCacheManagementPage.totalKey), '824 MiB');
      expect(
        _textOf(tester, ReaderCacheManagementPage.evictableUsageKey),
        '86 MiB / 512 MiB',
      );
      expect(
        _textOf(tester, ReaderCacheManagementPage.pinnedUsageKey),
        '412 MiB / 1 GiB',
      );
      expect(
        _textOf(tester, ReaderCacheManagementPage.chaptersUsageKey),
        '326 MiB',
      );
      expect(find.byKey(ReaderCacheManagementPage.emptyKey), findsNothing);
      expect(
        tester
            .widget<FilledButton>(
              find.byKey(ReaderCacheManagementPage.clearButtonKey),
            )
            .onPressed,
        isNotNull,
      );
      expect(
        find.textContaining('清理只影响可淘汰的图片缓存'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('上限读取设置：固定保留为 0 时显示 0 B / 0 B 与说明', (tester) async {
      await _pump(
        tester,
        statsReader: () async => const ReaderCacheStats(
          evictableImageBytes: 0,
          pinnedImageBytes: 0,
          chapterBodyBytes: 10 * _mib,
        ),
        settings: ReaderSettings.defaults.copyWith(imagePinnedMaxBytes: 0),
      );
      await tester.pumpAndSettle();

      expect(
        _textOf(tester, ReaderCacheManagementPage.pinnedUsageKey),
        '0 B / 0 B',
      );
      expect(find.text('固定保留图片上限为 0，不会保存离线图片'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('空态：三类占用为 0 时显示空提示并禁用清理按钮', (tester) async {
      await _pump(
        tester,
        statsReader: () async => ReaderCacheStats.zero,
        clearEvictable: () async {},
      );
      await tester.pumpAndSettle();

      expect(_textOf(tester, ReaderCacheManagementPage.totalKey), '0 B');
      expect(
        _textOf(tester, ReaderCacheManagementPage.evictableUsageKey),
        '0 B / 512 MiB',
      );
      expect(find.byKey(ReaderCacheManagementPage.emptyKey), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(
              find.byKey(ReaderCacheManagementPage.clearButtonKey),
            )
            .onPressed,
        isNull,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('读取失败显示错误态，点击重试后重新读取', (tester) async {
      var attempts = 0;
      await _pump(
        tester,
        statsReader: () async {
          attempts++;
          if (attempts == 1) throw StateError('boom');
          return const ReaderCacheStats(
            evictableImageBytes: 10 * _mib,
            pinnedImageBytes: 0,
            chapterBodyBytes: 0,
          );
        },
      );
      await tester.pumpAndSettle();

      expect(find.byKey(ReaderCacheManagementPage.errorKey), findsOneWidget);
      expect(find.text('缓存占用读取失败'), findsOneWidget);
      await tester.tap(find.byKey(ReaderCacheManagementPage.retryKey));
      await tester.pumpAndSettle();
      expect(attempts, 2);
      expect(find.byKey(ReaderCacheManagementPage.errorKey), findsNothing);
      expect(_textOf(tester, ReaderCacheManagementPage.totalKey), '10 MiB');
      expect(tester.takeException(), isNull);
    });

    testWidgets('加载中显示占位，读取完成后显示占用', (tester) async {
      final completer = Completer<ReaderCacheStats>();
      await _pump(tester, statsReader: () => completer.future);
      await tester.pump();

      expect(find.byKey(ReaderCacheManagementPage.loadingKey), findsOneWidget);
      expect(find.text('正在读取缓存占用'), findsOneWidget);

      completer.complete(ReaderCacheStats.zero);
      await tester.pumpAndSettle();
      expect(find.byKey(ReaderCacheManagementPage.loadingKey), findsNothing);
      expect(find.byKey(ReaderCacheManagementPage.totalKey), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('清理需二次确认：默认焦点取消，取消不调用，确认后清理并刷新占用', (tester) async {
      var cleared = 0;
      var current = const ReaderCacheStats(
        evictableImageBytes: 86 * _mib,
        pinnedImageBytes: 412 * _mib,
        chapterBodyBytes: 326 * _mib,
      );
      await _pump(
        tester,
        statsReader: () async => current,
        clearEvictable: () async {
          cleared++;
          current = const ReaderCacheStats(
            evictableImageBytes: 0,
            pinnedImageBytes: 412 * _mib,
            chapterBodyBytes: 326 * _mib,
          );
        },
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(ReaderCacheManagementPage.clearButtonKey));
      await tester.pumpAndSettle();
      expect(
        find.byKey(ReaderCacheManagementPage.confirmDialogKey),
        findsOneWidget,
      );
      expect(find.text('清理可淘汰图片缓存？'), findsOneWidget);
      expect(
        tester
            .widget<TextButton>(
              find.byKey(ReaderCacheManagementPage.confirmCancelKey),
            )
            .autofocus,
        isTrue,
        reason: '二次确认默认焦点在「取消」',
      );

      await tester.tap(
        find.byKey(ReaderCacheManagementPage.confirmCancelKey),
      );
      await tester.pumpAndSettle();
      expect(cleared, 0);
      expect(
        find.byKey(ReaderCacheManagementPage.confirmDialogKey),
        findsNothing,
      );
      expect(
        _textOf(tester, ReaderCacheManagementPage.evictableUsageKey),
        '86 MiB / 512 MiB',
      );

      await tester.tap(find.byKey(ReaderCacheManagementPage.clearButtonKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ReaderCacheManagementPage.confirmOkKey));
      await tester.pumpAndSettle();
      expect(cleared, 1);
      expect(
        _textOf(tester, ReaderCacheManagementPage.evictableUsageKey),
        '0 B / 512 MiB',
      );
      expect(find.textContaining('已清理可淘汰缓存，释放 86 MiB'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(
              find.byKey(ReaderCacheManagementPage.clearButtonKey),
            )
            .onPressed,
        isNull,
        reason: '清理后可淘汰占用为 0，按钮禁用',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('清理后静默刷新：不整页置加载态，「正在清理…」按钮保留到读取完成', (tester) async {
      var cleared = 0;
      var reads = 0;
      final reloadGate = Completer<ReaderCacheStats>();
      await _pump(
        tester,
        statsReader: () {
          reads++;
          if (reads == 1) {
            return Future<ReaderCacheStats>.value(
              const ReaderCacheStats(
                evictableImageBytes: 86 * _mib,
                pinnedImageBytes: 412 * _mib,
                chapterBodyBytes: 326 * _mib,
              ),
            );
          }
          return reloadGate.future;
        },
        clearEvictable: () async {
          cleared++;
        },
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(ReaderCacheManagementPage.clearButtonKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ReaderCacheManagementPage.confirmOkKey));
      await tester.pumpAndSettle();
      expect(cleared, 1);
      expect(reads, 2, reason: '清理后重新读取占用');
      // 重新读取尚未返回：不显示整页加载占位，占用卡片与「正在清理…」按钮态可见。
      expect(find.byKey(ReaderCacheManagementPage.loadingKey), findsNothing);
      expect(find.byKey(ReaderCacheManagementPage.totalKey), findsOneWidget);
      expect(find.text('正在清理…'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(
              find.byKey(ReaderCacheManagementPage.clearButtonKey),
            )
            .onPressed,
        isNull,
        reason: '清理中按钮禁用',
      );

      reloadGate.complete(
        const ReaderCacheStats(
          evictableImageBytes: 0,
          pinnedImageBytes: 412 * _mib,
          chapterBodyBytes: 326 * _mib,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('正在清理…'), findsNothing);
      expect(
        _textOf(tester, ReaderCacheManagementPage.evictableUsageKey),
        '0 B / 512 MiB',
      );
      expect(find.textContaining('已清理可淘汰缓存，释放 86 MiB'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('清理后静默刷新失败：只提示已清理，不按旧占用报释放量', (tester) async {
      var cleared = 0;
      var reads = 0;
      await _pump(
        tester,
        statsReader: () async {
          reads++;
          if (reads == 1) {
            return const ReaderCacheStats(
              evictableImageBytes: 86 * _mib,
              pinnedImageBytes: 412 * _mib,
              chapterBodyBytes: 326 * _mib,
            );
          }
          throw StateError('boom');
        },
        clearEvictable: () async {
          cleared++;
        },
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(ReaderCacheManagementPage.clearButtonKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ReaderCacheManagementPage.confirmOkKey));
      await tester.pumpAndSettle();
      expect(cleared, 1);
      expect(reads, 2);
      expect(find.text('已清理可淘汰缓存'), findsOneWidget);
      expect(find.textContaining('释放'), findsNothing);
      expect(find.text('正在清理…'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('未注入清理回调时清理按钮禁用', (tester) async {
      await _pump(
        tester,
        statsReader: () async => const ReaderCacheStats(
          evictableImageBytes: 86 * _mib,
          pinnedImageBytes: 0,
          chapterBodyBytes: 0,
        ),
      );
      await tester.pumpAndSettle();

      expect(
        tester
            .widget<FilledButton>(
              find.byKey(ReaderCacheManagementPage.clearButtonKey),
            )
            .onPressed,
        isNull,
      );
      expect(tester.takeException(), isNull);
    });
  });
}
