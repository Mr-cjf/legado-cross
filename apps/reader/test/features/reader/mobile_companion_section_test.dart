import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/presentation/mobile_companion_section.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:material_ui/material_ui.dart';

const ValueKey<String> _dialogKey = ValueKey<String>('mobile-companion-dialog');
const ValueKey<String> _fieldKey = ValueKey<String>(
  'mobile-companion-pairing-code-field',
);
const ValueKey<String> _pairKey = ValueKey<String>(
  'mobile-companion-pair-button',
);
const ValueKey<String> _closeKey = ValueKey<String>(
  'mobile-companion-close-button',
);
const ValueKey<String> _unpairKey = ValueKey<String>(
  'mobile-companion-unpair-button',
);
const ValueKey<String> _errorKey = ValueKey<String>('mobile-companion-error');
const ValueKey<String> _noticeKey = ValueKey<String>(
  'mobile-companion-notice',
);

Widget _scaledApp({
  required Widget home,
  double textScale = 1.0,
}) {
  return MaterialApp(
    theme: buildShelfTheme(),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(
        context,
      ).copyWith(textScaler: TextScaler.linear(textScale)),
      child: child!,
    ),
    home: home,
  );
}

void _useSize(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _pumpEntry(
  WidgetTester tester, {
  required bool paired,
  VoidCallback? onOpen,
  double textScale = 1.0,
  Size size = const Size(420, 800),
}) async {
  _useSize(tester, size);
  await tester.pumpWidget(
    _scaledApp(
      textScale: textScale,
      home: Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(12),
          child: MobileCompanionEntryCard(
            paired: paired,
            onOpen: onOpen ?? () {},
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

Future<void> _pumpDialog(
  WidgetTester tester, {
  bool paired = false,
  bool busy = false,
  Future<String?> Function(String code)? onPair,
  Future<String?> Function()? onUnpair,
  double textScale = 1.0,
  Size size = const Size(480, 1200),
}) async {
  _useSize(tester, size);
  await tester.pumpWidget(
    _scaledApp(
      textScale: textScale,
      home: Scaffold(
        body: Center(
          child: MobileCompanionDialog(
            paired: paired,
            busy: busy,
            onPair: onPair ?? (_) async => null,
            onUnpair: onUnpair ?? () async => null,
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

void main() {
  group('MobileCompanionEntryCard', () {
    testWidgets('未配对时显示「未配对」与查看说明入口，点击触发打开回调', (tester) async {
      var opens = 0;
      await _pumpEntry(tester, paired: false, onOpen: () => opens++);

      expect(find.text('本机伴侣（实验性）'), findsOneWidget);
      expect(find.text('未配对'), findsOneWidget);
      expect(find.textContaining('Android 暂无官方原生发行包'), findsOneWidget);
      expect(find.text('查看说明并配对'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey<String>('mobile-companion-open-button')),
      );
      expect(opens, 1);
    });

    testWidgets('已保存配对时显示「已保存配对」与管理入口', (tester) async {
      await _pumpEntry(tester, paired: true);

      // 本地保存的配对记录不代表伴侣在线，文案不写「已配对」。
      expect(find.text('已保存配对'), findsOneWidget);
      expect(find.text('已配对'), findsNothing);
      expect(find.text('管理与解除绑定'), findsOneWidget);
    });

    testWidgets('320 宽 + 2.0 字体缩放时不溢出', (tester) async {
      await _pumpEntry(
        tester,
        paired: false,
        size: const Size(320, 640),
        textScale: 2.0,
      );

      expect(tester.takeException(), isNull);
      await tester.ensureVisible(
        find.byKey(const ValueKey<String>('mobile-companion-open-button')),
      );
      await tester.pumpAndSettle();
      expect(find.text('本机伴侣（实验性）'), findsOneWidget);
    });
  });

  group('MobileCompanionDialog', () {
    testWidgets('未配对时说明 Android 无官方原生包、Termux + Ubuntu、bridge 脚本与安全边界', (tester) async {
      await _pumpDialog(tester, paired: false);

      expect(find.byKey(_dialogKey), findsOneWidget);
      expect(find.text('本机伴侣（实验性）'), findsOneWidget);
      expect(find.text('未配对'), findsOneWidget);
      expect(find.byKey(_noticeKey), findsOneWidget);
      expect(find.byKey(_fieldKey), findsOneWidget);
      expect(find.byKey(_pairKey), findsOneWidget);
      expect(find.byKey(_unpairKey), findsNothing);

      final body = _allText(tester);
      for (final expected in <String>[
        'Android 暂无官方原生发行包',
        '实验性',
        'Termux + Ubuntu',
        '初次使用需自行在手机上安装',
        'scripts/dsh/mobile_bridge.py',
        'docs/android-dsh.md',
        '使用期间请保持它在前台',
        '只与可信的本机环境配对',
        '模型 API Key',
        '本机 MCP 授权',
        'PRoot 不隔离同一用户的数据',
      ]) {
        expect(body.contains(expected), isTrue, reason: '缺少说明文案：$expected');
      }
      // 不声称 iOS 支持，也不出现 iOS 字样。
      expect(body.toLowerCase().contains('ios'), isFalse);
    });

    testWidgets('配对码隐藏输入、不回显、不记录，配置辅助说明清晰', (tester) async {
      await _pumpDialog(tester, paired: false);

      final field = tester.widget<TextField>(find.byKey(_fieldKey));
      expect(field.obscureText, isTrue);
      expect(field.enableSuggestions, isFalse);
      expect(field.autocorrect, isFalse);
      expect(field.enableInteractiveSelection, isTrue);
      expect(field.decoration?.labelText, '配对码');
      expect(field.decoration?.helperText, contains('隐藏'));
      expect(field.decoration?.helperText, contains('不回显'));
      expect(field.decoration?.helperText, contains('不会记录或保存'));
      expect(field.decoration?.helperText, contains('关闭本窗口后即清除'));

      await tester.enterText(find.byKey(_fieldKey), 'secret-code-123');

      // 界面上没有任何可见文字回显配对码。
      expect(_allText(tester).contains('secret-code-123'), isFalse);
    });

    testWidgets('空配对码不调用回调并提示', (tester) async {
      var calls = 0;
      await _pumpDialog(
        tester,
        paired: false,
        onPair: (_) async {
          calls++;
          return null;
        },
      );

      await tester.tap(find.byKey(_pairKey));
      await tester.pump();

      expect(calls, 0);
      expect(find.text('请输入配对码'), findsOneWidget);
      expect(
        tester.widget<ButtonStyleButton>(find.byKey(_pairKey)).onPressed,
        isNotNull,
      );
    });

    testWidgets(
      '提交去掉首尾空白的配对码；等待期间禁用输入并显示配对中，完成后清空输入',
      (tester) async {
        final received = <String>[];
        final completer = Completer<String?>();
        await _pumpDialog(
          tester,
          paired: false,
          onPair: (code) {
            received.add(code);
            return completer.future;
          },
        );

        await tester.enterText(find.byKey(_fieldKey), '  a1b2-c3d4  ');
        await tester.tap(find.byKey(_pairKey));
        await tester.pump();

        expect(received, ['a1b2-c3d4']);
        expect(find.text('配对中…'), findsOneWidget);
        expect(tester.widget<TextField>(find.byKey(_fieldKey)).enabled, isFalse);
        expect(
          tester.widget<ButtonStyleButton>(find.byKey(_pairKey)).onPressed,
          isNull,
        );

        completer.complete(null);
        await tester.pump();
        await tester.pump();

        expect(find.text('配对中…'), findsNothing);
        final field = tester.widget<TextField>(find.byKey(_fieldKey));
        expect(field.controller!.text, isEmpty);
        expect(field.enabled, isTrue);
        expect(find.byKey(_errorKey), findsNothing);
        expect(_allText(tester).contains('a1b2-c3d4'), isFalse);
      },
    );

    testWidgets('配对失败时显示错误并清空输入，可再次尝试', (tester) async {
      var calls = 0;
      await _pumpDialog(
        tester,
        paired: false,
        onPair: (_) async {
          calls++;
          return '配对码无效或已过期';
        },
      );

      await tester.enterText(find.byKey(_fieldKey), 'bad-code');
      await tester.tap(find.byKey(_pairKey));
      await tester.pump();
      await tester.pump();

      expect(calls, 1);
      expect(find.byKey(_errorKey), findsOneWidget);
      expect(find.text('配对码无效或已过期'), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byKey(_fieldKey)).controller!.text,
        isEmpty,
      );
      expect(_allText(tester).contains('bad-code'), isFalse);

      final button = tester.widget<ButtonStyleButton>(find.byKey(_pairKey));
      expect(button.onPressed, isNotNull);
    });

    testWidgets('配对回调抛异常时显示可读错误且不卡住界面', (tester) async {
      await _pumpDialog(
        tester,
        paired: false,
        onPair: (_) async {
          throw StateError('boom');
        },
      );

      await tester.enterText(find.byKey(_fieldKey), 'code');
      await tester.tap(find.byKey(_pairKey));
      await tester.pump();
      await tester.pump();

      expect(find.text('配对失败，请确认本机伴侣已在前台运行后重试'), findsOneWidget);
      expect(
        tester.widget<ButtonStyleButton>(find.byKey(_pairKey)).onPressed,
        isNotNull,
      );
    });

    testWidgets('键盘提交（完成键）同样触发配对', (tester) async {
      final received = <String>[];
      await _pumpDialog(
        tester,
        paired: false,
        onPair: (code) async {
          received.add(code);
          return null;
        },
      );

      await tester.enterText(find.byKey(_fieldKey), 'keyboard-code');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      await tester.pump();

      expect(received, ['keyboard-code']);
    });

    testWidgets('busy 时禁用输入与配对，但说明与提示始终显示', (tester) async {
      await _pumpDialog(tester, paired: false, busy: true);

      expect(find.byKey(_noticeKey), findsOneWidget);
      expect(find.byKey(_dialogKey), findsOneWidget);
      expect(tester.widget<TextField>(find.byKey(_fieldKey)).enabled, isFalse);
      expect(
        tester.widget<ButtonStyleButton>(find.byKey(_pairKey)).onPressed,
        isNull,
      );

      await tester.tap(find.byKey(_pairKey), warnIfMissed: false);
      await tester.pump();
      expect(tester.takeException(), isNull);
    });

    testWidgets('已配对时显示解除绑定；取消确认不调用，确认后才调用', (tester) async {
      var unpairs = 0;
      await _pumpDialog(
        tester,
        paired: true,
        onUnpair: () async {
          unpairs++;
          return null;
        },
      );

      expect(find.byKey(_fieldKey), findsNothing);
      expect(find.byKey(_pairKey), findsNothing);
      expect(find.text('已保存配对'), findsOneWidget);
      expect(find.byKey(_unpairKey), findsOneWidget);

      await tester.tap(find.byKey(_unpairKey));
      await tester.pumpAndSettle();
      expect(find.text('解除本机伴侣绑定？'), findsOneWidget);
      expect(find.textContaining('伴侣未运行或离线时也可解除'), findsOneWidget);
      expect(find.textContaining('重新输入配对码即可恢复'), findsOneWidget);

      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('取消'),
        ),
      );
      await tester.pumpAndSettle();
      expect(unpairs, 0);
      expect(find.byKey(_unpairKey), findsOneWidget);

      await tester.tap(find.byKey(_unpairKey));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('解除绑定'),
        ),
      );
      await tester.pumpAndSettle();
      expect(unpairs, 1);
    });

    testWidgets('解除绑定失败时显示错误并可重试', (tester) async {
      await _pumpDialog(
        tester,
        paired: true,
        onUnpair: () async => '无法连接本机伴侣',
      );

      await tester.tap(find.byKey(_unpairKey));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('解除绑定'),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(_errorKey), findsOneWidget);
      expect(find.text('无法连接本机伴侣'), findsOneWidget);
      expect(
        tester.widget<ButtonStyleButton>(find.byKey(_unpairKey)).onPressed,
        isNotNull,
      );
    });

    testWidgets('320 宽 + 2.0 字体缩放：说明与配对操作可滚动可达', (tester) async {
      final received = <String>[];
      await _pumpDialog(
        tester,
        paired: false,
        size: const Size(320, 640),
        textScale: 2.0,
        onPair: (code) async {
          received.add(code);
          return null;
        },
      );

      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.byKey(_fieldKey));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(_fieldKey), 'narrow-code');
      await tester.ensureVisible(find.byKey(_pairKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(_pairKey));
      await tester.pump();
      await tester.pump();

      expect(received, ['narrow-code']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('320 宽 + 2.0 字体缩放：已配对时解除绑定确认可达', (tester) async {
      var unpairs = 0;
      await _pumpDialog(
        tester,
        paired: true,
        size: const Size(320, 640),
        textScale: 2.0,
        onUnpair: () async {
          unpairs++;
          return null;
        },
      );

      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.byKey(_unpairKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(_unpairKey));
      await tester.pumpAndSettle();
      expect(find.text('解除本机伴侣绑定？'), findsOneWidget);
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('解除绑定'),
        ),
      );
      await tester.pumpAndSettle();
      expect(unpairs, 1);
      expect(tester.takeException(), isNull);
    });
  });

  group('showMobileCompanionDialog', () {
    testWidgets('随 listenable 更新绑定状态；成功后显示已保存配对；关闭后配对码销毁', (tester) async {
      _useSize(tester, const Size(480, 1200));
      final paired = ValueNotifier<bool>(false);
      addTearDown(paired.dispose);
      final codes = <String>[];
      await tester.pumpWidget(
        _scaledApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showMobileCompanionDialog(
                  context,
                  listenable: paired,
                  isPaired: () => paired.value,
                  isBusy: () => false,
                  onPair: (code) async {
                    codes.add(code);
                    paired.value = true;
                    return null;
                  },
                  onUnpair: () async {
                    paired.value = false;
                    return null;
                  },
                ),
                child: const Text('打开伴侣'),
              ),
            ),
          ),
        ),
      );

      // 第一次打开：输入后直接关闭，配对码不应提交或保留。
      await tester.tap(find.text('打开伴侣'));
      await tester.pumpAndSettle();
      expect(find.byKey(_dialogKey), findsOneWidget);
      await tester.enterText(find.byKey(_fieldKey), 'first-secret');
      await tester.tap(find.byKey(_closeKey));
      await tester.pumpAndSettle();
      expect(find.byKey(_dialogKey), findsNothing);
      expect(codes, isEmpty);

      // 再次打开：输入为空，说明文字不回显旧配对码。
      await tester.tap(find.text('打开伴侣'));
      await tester.pumpAndSettle();
      final field = tester.widget<TextField>(find.byKey(_fieldKey));
      expect(field.controller!.text, isEmpty);
      expect(_allText(tester).contains('first-secret'), isFalse);

      // 配对成功后随 listenable 切换为已配对，输入框消失。
      await tester.enterText(find.byKey(_fieldKey), 'second-secret');
      await tester.tap(find.byKey(_pairKey));
      await tester.pumpAndSettle();

      expect(codes, ['second-secret']);
      expect(find.byKey(_fieldKey), findsNothing);
      expect(find.byKey(_unpairKey), findsOneWidget);
      expect(find.text('已保存配对'), findsOneWidget);
      expect(_allText(tester).contains('second-secret'), isFalse);

      // 解除绑定后随 listenable 回到未配对。
      await tester.tap(find.byKey(_unpairKey));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('解除绑定'),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(_fieldKey), findsOneWidget);
      expect(find.text('未配对'), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byKey(_fieldKey)).controller!.text,
        isEmpty,
      );
    });
  });
}
