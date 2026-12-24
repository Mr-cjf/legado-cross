import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/legado_core.dart';
import 'package:legado_cross/features/reader/data/reader_controller.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/features/reader/data/source_import_service.dart';
import 'package:legado_cross/features/reader/presentation/add_source_dialog.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:material_ui/material_ui.dart';

const String _fileSourceJson =
    '{"bookSourceUrl":"https://example.test/from-file",'
    '"bookSourceName":"文件书源",'
    '"searchUrl":"https://example.test/file/s?q={{key}}"}';

const String _oldSourceJson =
    '{"bookSourceUrl":"https://example.test/old",'
    '"bookSourceName":"旧书源",'
    '"searchUrl":"https://example.test/old/s?q={{key}}"}';

const String _invalidSourceJson =
    '{"bookSourceUrl":"","bookSourceName":"无效书源"}';

const String _manualInput = 'https://example.test/manual.json';

typedef _PickFileHandler = Future<SourceImportOutcome?> Function(
  SourceImportService service,
);

/// 只覆写文件选择入口：成功路径仍交给基类 [SourceImportService.importJsonText]。
class _FakeFileImportService extends SourceImportService {
  _FakeFileImportService(super.services, {this.onPickFile});

  final _PickFileHandler? onPickFile;
  int pickCalls = 0;

  @override
  Future<SourceImportOutcome?> pickAndImportFile() {
    pickCalls += 1;
    final handler = onPickFile;
    if (handler == null) return Future<SourceImportOutcome?>.value();
    return handler(this);
  }
}

class _Host {
  _Host({required this.controller, required this.importService});

  final ReaderController controller;
  final _FakeFileImportService importService;
  late Future<int> dialogResult;
}

Future<_Host> _pumpHost(
  WidgetTester tester, {
  Size size = const Size(390, 844),
  double textScale = 1.0,
  _PickFileHandler? onPickFile,
  List<String> initialJson = const <String>[],
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

  final services = createDefaultAppServices();
  if (initialJson.isNotEmpty) {
    final seeder = SourceImportService(services);
    for (final json in initialJson) {
      await seeder.importJsonText(json);
    }
  }
  final fake = _FakeFileImportService(services, onPickFile: onPickFile);
  final controller = ReaderController(
    storage: InMemoryReaderStorage(),
    services: services,
  );
  addTearDown(controller.dispose);
  final host = _Host(controller: controller, importService: fake);

  await tester.pumpWidget(
    MaterialApp(
      theme: buildShelfTheme(),
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: FilledButton(
              onPressed: () {
                host.dialogResult = showAddSourceDialog(
                  context,
                  controller: controller,
                  importService: fake,
                );
              },
              child: const Text('打开添加书源'),
            ),
          ),
        ),
      ),
    ),
  );
  return host;
}

Future<void> _openAddSourceDialog(WidgetTester tester) async {
  await tester.tap(find.text('打开添加书源'));
  await tester.pumpAndSettle();
  expect(find.text('添加书源'), findsOneWidget);
}

ButtonStyleButton _buttonForLabel(WidgetTester tester, String label) {
  final finder = find.ancestor(
    of: find.text(label),
    matching: find.byWidgetPredicate((widget) => widget is ButtonStyleButton),
  );
  expect(finder, findsWidgets, reason: '应能找到文字为「$label」的按钮');
  return tester.widget<ButtonStyleButton>(finder.first);
}

bool _isEnabled(WidgetTester tester, String label) =>
    _buttonForLabel(tester, label).onPressed != null;

String _inputText(WidgetTester tester) =>
    tester.widget<TextField>(find.byType(TextField)).controller!.text;

String _selectedDropdownValue(WidgetTester tester) => tester
    .widget<DropdownButton<String>>(find.byType(DropdownButton<String>))
    .value!;

void main() {
  group('添加书源 · 文件导入', () {
    testWidgets('输入阶段展示新的文件导入入口与精简后的文案', (tester) async {
      await _pumpHost(tester, size: const Size(1280, 800));
      await _openAddSourceDialog(tester);

      expect(find.text('添加书源'), findsOneWidget);
      expect(find.text('选个书源文件，或粘贴链接 / JSON。'), findsOneWidget);
      expect(find.text('从文件导入'), findsOneWidget);
      expect(find.byIcon(Icons.folder_open_rounded), findsOneWidget);
      expect(
        find.text('支持 UTF-8 编码的 .json 或 .txt 书源，最大 16 MiB。相同地址会更新。'),
        findsOneWidget,
      );
      expect(find.text('或'), findsOneWidget);
      expect(find.text('书源链接或 JSON'), findsOneWidget);
      expect(find.byType(TextField), findsOneWidget);
      expect(find.text('导入书源'), findsOneWidget);
      expect(find.text('取消'), findsOneWidget);
      // 旧的长说明与底部提示已移除，减少阅读负担。
      expect(find.textContaining('支持两种方式'), findsNothing);
      expect(find.textContaining('书源会保存在本机'), findsNothing);
      // 文件导入是与文本框同宽的独立操作。
      final fileButton = find.byWidgetPredicate(
        (widget) => widget is OutlinedButton,
      );
      expect(fileButton, findsOneWidget);
      final buttonWidth = tester.getSize(fileButton).width;
      final fieldWidth = tester.getSize(find.byType(TextField)).width;
      expect(buttonWidth, greaterThan(400));
      expect(buttonWidth, closeTo(fieldWidth, 0.5));
      expect(_isEnabled(tester, '从文件导入'), isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('小屏与较大字号下输入阶段与错误提示都不溢出', (tester) async {
      const screenHeight = 568.0;
      await _pumpHost(
        tester,
        size: const Size(320, screenHeight),
        textScale: 1.6,
      );
      await _openAddSourceDialog(tester);
      expect(tester.takeException(), isNull);

      expect(find.text('从文件导入'), findsOneWidget);
      expect(find.text('或'), findsOneWidget);
      expect(
        tester.getBottomRight(find.text('取消')).dy,
        lessThanOrEqualTo(screenHeight),
      );
      expect(
        tester.getBottomRight(find.text('导入书源')).dy,
        lessThanOrEqualTo(screenHeight),
      );

      await tester.tap(find.text('导入书源'));
      await tester.pump();
      expect(find.textContaining('请先粘贴书源'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('小屏下仍可直接从文件导入并进入搜索阶段', (tester) async {
      await _pumpHost(
        tester,
        size: const Size(320, 568),
        onPickFile: (service) => service.importJsonText(_fileSourceJson),
      );
      await _openAddSourceDialog(tester);

      await tester.tap(find.text('从文件导入'));
      await tester.pumpAndSettle();

      expect(find.text('搜索并加入书架'), findsOneWidget);
      expect(find.text('成功导入 1 个书源。'), findsOneWidget);
      expect(find.text('导入书源'), findsNothing);
      expect(find.text('取消'), findsNothing);
      expect(find.text('完成'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('文本框为空时可直接从文件导入并进入搜索阶段', (tester) async {
      final host = await _pumpHost(
        tester,
        onPickFile: (service) => service.importJsonText(_fileSourceJson),
      );
      await _openAddSourceDialog(tester);

      // 先从粘贴入口触发空文本提示，确认文件导入不受它影响。
      await tester.tap(find.text('导入书源'));
      await tester.pump();
      expect(find.textContaining('请先粘贴书源'), findsOneWidget);

      await tester.tap(find.text('从文件导入'));
      await tester.pumpAndSettle();

      expect(host.importService.pickCalls, 1);
      expect(find.textContaining('请先粘贴书源'), findsNothing);
      expect(find.text('搜索并加入书架'), findsOneWidget);
      expect(find.text('成功导入 1 个书源。'), findsOneWidget);
      expect(find.text('文件书源'), findsOneWidget);
      expect(find.text('搜索关键词'), findsOneWidget);
      // 选文件后直接导入，不需要把内容填入文本框。
      expect(host.controller.books, isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('文件导入部分成功时展示摘要并选中新增的可搜索书源', (tester) async {
      final host = await _pumpHost(
        tester,
        initialJson: const [_oldSourceJson],
        onPickFile: (service) =>
            service.importJsonText('[$_fileSourceJson, $_invalidSourceJson]'),
      );
      await _openAddSourceDialog(tester);

      await tester.tap(find.text('从文件导入'));
      await tester.pumpAndSettle();

      expect(host.importService.pickCalls, 1);
      expect(find.text('搜索并加入书架'), findsOneWidget);
      expect(find.text('成功导入 1 个书源，另有 1 个未通过校验。'), findsOneWidget);
      expect(find.textContaining('第 2 个'), findsOneWidget);
      expect(find.text('选择要搜索的书源'), findsOneWidget);
      expect(_selectedDropdownValue(tester), 'https://example.test/from-file');
      expect(tester.takeException(), isNull);
    });

    testWidgets('用户取消系统选择后保留手填内容和原错误提示', (tester) async {
      final pending = Completer<SourceImportOutcome?>();
      final host = await _pumpHost(tester, onPickFile: (_) => pending.future);
      await _openAddSourceDialog(tester);

      await tester.enterText(find.byType(TextField), '这不是书源 JSON');
      await tester.pump();
      await tester.tap(find.text('导入书源'));
      await tester.pumpAndSettle();
      expect(find.textContaining('书源格式不正确'), findsOneWidget);

      await tester.tap(find.text('从文件导入'));
      await tester.pump();
      await tester.pump();

      expect(find.text('正在导入文件…'), findsOneWidget);
      expect(find.text('从文件导入'), findsNothing);
      expect(_isEnabled(tester, '正在导入文件…'), isFalse);
      expect(_isEnabled(tester, '导入书源'), isFalse);
      expect(_isEnabled(tester, '取消'), isFalse);

      pending.complete(null);
      await tester.pumpAndSettle();

      expect(host.importService.pickCalls, 1);
      expect(find.text('添加书源'), findsOneWidget);
      expect(find.text('搜索并加入书架'), findsNothing);
      // 手填内容与原错误提示原样恢复。
      expect(_inputText(tester), '这不是书源 JSON');
      expect(find.textContaining('书源格式不正确'), findsOneWidget);
      // 按钮状态恢复，未卡在忙碌态。
      expect(find.text('正在导入文件…'), findsNothing);
      expect(find.text('从文件导入'), findsOneWidget);
      expect(_isEnabled(tester, '从文件导入'), isTrue);
      expect(_isEnabled(tester, '导入书源'), isTrue);
      expect(_isEnabled(tester, '取消'), isTrue);

      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
      expect(await host.dialogResult, 0);
    });

    testWidgets('文件读取或导入失败时给出友好提示且可重试，不泄露路径与堆栈', (tester) async {
      const secretDetail =
          r'FileSystemException: Cannot open file, '
          r'path = C:\Users\reader\secret\book.json (OS Error: Access is denied)';
      var attempt = 0;
      final host = await _pumpHost(
        tester,
        onPickFile: (service) async {
          attempt += 1;
          if (attempt == 1) {
            throw const SourceImportException(
              '读取文件失败，请确认文件可以访问后再试。',
              detail: secretDetail,
            );
          }
          if (attempt == 2) {
            throw StateError(
              '$secretDetail\n#0      _readFile (package:file/local.dart:1:1)',
            );
          }
          return service.importJsonText(_fileSourceJson);
        },
      );
      await _openAddSourceDialog(tester);
      await tester.enterText(find.byType(TextField), _manualInput);
      await tester.pump();

      // 第一次：业务异常展示友好文案，不展示 detail。
      await tester.tap(find.text('从文件导入'));
      await tester.pumpAndSettle();

      expect(host.importService.pickCalls, 1);
      expect(find.text('读取文件失败，请确认文件可以访问后再试。'), findsOneWidget);
      expect(find.textContaining('secret'), findsNothing);
      expect(find.textContaining('FileSystemException'), findsNothing);
      expect(find.textContaining('#0'), findsNothing);
      expect(find.text('搜索并加入书架'), findsNothing);
      // 失败不清除手填内容，按钮可再次点击。
      expect(_inputText(tester), _manualInput);
      expect(find.text('从文件导入'), findsOneWidget);
      expect(_isEnabled(tester, '从文件导入'), isTrue);

      // 第二次：未知异常统一兜底，同样不泄露技术信息。
      await tester.tap(find.text('从文件导入'));
      await tester.pumpAndSettle();

      expect(host.importService.pickCalls, 2);
      expect(find.text('导入书源时出了点问题，请稍后重试。'), findsOneWidget);
      expect(find.textContaining('secret'), findsNothing);
      expect(find.textContaining('StateError'), findsNothing);
      expect(find.textContaining('#0'), findsNothing);
      expect(_inputText(tester), _manualInput);

      // 第三次：重选文件成功，进入搜索阶段。
      await tester.tap(find.text('从文件导入'));
      await tester.pumpAndSettle();

      expect(host.importService.pickCalls, 3);
      expect(find.text('搜索并加入书架'), findsOneWidget);
      expect(find.text('成功导入 1 个书源。'), findsOneWidget);
      expect(find.text('文件书源'), findsOneWidget);
      expect(find.textContaining('secret'), findsNothing);
      expect(find.textContaining('导入书源时出了点问题'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('文件导入进行中禁用按钮，忽略重复点击并拦截关闭', (tester) async {
      final pending = Completer<SourceImportOutcome?>();
      final host = await _pumpHost(tester, onPickFile: (_) => pending.future);
      await _openAddSourceDialog(tester);

      await tester.tap(find.text('从文件导入'));
      await tester.pump();
      await tester.pump();

      expect(find.text('正在导入文件…'), findsOneWidget);
      expect(find.text('从文件导入'), findsNothing);
      expect(find.text('导入书源'), findsOneWidget);
      expect(_isEnabled(tester, '正在导入文件…'), isFalse);
      expect(_isEnabled(tester, '导入书源'), isFalse);
      expect(_isEnabled(tester, '取消'), isFalse);
      final closeButton = tester.widget<IconButton>(
        find.widgetWithIcon(IconButton, Icons.close_rounded),
      );
      expect(closeButton.onPressed, isNull);
      expect(tester.widget<TextField>(find.byType(TextField)).enabled, isFalse);

      // 忙碌时返回键应被 PopScope 拦截，点击遮罩也不能关闭对话框。
      final popScope = tester.widget<PopScope>(
        find
            .ancestor(of: find.byType(Dialog), matching: find.byType(PopScope))
            .first,
      );
      expect(popScope.canPop, isFalse);
      await tester.tapAt(const Offset(6, 6));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byType(Dialog), findsOneWidget);

      // 重复点击忙碌中的按钮与底部按钮都不应再次触发文件选择。
      await tester.tap(find.text('正在导入文件…'), warnIfMissed: false);
      await tester.tap(find.text('导入书源'), warnIfMissed: false);
      await tester.pump();
      expect(host.importService.pickCalls, 1);

      pending.complete(
        await host.importService.importJsonText(_fileSourceJson),
      );
      await tester.pumpAndSettle();

      expect(find.text('搜索并加入书架'), findsOneWidget);
      expect(find.text('成功导入 1 个书源。'), findsOneWidget);
      expect(find.text('文件书源'), findsOneWidget);
      expect(_isEnabled(tester, '完成'), isTrue);
      expect(host.importService.pickCalls, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('原粘贴入口仍可导入 JSON 并选中新增书源', (tester) async {
      final host = await _pumpHost(
        tester,
        initialJson: const [_oldSourceJson],
        onPickFile: (_) => fail('粘贴导入不应打开文件选择器'),
      );
      await _openAddSourceDialog(tester);

      await tester.enterText(find.byType(TextField), _fileSourceJson);
      await tester.pump();
      await tester.tap(find.text('导入书源'));
      await tester.pumpAndSettle();

      expect(host.importService.pickCalls, 0);
      expect(find.text('搜索并加入书架'), findsOneWidget);
      expect(find.text('成功导入 1 个书源。'), findsOneWidget);
      expect(find.text('选择要搜索的书源'), findsOneWidget);
      expect(_selectedDropdownValue(tester), 'https://example.test/from-file');
      expect(tester.takeException(), isNull);
    });
  });
}
