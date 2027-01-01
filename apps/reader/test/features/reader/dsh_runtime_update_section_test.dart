import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/presentation/dsh_runtime_update_section.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:legado_cross/services/agent_host/agent_host.dart'
    show AgentRuntimeInstallPhase, AgentRuntimeInstallProgress;
import 'package:legado_cross/services/agent_host/runtime_update_backend.dart'
    show RuntimeUpdatePolicy;
import 'package:material_ui/material_ui.dart';

const ValueKey<String> _sectionKey = ValueKey<String>('dsh-runtime-section');
const ValueKey<String> _checkKey = ValueKey<String>('dsh-runtime-check-button');
const ValueKey<String> _applyKey = ValueKey<String>('dsh-runtime-apply-button');
const ValueKey<String> _rollbackKey = ValueKey<String>(
  'dsh-runtime-rollback-button',
);
const ValueKey<String> _currentKey = ValueKey<String>(
  'dsh-runtime-current-version',
);
const ValueKey<String> _baselineKey = ValueKey<String>(
  'dsh-runtime-baseline-version',
);
const ValueKey<String> _availableKey = ValueKey<String>(
  'dsh-runtime-available-version',
);
const ValueKey<String> _messageKey = ValueKey<String>('dsh-runtime-message');
const ValueKey<String> _progressKey = ValueKey<String>(
  'dsh-runtime-update-progress',
);
const ValueKey<String> _progressTextKey = ValueKey<String>(
  'dsh-runtime-update-progress-text',
);
const ValueKey<String> _idleNoteKey = ValueKey<String>('dsh-runtime-idle-note');

Future<void> _pumpSection(
  WidgetTester tester, {
  bool supported = true,
  String? currentVersion = '1.5.0',
  String? baselineVersion = '1.0.0',
  String? availableVersion,
  RuntimeUpdatePolicy policy = RuntimeUpdatePolicy.notify,
  bool updateBusy = false,
  bool updateAvailable = false,
  bool rollbackAvailable = false,
  bool actionsLocked = false,
  int? downloadBytes,
  AgentRuntimeInstallProgress? progress,
  String? message,
  bool runtimeReady = false,
  Future<void> Function()? onCheckUpdate,
  Future<void> Function()? onApplyUpdate,
  Future<void> Function()? onRollback,
  Future<void> Function(RuntimeUpdatePolicy)? onPolicyChanged,
  double textScale = 1.0,
  Size size = const Size(420, 1200),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildShelfTheme(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(12),
          child: DshRuntimeUpdateSection(
            supported: supported,
            currentVersion: currentVersion,
            baselineVersion: baselineVersion,
            availableVersion: availableVersion,
            policy: policy,
            updateBusy: updateBusy,
            updateAvailable: updateAvailable,
            rollbackAvailable: rollbackAvailable,
            actionsLocked: actionsLocked,
            downloadBytes: downloadBytes,
            progress: progress,
            message: message,
            runtimeReady: runtimeReady,
            onCheckUpdate: onCheckUpdate ?? () async {},
            onApplyUpdate: onApplyUpdate ?? () async {},
            onRollback: onRollback ?? () async {},
            onPolicyChanged: onPolicyChanged ?? (_) async {},
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

String _allText(WidgetTester tester) {
  return tester
      .widgetList<RichText>(find.byType(RichText))
      .map((widget) => widget.text.toPlainText())
      .join('\n');
}

Color? _policyOptionColor(WidgetTester tester, String key) {
  final material = tester.widget<Material>(
    find
        .descendant(
          of: find.byKey(ValueKey<String>(key)),
          matching: find.byType(Material),
        )
        .first,
  );
  return material.color;
}

void main() {
  group('formatRuntimeBytes', () {
    test('按单位给出简洁大小文案', () {
      expect(formatRuntimeBytes(0), '0 B');
      expect(formatRuntimeBytes(-1), '0 B');
      expect(formatRuntimeBytes(512), '512 B');
      expect(formatRuntimeBytes(1536), '2 KB');
      expect(formatRuntimeBytes(5 * 1024 * 1024), '5.0 MB');
      expect(formatRuntimeBytes(91226214), '87 MB');
      expect(formatRuntimeBytes(100 * 1024 * 1024), '100 MB');
      expect(formatRuntimeBytes(2 * 1024 * 1024 * 1024), '2.00 GB');
    });
  });

  group('DshRuntimeUpdateSection', () {
    testWidgets('不支持更新时整个区域不渲染，保持旧注入面板原样', (tester) async {
      await _pumpSection(tester, supported: false, currentVersion: '1.5.0');

      expect(find.byKey(_sectionKey), findsNothing);
      expect(find.text('DSH 运行时'), findsNothing);
      expect(find.byKey(_checkKey), findsNothing);
    });

    testWidgets('显示当前版本与基线，无更新时只提供检查更新', (tester) async {
      await _pumpSection(
        tester,
        currentVersion: '1.5.0',
        baselineVersion: '1.0.0',
        downloadBytes: 91226214,
      );

      expect(find.text('DSH 运行时'), findsOneWidget);
      expect(find.byKey(_currentKey), findsOneWidget);
      expect(find.byKey(_baselineKey), findsOneWidget);
      expect(find.text('当前 1.5.0'), findsOneWidget);
      expect(find.text('基线 1.0.0'), findsOneWidget);

      expect(find.byKey(_availableKey), findsNothing);
      expect(find.byKey(_applyKey), findsNothing);
      expect(find.byKey(_rollbackKey), findsNothing);
      expect(find.byKey(_progressKey), findsNothing);
      expect(find.byKey(_checkKey), findsOneWidget);
      expect(find.text('检查更新'), findsOneWidget);

      // 空闲切换说明与策略说明始终可见。
      expect(find.byKey(_idleNoteKey), findsOneWidget);
      expect(find.textContaining('空闲时切换运行时'), findsOneWidget);
      expect(find.text('每日检查，仅提示'), findsOneWidget);
      expect(find.text('手动检查'), findsOneWidget);
      expect(find.text('自动下载并更新'), findsOneWidget);
      // 提醒自动策略可能约 100MB 与手机流量。
      final body = _allText(tester);
      expect(body.contains('约 100 MB'), isTrue);
      expect(body.contains('手机流量'), isTrue);
    });

    testWidgets('版本未知时给出占位而不留空', (tester) async {
      await _pumpSection(tester, currentVersion: null, baselineVersion: null);

      expect(find.text('当前 未知'), findsOneWidget);
      expect(find.text('基线 —'), findsOneWidget);
    });

    testWidgets('点击检查更新触发回调，等待期间显示检查中并锁定按钮', (tester) async {
      final completer = Completer<void>();
      var checks = 0;
      await _pumpSection(
        tester,
        onCheckUpdate: () {
          checks++;
          return completer.future;
        },
      );

      await tester.tap(find.byKey(_checkKey));
      await tester.pump();

      expect(checks, 1);
      expect(find.text('检查中…'), findsOneWidget);
      expect(find.text('检查中'), findsOneWidget);
      expect(
        tester.widget<ButtonStyleButton>(find.byKey(_checkKey)).onPressed,
        isNull,
      );

      completer.complete();
      await tester.pump();
      await tester.pump();

      expect(find.text('检查更新'), findsOneWidget);
      expect(find.text('检查中'), findsNothing);
      expect(
        tester.widget<ButtonStyleButton>(find.byKey(_checkKey)).onPressed,
        isNotNull,
      );
    });

    testWidgets('有更新时显示可更新版本、大小与下载并更新按钮', (tester) async {
      var applied = 0;
      await _pumpSection(
        tester,
        availableVersion: '2.0.0',
        updateAvailable: true,
        downloadBytes: 91226214,
        onApplyUpdate: () async {
          applied++;
        },
      );

      expect(find.byKey(_availableKey), findsOneWidget);
      expect(find.text('可更新至 2.0.0'), findsOneWidget);
      expect(find.text('有新版本'), findsOneWidget);
      expect(find.text('下载并更新（约 87 MB）'), findsOneWidget);

      await tester.tap(find.byKey(_applyKey));
      await tester.pump();
      await tester.pump();

      expect(applied, 1);
    });

    testWidgets('更新大小未知时按钮不显示估算大小，空闲说明仍可见', (tester) async {
      await _pumpSection(
        tester,
        availableVersion: '2.0.0',
        updateAvailable: true,
        downloadBytes: null,
      );

      expect(find.text('下载并更新'), findsOneWidget);
      expect(find.byKey(_idleNoteKey), findsOneWidget);
    });

    testWidgets('更新进行中显示进度与字节并禁用全部动作', (tester) async {
      var checks = 0;
      var policyChanges = 0;
      await _pumpSection(
        tester,
        availableVersion: '2.0.5',
        updateAvailable: true,
        updateBusy: true,
        downloadBytes: 91226214,
        rollbackAvailable: true,
        progress: const AgentRuntimeInstallProgress(
          phase: AgentRuntimeInstallPhase.downloading,
          receivedBytes: 43 * 1024 * 1024,
          totalBytes: 87 * 1024 * 1024,
        ),
        onCheckUpdate: () async {
          checks++;
        },
        onPolicyChanged: (_) async {
          policyChanges++;
        },
      );

      expect(find.byKey(_progressKey), findsOneWidget);
      final bar = tester.widget<LinearProgressIndicator>(
        find.byKey(_progressKey),
      );
      expect(bar.value, closeTo(43 / 87, 0.001));
      expect(find.byKey(_progressTextKey), findsOneWidget);
      expect(find.textContaining('正在下载运行时更新'), findsOneWidget);
      expect(find.textContaining('49%'), findsOneWidget);
      expect(find.textContaining('43 MB / 87 MB'), findsOneWidget);
      expect(find.text('更新中'), findsOneWidget);

      expect(
        tester.widget<ButtonStyleButton>(find.byKey(_checkKey)).onPressed,
        isNull,
      );
      expect(
        tester.widget<ButtonStyleButton>(find.byKey(_applyKey)).onPressed,
        isNull,
      );
      expect(
        tester.widget<ButtonStyleButton>(find.byKey(_rollbackKey)).onPressed,
        isNull,
      );

      // 忙碌时点击不触发动作，也不影响信息展示。
      await tester.tap(
        find.byKey(const ValueKey<String>('dsh-runtime-policy-manual')),
      );
      await tester.pump();
      expect(policyChanges, 0);
      await tester.tap(find.byKey(_checkKey), warnIfMissed: false);
      await tester.pump();
      expect(checks, 0);
      expect(find.byKey(_availableKey), findsOneWidget);
      expect(find.byKey(_messageKey), findsNothing);
    });

    testWidgets('不同安装阶段显示对应的进度文案', (tester) async {
      for (final (phase, expected) in <(AgentRuntimeInstallPhase, String)>[
        (AgentRuntimeInstallPhase.verifyingArtifact, '正在校验更新包'),
        (AgentRuntimeInstallPhase.extracting, '正在解压运行时更新'),
        (AgentRuntimeInstallPhase.verifyingPayload, '正在校验运行时文件'),
        (AgentRuntimeInstallPhase.completed, '运行时更新已下载'),
      ]) {
        await _pumpSection(
          tester,
          updateBusy: true,
          progress: AgentRuntimeInstallProgress(phase: phase),
        );
        expect(
          find.textContaining(expected),
          findsOneWidget,
          reason: '阶段 $phase 应显示「$expected」',
        );
        expect(find.text('更新中'), findsOneWidget);
      }

      // 忙碌但还没有进度对象时显示「处理中」。
      await _pumpSection(tester, updateBusy: true);
      expect(find.text('处理中'), findsOneWidget);
      expect(find.byKey(_progressKey), findsNothing);
    });

    testWidgets('未下载时进度条为不确定状态', (tester) async {
      await _pumpSection(
        tester,
        updateBusy: true,
        progress: const AgentRuntimeInstallProgress(
          phase: AgentRuntimeInstallPhase.extracting,
          message: '正在解压更新包',
        ),
      );

      final bar = tester.widget<LinearProgressIndicator>(
        find.byKey(_progressKey),
      );
      expect(bar.value, isNull);
      expect(find.text('正在解压更新包'), findsOneWidget);
    });

    testWidgets('策略：默认每日检查仅提示，点其它档位触发回调，当前档位不重复触发', (tester) async {
      final changes = <RuntimeUpdatePolicy>[];
      await _pumpSection(
        tester,
        policy: RuntimeUpdatePolicy.notify,
        onPolicyChanged: (policy) async {
          changes.add(policy);
        },
      );

      expect(
        _policyOptionColor(tester, 'dsh-runtime-policy-notify'),
        ShelfPalette.bgDeep,
      );
      expect(
        _policyOptionColor(tester, 'dsh-runtime-policy-manual'),
        isNot(ShelfPalette.bgDeep),
      );
      expect(
        _policyOptionColor(tester, 'dsh-runtime-policy-automatic'),
        isNot(ShelfPalette.bgDeep),
      );

      await tester.tap(
        find.byKey(const ValueKey<String>('dsh-runtime-policy-notify')),
      );
      await tester.pump();
      expect(changes, isEmpty);

      await tester.tap(
        find.byKey(const ValueKey<String>('dsh-runtime-policy-manual')),
      );
      await tester.pump();
      expect(changes, [RuntimeUpdatePolicy.manual]);

      await tester.tap(
        find.byKey(const ValueKey<String>('dsh-runtime-policy-automatic')),
      );
      await tester.pump();
      expect(changes, [
        RuntimeUpdatePolicy.manual,
        RuntimeUpdatePolicy.automatic,
      ]);

      final body = _allText(tester);
      expect(body.contains('默认。每天检查一次新版本'), isTrue);
      expect(body.contains('约 100 MB'), isTrue);
      expect(body.contains('手机流量下请注意'), isTrue);
    });

    testWidgets('策略为手动时选中手动档位，自动档位显示选中', (tester) async {
      await _pumpSection(tester, policy: RuntimeUpdatePolicy.manual);

      expect(
        _policyOptionColor(tester, 'dsh-runtime-policy-manual'),
        ShelfPalette.bgDeep,
      );
      expect(
        _policyOptionColor(tester, 'dsh-runtime-policy-notify'),
        isNot(ShelfPalette.bgDeep),
      );

      await _pumpSection(tester, policy: RuntimeUpdatePolicy.automatic);

      expect(
        _policyOptionColor(tester, 'dsh-runtime-policy-automatic'),
        ShelfPalette.bgDeep,
      );
    });

    testWidgets('回退需要二次确认：取消不调用，确认后才调用', (tester) async {
      var rollbacks = 0;
      await _pumpSection(
        tester,
        rollbackAvailable: true,
        onRollback: () async {
          rollbacks++;
        },
      );

      expect(find.text('回退到上一版本'), findsOneWidget);

      await tester.tap(find.byKey(_rollbackKey));
      await tester.pumpAndSettle();

      expect(find.text('回退 DSH 运行时？'), findsOneWidget);
      expect(find.textContaining('切回上一个已安装的运行时版本'), findsOneWidget);

      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('取消'),
        ),
      );
      await tester.pumpAndSettle();

      expect(rollbacks, 0);
      expect(find.text('回退 DSH 运行时？'), findsNothing);

      await tester.tap(find.byKey(_rollbackKey));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('回退'),
        ),
      );
      await tester.pumpAndSettle();

      expect(rollbacks, 1);
      expect(find.text('回退 DSH 运行时？'), findsNothing);
    });

    testWidgets('显示控制器消息（检查结果或错误）且不遮挡检查按钮', (tester) async {
      await _pumpSection(tester, message: '检查更新失败：无法连接更新源');

      expect(find.byKey(_messageKey), findsOneWidget);
      expect(find.text('检查更新失败：无法连接更新源'), findsOneWidget);
      expect(find.byKey(_checkKey), findsOneWidget);
      expect(find.byKey(_currentKey), findsOneWidget);
    });

    testWidgets('动作抛异常后按钮恢复可用，不会卡死在忙碌态', (tester) async {
      await _pumpSection(
        tester,
        availableVersion: '2.0.0',
        updateAvailable: true,
        onApplyUpdate: () async {
          throw StateError('boom');
        },
      );

      await tester.tap(find.byKey(_applyKey));
      await tester.pump();
      await tester.pump();

      expect(
        tester.widget<ButtonStyleButton>(find.byKey(_applyKey)).onPressed,
        isNotNull,
      );
      expect(find.text('正在更新…'), findsNothing);
      expect(find.text('更新中'), findsNothing);
    });

    testWidgets('外部锁定（如切换接入模式）只禁用动作，不隐藏任何信息', (tester) async {
      var checks = 0;
      await _pumpSection(
        tester,
        actionsLocked: true,
        currentVersion: '1.5.0',
        baselineVersion: '1.0.0',
        availableVersion: '2.0.0',
        updateAvailable: true,
        rollbackAvailable: true,
        downloadBytes: 91226214,
        message: '发现新版本 2.0.0',
        onCheckUpdate: () async {
          checks++;
        },
      );

      expect(find.byKey(_currentKey), findsOneWidget);
      expect(find.byKey(_baselineKey), findsOneWidget);
      expect(find.byKey(_availableKey), findsOneWidget);
      expect(find.byKey(_messageKey), findsOneWidget);
      expect(find.byKey(_idleNoteKey), findsOneWidget);
      expect(find.byKey(_checkKey), findsOneWidget);
      expect(find.byKey(_applyKey), findsOneWidget);
      expect(find.byKey(_rollbackKey), findsOneWidget);

      expect(
        tester.widget<ButtonStyleButton>(find.byKey(_checkKey)).onPressed,
        isNull,
      );
      expect(
        tester.widget<ButtonStyleButton>(find.byKey(_applyKey)).onPressed,
        isNull,
      );
      expect(
        tester.widget<ButtonStyleButton>(find.byKey(_rollbackKey)).onPressed,
        isNull,
      );

      await tester.tap(find.byKey(_checkKey), warnIfMissed: false);
      await tester.pump();
      expect(checks, 0);
    });

    testWidgets('运行时就绪与下载完成分开：就绪由外部状态决定，下载完成不算就绪', (tester) async {
      await _pumpSection(
        tester,
        runtimeReady: true,
        currentVersion: '1.5.0',
        baselineVersion: '1.0.0',
      );
      expect(find.text('已就绪'), findsOneWidget);
      expect(find.text('有新版本'), findsNothing);

      // 有可更新版本时优先提示新版本，不显示「已就绪」。
      await _pumpSection(
        tester,
        runtimeReady: true,
        updateAvailable: true,
        availableVersion: '2.0.0',
      );
      expect(find.text('已就绪'), findsNothing);
      expect(find.text('有新版本'), findsOneWidget);

      // 下载/校验完成只说明更新包有效，不显示就绪，改为提示仍需激活与确认宿主。
      await _pumpSection(
        tester,
        updateBusy: true,
        progress: const AgentRuntimeInstallProgress(
          phase: AgentRuntimeInstallPhase.completed,
        ),
      );
      expect(
        find.byKey(
          const ValueKey<String>('dsh-runtime-download-complete-note'),
        ),
        findsOneWidget,
      );
      expect(find.textContaining('仍需激活并确认宿主就绪'), findsOneWidget);
      expect(find.text('已就绪'), findsNothing);
    });

    testWidgets('手机窄屏 320 宽 + 2.0 字体缩放：可滚动到各操作并完成点击', (tester) async {
      final completer = Completer<void>();
      final policyChanges = <RuntimeUpdatePolicy>[];
      var checks = 0;
      var applied = 0;
      await _pumpSection(
        tester,
        size: const Size(320, 640),
        textScale: 2.0,
        currentVersion: '1.5.0',
        baselineVersion: '1.0.0',
        availableVersion: '2.0.0',
        updateAvailable: true,
        rollbackAvailable: true,
        downloadBytes: 91226214,
        onCheckUpdate: () {
          checks++;
          return completer.future;
        },
        onApplyUpdate: () async {
          applied++;
        },
        onPolicyChanged: (policy) async {
          policyChanges.add(policy);
        },
      );

      expect(tester.takeException(), isNull);

      await tester.ensureVisible(find.byKey(_applyKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(_applyKey));
      await tester.pump();
      await tester.pump();
      expect(applied, 1);

      await tester.ensureVisible(find.byKey(_checkKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(_checkKey));
      await tester.pump();
      expect(checks, 1);
      expect(find.text('检查中…'), findsOneWidget);
      completer.complete();
      await tester.pump();
      await tester.pump();

      final policyFinder = find.byKey(
        const ValueKey<String>('dsh-runtime-policy-automatic'),
      );
      await tester.ensureVisible(policyFinder);
      await tester.pumpAndSettle();
      await tester.tap(policyFinder);
      await tester.pump();
      await tester.pump();
      expect(policyChanges, [RuntimeUpdatePolicy.automatic]);

      // 大字体下回退确认对话框也能完整操作。
      await tester.ensureVisible(find.byKey(_rollbackKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(_rollbackKey));
      await tester.pumpAndSettle();
      expect(find.text('回退 DSH 运行时？'), findsOneWidget);
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('取消'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('回退 DSH 运行时？'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}
