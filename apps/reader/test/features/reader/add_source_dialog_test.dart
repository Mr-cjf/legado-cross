import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/legado_core.dart';
import 'package:legado_cross/features/reader/data/reader_controller.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/features/reader/data/source_import_service.dart';
import 'package:legado_cross/features/reader/presentation/add_source_dialog.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:material_ui/material_ui.dart';

import '../../support/modu_tuku_fixture.dart';

const String _fileSourceJson =
    '{"bookSourceUrl":"https://example.test/from-file",'
    '"bookSourceName":"文件书源",'
    '"searchUrl":"https://example.test/file/s?q={{key}}",'
    '"ruleSearch":{"bookList":"books"}}';

const String _oldSourceJson =
    '{"bookSourceUrl":"https://example.test/old",'
    '"bookSourceName":"旧书源",'
    '"searchUrl":"https://example.test/old/s?q={{key}}",'
    '"ruleSearch":{"bookList":"books"}}';

/// 新语义下空地址 / 空名称只是 warning 仍可导入，用字段类型错误构造无效条目。
const String _invalidSourceJson =
    '{"bookSourceUrl":123,"bookSourceName":"无效书源"}';

const String _disabledSourceJson =
    '{"bookSourceUrl":"https://example.test/disabled",'
    '"bookSourceName":"停用书源",'
    '"enabled":false,'
    '"searchUrl":"https://example.test/disabled/s?q={{key}}",'
    '"ruleSearch":{"bookList":"books"}}';

const String _noSearchSourceJson =
    '{"bookSourceUrl":"https://example.test/no-search",'
    '"bookSourceName":"缺搜索地址书源",'
    '"searchUrl":"   ",'
    '"exploreUrl":"https://example.test/no-search/explore"}';

const String _imageSourceJson = '''{
  "bookSourceUrl":"https://example.test/comic",
  "bookSourceName":"漫画新源",
  "bookSourceType":2,
  "searchUrl":"/search?q={{key}}",
  "ruleSearch":{"bookList":"class.book"},
  "exploreUrl":"分类::/catalog",
  "enabledExplore":true
}''';

const String _imageSourcePairJson = '''[
  {
    "bookSourceUrl":"https://example.test/comic-pair",
    "bookSourceName":"漫画甲",
    "bookSourceType":2,
    "searchUrl":"/search?q={{key}}",
    "ruleSearch":{"bookList":"class.book"},
    "exploreUrl":"分类::/catalog-a",
    "enabledExplore":true
  },
  {
    "bookSourceUrl":"https://example.test/comic-pair",
    "bookSourceName":"漫画乙",
    "bookSourceType":2,
    "searchUrl":"/search?q={{key}}",
    "ruleSearch":{"bookList":"class.book"},
    "exploreUrl":"分类::/catalog-b",
    "enabledExplore":true
  }
]''';

/// 同址异名的一对图片源：甲有发现分类，乙没有 exploreUrl（无分类）。
const String _imageSourcePairNoCatalogJson = '''[
  {
    "bookSourceUrl":"https://example.test/comic-pair",
    "bookSourceName":"漫画甲",
    "bookSourceType":2,
    "searchUrl":"/search?q={{key}}",
    "ruleSearch":{"bookList":"class.book"},
    "exploreUrl":"分类::/catalog-a",
    "enabledExplore":true
  },
  {
    "bookSourceUrl":"https://example.test/comic-pair",
    "bookSourceName":"漫画乙",
    "bookSourceType":2,
    "searchUrl":"/search?q={{key}}",
    "ruleSearch":{"bookList":"class.book"},
    "enabledExplore":true
  }
]''';

const String _manualInput = 'https://example.test/manual.json';
const String _updateJson = '''{
  "bookSourceUrl":"HTTPS://EXAMPLE.TEST/update#ignore",
  "bookSourceName":"本地名称",
  "bookSourceGroup":"远端分组",
  "searchUrl":"/new?q={{key}}",
  "ruleSearch":{"bookList":"class.result"},
  "exploreUrl":"分类::/new-list",
  "enabled":true,
  "enabledExplore":false,
  "lastUpdateTime":200
}''';
const _localUpdateSource = BookSource(
  bookSourceUrl: 'https://example.test/update',
  bookSourceName: '本地名称',
  bookSourceGroup: '本地分组',
  searchUrl: '/old?q={{key}}',
  ruleSearch: BookListRule(bookList: 'class.old'),
  exploreUrl: '分类::/old-list',
  enabled: false,
  enabledExplore: true,
  lastUpdateTime: 100,
);

typedef _PickFileHandler = Future<SourceImportPreview?> Function(
  SourceImportService service,
);

/// 用测试内容生成文件预览，确认仍由真实服务写入仓库。
class _FakeFileImportService extends SourceImportService {
  _FakeFileImportService(
    super.services, {
    this.onPickFile,
    this.onDownload,
    this.onSearch,
  });

  final _PickFileHandler? onPickFile;
  final Future<String> Function(String url)? onDownload;
  final Future<List<SearchBook>> Function(BookSource source, String keyword)?
  onSearch;
  int pickCalls = 0;
  int searchCalls = 0;

  @override
  Future<SourceImportPreview?> previewFromFile() {
    pickCalls += 1;
    final handler = onPickFile;
    if (handler == null) return Future<SourceImportPreview?>.value();
    return handler(this);
  }

  @override
  Future<String> downloadSourceJson(String url) =>
      onDownload?.call(url) ?? super.downloadSourceJson(url);

  @override
  Future<List<SearchBook>> search(BookSource source, String keyword) {
    searchCalls += 1;
    final handler = onSearch;
    if (handler == null) return super.search(source, keyword);
    return handler(source, keyword);
  }
}

/// 可控制首次 `getAll()` 行为的仓库，用于读取失败、延迟读取与竞态用例。
class _ControlledSourceRepository extends InMemoryBookSourceRepository {
  _ControlledSourceRepository({
    super.initialSources,
    this.delayFirstGetAll = false,
    this.throwOnFirstGetAll = false,
    this.throwOnFirstCommit = false,
    this.failFirstGetAllAfterCommit = false,
  });

  final bool delayFirstGetAll;
  final bool throwOnFirstGetAll;
  final bool throwOnFirstCommit;
  final bool failFirstGetAllAfterCommit;
  bool failNextGetAll = false;
  bool _failedGetAllAfterCommit = false;
  final Completer<List<BookSource>> firstGetAll = Completer<List<BookSource>>();
  int getAllCalls = 0;
  int commitCalls = 0;

  @override
  Future<List<BookSource>> getAll() async {
    getAllCalls += 1;
    if (failNextGetAll) {
      failNextGetAll = false;
      throw StateError('书源仓库读取失败');
    }
    if (failFirstGetAllAfterCommit &&
        commitCalls > 0 &&
        !_failedGetAllAfterCommit) {
      _failedGetAllAfterCommit = true;
      throw StateError('书源仓库读取失败');
    }
    if (getAllCalls == 1) {
      if (throwOnFirstGetAll) {
        throw StateError('书源仓库读取失败');
      }
      if (delayFirstGetAll) {
        return firstGetAll.future;
      }
    }
    return super.getAll();
  }

  @override
  Future<BookSourceBatchCommitResult> commitBatch({
    List<BookSource> upserts = const [],
    List<String> deleteUrls = const [],
  }) async {
    commitCalls += 1;
    if (throwOnFirstCommit && commitCalls == 1) {
      throw StateError('fixture write failure');
    }
    return super.commitBatch(upserts: upserts, deleteUrls: deleteUrls);
  }
}

class _Host {
  _Host({
    required this.controller,
    required this.importService,
    required this.storage,
  });

  final ReaderController controller;
  final _FakeFileImportService importService;
  final InMemoryReaderStorage storage;
  late Future<int> dialogResult;
}

Future<_Host> _pumpHost(
  WidgetTester tester, {
  Size size = const Size(390, 844),
  double textScale = 1.0,
  _PickFileHandler? onPickFile,
  Future<String> Function(String url)? onDownload,
  Future<List<SearchBook>> Function(BookSource source, String keyword)?
  onSearch,
  List<String> initialJson = const <String>[],
  BookSourceRepository? repository,
  ValueChanged<BookSource>? onDiscoverSource,
  VoidCallback? onSourcesCommitted,
  ReplayNetworkGuard? networkGuard,
  ReplayRuleGuard? ruleGuard,
  InMemoryReaderStorage? storage,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

  final services = createDefaultAppServices(
    repository: repository,
    innerHttpClient: networkGuard,
    ruleEngine: ruleGuard,
  );
  if (initialJson.isNotEmpty) {
    final seeder = SourceImportService(services);
    for (final json in initialJson) {
      await seeder.importJsonText(json);
    }
  }
  final fake = _FakeFileImportService(
    services,
    onPickFile: onPickFile,
    onDownload: onDownload,
    onSearch: onSearch,
  );
  final readerStorage = storage ?? InMemoryReaderStorage();
  final controller = ReaderController(
    storage: readerStorage,
    services: services,
  );
  addTearDown(controller.dispose);
  final host = _Host(
    controller: controller,
    importService: fake,
    storage: readerStorage,
  );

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
                  onDiscoverSource: onDiscoverSource,
                  onSourcesCommitted: onSourcesCommitted,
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
  expect(find.byType(Dialog), findsOneWidget);
}

Future<void> _confirmPreview(WidgetTester tester) async {
  expect(find.text('确认导入书源'), findsOneWidget);
  await tester.tap(find.text('保存所选书源'));
  await tester.pumpAndSettle();
}

Future<void> _previewInput(WidgetTester tester, String input) async {
  final field = find.byType(TextField);
  await tester.ensureVisible(field);
  await tester.enterText(field, input);
  await tester.pump();
  await tester.tap(find.text('识别并预览'));
  await tester.pumpAndSettle();
}

Finder _previewChoice(int index) =>
    find.byKey(ValueKey('import-source-$index'));

Checkbox _previewCheckbox(WidgetTester tester, int index) =>
    tester.widget<Checkbox>(_previewChoice(index));

Future<void> _togglePreviewChoice(WidgetTester tester, int index) async {
  final choice = _previewChoice(index);
  await tester.ensureVisible(choice);
  await tester.tap(choice);
  await tester.pumpAndSettle();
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

Future<void> _selectSource(WidgetTester tester, String label) async {
  await tester.tap(find.byType(DropdownButton<String>));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  await tester.tap(find.text(label).last);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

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
        find.text('支持 UTF-8 编码的 .json 或 .txt 书源，最大 64 MiB。'),
        findsOneWidget,
      );
      expect(find.text('或'), findsOneWidget);
      expect(find.text('书源链接或 JSON'), findsOneWidget);
      expect(find.byType(TextField), findsOneWidget);
      expect(find.text('识别并预览'), findsOneWidget);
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
      expect(tester.getSize(fileButton).height, greaterThanOrEqualTo(60));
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

    testWidgets('小屏可从文件预览，确认后进入搜索', (tester) async {
      await _pumpHost(
        tester,
        size: const Size(320, 568),
        onPickFile: (service) => service.previewJsonText(_fileSourceJson),
      );
      await _openAddSourceDialog(tester);

      await tester.tap(find.text('从文件导入'));
      await tester.pumpAndSettle();
      expect(find.text('确认导入书源'), findsOneWidget);
      expect(
        tester.getSize(find.byType(ListView)).height,
        lessThanOrEqualTo(568 * .38),
      );
      expect(
        tester.getSize(find.byKey(const ValueKey('import-source-0'))).height,
        greaterThanOrEqualTo(44),
      );
      await _confirmPreview(tester);

      expect(find.text('搜索并加入书架'), findsOneWidget);
      expect(find.text('成功导入 1 个书源。'), findsOneWidget);
      expect(find.text('导入书源'), findsNothing);
      expect(find.text('取消'), findsNothing);
      expect(find.text('完成'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('320×640 大字号下预览摘要按完整类别换行且底部按钮可操作', (tester) async {
      const existing = BookSource(
        bookSourceUrl: 'https://example.test/existing',
        bookSourceName: '原有条目',
        enabled: false,
      );
      final repository = _ControlledSourceRepository(
        initialSources: [_localUpdateSource, existing],
      );
      await _pumpHost(
        tester,
        size: const Size(320, 640),
        textScale: 1.8,
        repository: repository,
      );
      await _openAddSourceDialog(tester);
      await _previewInput(tester, '''[
        $_fileSourceJson,
        $_updateJson,
        {"bookSourceUrl":"https://example.test/existing","bookSourceName":"原有条目"},
        $_fileSourceJson,
        $_invalidSourceJson
      ]''');

      expect(find.text('确认导入书源'), findsOneWidget);
      for (final unit in <String>['新增 2', '可更新 1', '已存在 1', '无效 1']) {
        final finder = find.text(unit);
        expect(finder, findsOneWidget, reason: '摘要应保留完整类别单元：$unit');
        expect(tester.widget<Text>(finder).softWrap, isFalse);
      }
      expect(tester.takeException(), isNull);

      final previewList = find.byKey(
        const PageStorageKey('source-import-preview'),
      );
      expect(
        tester.getSize(previewList).height,
        lessThanOrEqualTo(640 * .38 + 0.5),
      );
      final previewScroll = find.descendant(
        of: previewList,
        matching: find.byType(Scrollable),
      );
      await tester.scrollUntilVisible(
        _previewChoice(4),
        100,
        scrollable: previewScroll,
      );
      expect(_previewChoice(4), findsOneWidget);

      final save = find.text('保存所选书源');
      expect(tester.getBottomRight(save).dy, lessThanOrEqualTo(640));
      expect(_isEnabled(tester, '保存所选书源'), isTrue);
      expect(_isEnabled(tester, '重新选择'), isTrue);
      await _confirmPreview(tester);
      expect(find.text('搜索并加入书架'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('文本框为空时可从文件预览，确认写入后进入搜索', (tester) async {
      final host = await _pumpHost(
        tester,
        onPickFile: (service) => service.previewJsonText(_fileSourceJson),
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
      expect(await host.importService.services.repository.getAll(), isEmpty);
      await _confirmPreview(tester);
      expect(find.text('搜索并加入书架'), findsOneWidget);
      expect(find.text('成功导入 1 个书源。'), findsOneWidget);
      expect(find.text('文件书源'), findsOneWidget);
      expect(find.text('搜索关键词'), findsOneWidget);
      expect(
        await host.importService.services.repository.getAll(),
        hasLength(1),
      );
      expect(host.controller.books, isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('文件导入部分成功时展示摘要并选中新增的可搜索书源', (tester) async {
      final host = await _pumpHost(
        tester,
        initialJson: const [_oldSourceJson],
        onPickFile: (service) =>
            service.previewJsonText('[$_fileSourceJson, $_invalidSourceJson]'),
      );
      await _openAddSourceDialog(tester);

      // 预置的旧书源可直接搜索；回到输入阶段后再走文件导入。
      expect(find.text('搜索并加入书架'), findsOneWidget);
      expect(find.text('书源已导入。'), findsNothing);
      await tester.tap(find.text('再导入一个'));
      await tester.pumpAndSettle();
      expect(find.text('添加书源'), findsOneWidget);

      await tester.tap(find.text('从文件导入'));
      await tester.pumpAndSettle();

      expect(host.importService.pickCalls, 1);
      expect(_previewCheckbox(tester, 0).value, isTrue);
      expect(_previewCheckbox(tester, 1).onChanged, isNull);
      await _confirmPreview(tester);
      expect(find.text('搜索并加入书架'), findsOneWidget);
      expect(find.text('书源已导入。'), findsNothing);
      expect(find.text('成功导入 1 个书源，另有 1 个未通过校验。'), findsOneWidget);
      expect(find.textContaining('第 2 个'), findsOneWidget);
      expect(find.text('选择要搜索的书源'), findsOneWidget);
      expect(_selectedDropdownValue(tester), 'https://example.test/from-file');
      expect(tester.takeException(), isNull);
    });

    testWidgets('用户取消系统选择后保留手填内容和原错误提示', (tester) async {
      final pending = Completer<SourceImportPreview?>();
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
          return service.previewJsonText(_fileSourceJson);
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
      await _confirmPreview(tester);
      expect(find.text('搜索并加入书架'), findsOneWidget);
      expect(find.text('成功导入 1 个书源。'), findsOneWidget);
      expect(find.text('文件书源'), findsOneWidget);
      expect(find.textContaining('secret'), findsNothing);
      expect(find.textContaining('导入书源时出了点问题'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('文件导入进行中禁用按钮，忽略重复点击并拦截关闭', (tester) async {
      final pending = Completer<SourceImportPreview?>();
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
        await host.importService.previewJsonText(_fileSourceJson),
      );
      await tester.pumpAndSettle();
      await _confirmPreview(tester);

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

      // 预置的旧书源可直接搜索；回到输入阶段后再走粘贴导入。
      expect(find.text('搜索并加入书架'), findsOneWidget);
      expect(find.text('书源已导入。'), findsNothing);
      await tester.tap(find.text('再导入一个'));
      await tester.pumpAndSettle();
      expect(find.text('添加书源'), findsOneWidget);

      await tester.enterText(find.byType(TextField), _fileSourceJson);
      await tester.pump();
      await tester.tap(find.text('导入书源'));
      await tester.pumpAndSettle();

      expect(host.importService.pickCalls, 0);
      await _confirmPreview(tester);
      expect(find.text('搜索并加入书架'), findsOneWidget);
      expect(find.text('书源已导入。'), findsNothing);
      expect(find.text('成功导入 1 个书源。'), findsOneWidget);
      expect(find.text('选择要搜索的书源'), findsOneWidget);
      expect(_selectedDropdownValue(tester), 'https://example.test/from-file');
      expect(tester.takeException(), isNull);
    });
  });

  group('添加书源 · 预览与确认', () {
    testWidgets('四种状态与默认勾选，空选择可恢复，确认只保存选中项', (tester) async {
      const existing = BookSource(
        bookSourceUrl: 'https://example.test/existing',
        bookSourceName: '原有条目',
        enabled: false,
      );
      final repository = _ControlledSourceRepository(
        initialSources: [_localUpdateSource, existing],
      );
      var committedCalls = 0;
      await _pumpHost(
        tester,
        size: const Size(1280, 1200),
        repository: repository,
        onSourcesCommitted: () => committedCalls += 1,
      );
      await _openAddSourceDialog(tester);
      await _previewInput(tester, '''[
        $_fileSourceJson,
        $_updateJson,
        {"bookSourceUrl":"https://example.test/existing","bookSourceName":"原有条目"},
        $_fileSourceJson,
        $_invalidSourceJson
      ]''');

      for (final unit in <String>['新增 2', '可更新 1', '已存在 1', '无效 1']) {
        expect(find.text(unit), findsOneWidget, reason: '摘要应保留完整类别单元：$unit');
      }
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is Semantics &&
              widget.properties.label == '新增 2 · 可更新 1 · 已存在 1 · 无效 1',
        ),
        findsOneWidget,
      );
      expect(find.text('已选：新增 2 个，替换 1 个'), findsOneWidget);
      expect(_previewCheckbox(tester, 0).value, isTrue);
      expect(_previewCheckbox(tester, 1).value, isTrue);
      expect(_previewCheckbox(tester, 2).value, isFalse);
      final previewScroll = find.descendant(
        of: find.byKey(const PageStorageKey('source-import-preview')),
        matching: find.byType(Scrollable),
      );
      await tester.scrollUntilVisible(
        _previewChoice(4),
        100,
        scrollable: previewScroll,
      );
      // 同批同原文同名的重复条目按同站变体新增，默认勾选可保存。
      expect(_previewCheckbox(tester, 3).value, isTrue);
      expect(_previewCheckbox(tester, 3).onChanged, isNotNull);
      expect(_previewCheckbox(tester, 4).onChanged, isNull);
      expect(
        tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
        isTrue,
      );
      expect(repository.commitCalls, 0);
      expect(await repository.getAll(), [_localUpdateSource, existing]);

      await _togglePreviewChoice(tester, 0);
      await _togglePreviewChoice(tester, 1);
      expect(find.text('已选：新增 1 个，替换 0 个'), findsOneWidget);
      await _togglePreviewChoice(tester, 3);
      expect(find.text('已选：新增 0 个，替换 0 个'), findsOneWidget);
      await _confirmPreview(tester);
      expect(find.text('请勾选至少一个需要保存的书源。'), findsOneWidget);
      expect(repository.commitCalls, 0);
      expect(committedCalls, 0);

      await _togglePreviewChoice(tester, 1);
      expect(find.text('已选：新增 0 个，替换 1 个'), findsOneWidget);
      await _confirmPreview(tester);
      expect(repository.commitCalls, 1);
      expect(committedCalls, 1);
      final updated = (await repository.getByUrl(
        _localUpdateSource.bookSourceUrl,
      ))!;
      expect(updated.bookSourceName, _localUpdateSource.bookSourceName);
      expect(updated.bookSourceGroup, _localUpdateSource.bookSourceGroup);
      expect(updated.enabled, isFalse);
      expect(updated.enabledExplore, isTrue);
      expect(updated.lastUpdateTime, 200);
      expect(updated.ruleSearch.bookList, 'class.result');
      expect(await repository.getByUrl(existing.bookSourceUrl), same(existing));
      expect(
        await repository.getByUrl('https://example.test/from-file'),
        isNull,
      );
      expect(find.text('成功更新 1 个，失败 1 个，跳过 3 个。'), findsOneWidget);
    });

    testWidgets('链接生成预览，显式选中已有项并取消保留可替换本地配置', (tester) async {
      final repository = _ControlledSourceRepository(
        initialSources: [_localUpdateSource],
      );
      final requestedUrls = <String>[];
      var committedCalls = 0;
      await _pumpHost(
        tester,
        repository: repository,
        onSourcesCommitted: () => committedCalls += 1,
        onDownload: (url) async {
          requestedUrls.add(url);
          return _updateJson.replaceFirst('200', '50');
        },
      );
      await _openAddSourceDialog(tester);
      await _previewInput(tester, _manualInput);
      expect(requestedUrls, [_manualInput]);
      expect(find.text('已存在'), findsOneWidget);
      expect(find.text(_localUpdateSource.bookSourceUrl), findsOneWidget);
      expect(find.text('已选：新增 0 个，替换 0 个'), findsOneWidget);
      expect(_previewCheckbox(tester, 0).value, isFalse);
      expect(repository.commitCalls, 0);
      expect(committedCalls, 0);

      await _togglePreviewChoice(tester, 0);
      expect(find.text('已选：新增 0 个，替换 1 个'), findsOneWidget);
      final preserve = find.byType(CheckboxListTile);
      await tester.ensureVisible(preserve);
      await tester.tap(find.text('保留本地名称、分组及搜索 / 发现开关'));
      await tester.pumpAndSettle();
      await _confirmPreview(tester);
      final saved = (await repository.getAll()).single;
      expect(repository.commitCalls, 1);
      expect(committedCalls, 1);
      expect(saved.bookSourceUrl, _localUpdateSource.bookSourceUrl);
      expect(saved.sourceKey, _localUpdateSource.sourceKey);
      expect(saved.bookSourceName, '本地名称');
      expect(saved.bookSourceGroup, '远端分组');
      expect(saved.enabled, isTrue);
      expect(saved.enabledExplore, isFalse);
      expect(find.text('成功更新 1 个。'), findsOneWidget);
      expect(find.text('搜索关键词'), findsOneWidget);
    });

    testWidgets('同址异名导入按新增保存并保留原书源', (tester) async {
      final repository = _ControlledSourceRepository(
        initialSources: [_localUpdateSource],
      );
      var committedCalls = 0;
      await _pumpHost(
        tester,
        repository: repository,
        onSourcesCommitted: () => committedCalls += 1,
      );
      await _openAddSourceDialog(tester);
      await _previewInput(
        tester,
        _updateJson.replaceFirst(
          '"bookSourceName":"本地名称"',
          '"bookSourceName":"远端名称"',
        ),
      );
      expect(find.text('新增 1'), findsOneWidget);
      expect(find.text('可更新 1'), findsNothing);
      expect(find.text('已选：新增 1 个，替换 0 个'), findsOneWidget);
      expect(_previewCheckbox(tester, 0).value, isTrue);

      await _confirmPreview(tester);
      expect(repository.commitCalls, 1);
      expect(committedCalls, 1);
      expect(find.text('成功导入 1 个书源。'), findsOneWidget);

      final sources = await repository.getAll();
      expect(sources, hasLength(2));
      final keptLocal = sources.firstWhere(
        (item) => item.sourceKey == _localUpdateSource.sourceKey,
      );
      expect(keptLocal.bookSourceName, '本地名称');
      expect(keptLocal.bookSourceGroup, '本地分组');
      expect(keptLocal.enabled, isFalse);
      expect(keptLocal.enabledExplore, isTrue);
      expect(keptLocal.lastUpdateTime, 100);

      final added = sources.firstWhere(
        (item) => item.sourceKey != _localUpdateSource.sourceKey,
      );
      expect(added.sourceKey, isNot(_localUpdateSource.sourceKey));
      expect(added.bookSourceUrl, _localUpdateSource.bookSourceUrl);
      expect(added.bookSourceName, '远端名称');
      expect(added.bookSourceGroup, '远端分组');
      expect(added.enabled, isTrue);
      expect(added.enabledExplore, isFalse);
      expect(added.lastUpdateTime, 200);
    });

    testWidgets('重新选择保留输入，关闭未确认预览时无仓库写入', (tester) async {
      final repository = _ControlledSourceRepository();
      var committedCalls = 0;
      final host = await _pumpHost(
        tester,
        repository: repository,
        onSourcesCommitted: () => committedCalls += 1,
      );
      await _openAddSourceDialog(tester);
      await _previewInput(tester, _fileSourceJson);
      await tester.tap(find.text('重新选择'));
      await tester.pumpAndSettle();
      expect(_inputText(tester), _fileSourceJson);
      await _previewInput(tester, _fileSourceJson);
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();

      expect(await host.dialogResult, 0);
      expect(repository.commitCalls, 0);
      expect(committedCalls, 0);
      expect(await repository.getAll(), isEmpty);
    });

    testWidgets('保存失败留在预览并保留选择，重试成功只写入一次', (tester) async {
      final repository = _ControlledSourceRepository(throwOnFirstCommit: true);
      var committedCalls = 0;
      await _pumpHost(
        tester,
        repository: repository,
        onSourcesCommitted: () => committedCalls += 1,
      );
      await _openAddSourceDialog(tester);
      await _previewInput(tester, _fileSourceJson);
      expect(committedCalls, 0);

      await _confirmPreview(tester);
      expect(find.text('导入书源失败：保存书源时出现异常。'), findsOneWidget);
      expect(find.text('fixture write failure'), findsNothing);
      expect(_previewCheckbox(tester, 0).value, isTrue);
      expect(repository.commitCalls, 1);
      expect(committedCalls, 0);
      expect(await repository.getAll(), isEmpty);

      await _confirmPreview(tester);
      expect(repository.commitCalls, 2);
      expect(committedCalls, 1);
      expect(await repository.getAll(), hasLength(1));
      expect(find.text('成功导入 1 个书源。'), findsOneWidget);
    });

    testWidgets('确认图片源后可从弹窗进入该源的分类', (tester) async {
      final repository = _ControlledSourceRepository();
      BookSource? opened;
      var discoverCalls = 0;
      final host = await _pumpHost(
        tester,
        repository: repository,
        onDiscoverSource: (source) {
          discoverCalls += 1;
          opened = source;
        },
      );
      await _openAddSourceDialog(tester);
      await _previewInput(tester, _imageSourceJson);
      expect(find.textContaining('图片 · 已启用'), findsOneWidget);
      expect(find.text('看分类'), findsNothing);
      await _confirmPreview(tester);

      expect(find.text('在此搜书'), findsOneWidget);
      expect(opened, isNull);
      expect(discoverCalls, 0);
      await tester.tap(find.text('看分类'));
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
      expect(discoverCalls, 1);
      expect(await host.dialogResult, 0);
      expect(opened?.bookSourceUrl, 'https://example.test/comic');
      expect(opened?.enabledExplore, isTrue);
      await tester.pump();
      expect(discoverCalls, 1);
    });

    testWidgets('手动选择第二个图片源后「看分类」指向所选源', (tester) async {
      final repository = _ControlledSourceRepository();
      BookSource? discovered;
      await _pumpHost(
        tester,
        repository: repository,
        onDiscoverSource: (source) => discovered = source,
      );
      await _openAddSourceDialog(tester);
      await _previewInput(tester, _imageSourcePairJson);
      await _confirmPreview(tester);

      final saved = await repository.getAll();
      expect(saved, hasLength(2));
      final first = saved.firstWhere(
        (source) => source.bookSourceName == '漫画甲',
      );
      final second = saved.firstWhere(
        (source) => source.bookSourceName == '漫画乙',
      );
      expect(first.sourceKey, isNot(second.sourceKey));

      expect(_selectedDropdownValue(tester), first.sourceKey);
      expect(find.text('看分类'), findsOneWidget);

      await _selectSource(tester, '漫画乙');
      expect(_selectedDropdownValue(tester), second.sourceKey);

      await tester.ensureVisible(find.text('看分类'));
      await tester.tap(find.text('看分类'));
      await tester.pumpAndSettle();
      expect(discovered?.sourceKey, second.sourceKey);
      expect(discovered?.bookSourceName, '漫画乙');
      expect(discovered?.exploreUrl, '分类::/catalog-b');
    });

    testWidgets('选中无分类的图片源时不提供「看分类」，不会误跳到另一个源', (tester) async {
      final repository = _ControlledSourceRepository();
      BookSource? discovered;
      await _pumpHost(
        tester,
        repository: repository,
        onDiscoverSource: (source) => discovered = source,
      );
      await _openAddSourceDialog(tester);
      await _previewInput(tester, _imageSourcePairNoCatalogJson);
      await _confirmPreview(tester);

      final saved = await repository.getAll();
      final withCatalog = saved.firstWhere(
        (source) => source.bookSourceName == '漫画甲',
      );
      final withoutCatalog = saved.firstWhere(
        (source) => source.bookSourceName == '漫画乙',
      );
      expect(_selectedDropdownValue(tester), withCatalog.sourceKey);
      expect(find.text('看分类'), findsOneWidget);

      // 选中没有发现分类的图片源：入口消失，不会跳进另一个有分类的源。
      await _selectSource(tester, '漫画乙');
      expect(_selectedDropdownValue(tester), withoutCatalog.sourceKey);
      expect(find.text('看分类'), findsNothing);
      expect(discovered, isNull);

      // 选回有分类的图片源：入口恢复，并精确指向它。
      await _selectSource(tester, '漫画甲');
      expect(find.text('看分类'), findsOneWidget);
      await tester.ensureVisible(find.text('看分类'));
      await tester.tap(find.text('看分类'));
      await tester.pumpAndSettle();
      expect(discovered?.sourceKey, withCatalog.sourceKey);
      expect(discovered?.bookSourceName, '漫画甲');
    });

    testWidgets('导入不可搜的漫画源保留选择与发现，需主动换源才能搜索', (tester) async {
      final repository = _ControlledSourceRepository();
      final requests = <String>[];
      BookSource? discovered;
      await _pumpHost(
        tester,
        repository: repository,
        initialJson: const [_oldSourceJson],
        onSearch: (source, _) async {
          requests.add(source.sourceKey);
          return const [];
        },
        onDiscoverSource: (source) => discovered = source,
      );
      await _openAddSourceDialog(tester);
      await tester.tap(find.text('再导入一个'));
      await tester.pumpAndSettle();
      await _previewInput(
        tester,
        _imageSourceJson.replaceFirst('{{key}}', '{{java.privateSearch()}}'),
      );
      expect(find.textContaining('不支持'), findsOneWidget);
      expect(find.textContaining('privateSearch'), findsNothing);
      await _confirmPreview(tester);

      final saved = (await repository.getAll()).singleWhere(
        (source) => source.bookSourceName == '漫画新源',
      );
      expect(_selectedDropdownValue(tester), saved.sourceKey);
      expect(saved.enabled, isTrue);
      expect(saved.enabledExplore, isTrue);
      expect(find.textContaining('不支持'), findsOneWidget);
      expect(_isEnabled(tester, '搜索'), isFalse);
      expect(find.text('在此搜书'), findsNothing);
      expect(_isEnabled(tester, '看分类'), isTrue);
      expect(requests, isEmpty);

      await _selectSource(tester, '旧书源');
      await tester.enterText(find.byType(TextField), '雾港');
      await tester.tap(find.text('搜索'));
      await tester.pumpAndSettle();
      expect(requests, ['https://example.test/old']);
      expect(find.text('找到 0 本书。换个关键词或书源试试。'), findsOneWidget);

      // 切到文本源后不再提供「看分类」，避免跳进另一个源。
      expect(find.text('看分类'), findsNothing);
      expect(discovered, isNull);

      // 该图片源不可搜，下拉项带「（不可搜）」后缀，按实际文案选回图片源。
      await _selectSource(tester, '漫画新源（不可搜）');
      expect(find.text('看分类'), findsOneWidget);
      await tester.ensureVisible(find.text('看分类'));
      await tester.tap(find.text('看分类'));
      await tester.pumpAndSettle();
      expect(discovered?.sourceKey, saved.sourceKey);
      expect(requests, ['https://example.test/old']);
    });

    testWidgets('确认成功但入架 0 时通知书源提交一次并返回 0', (tester) async {
      final repository = _ControlledSourceRepository();
      var committedCalls = 0;
      final host = await _pumpHost(
        tester,
        repository: repository,
        onSourcesCommitted: () => committedCalls += 1,
      );
      await _openAddSourceDialog(tester);
      await _previewInput(tester, _fileSourceJson);
      expect(committedCalls, 0);

      await _confirmPreview(tester);
      expect(find.text('成功导入 1 个书源。'), findsOneWidget);
      expect(committedCalls, 1);
      expect(host.controller.books, isEmpty);
      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();

      expect(await host.dialogResult, 0);
      expect(committedCalls, 1);
    });

    testWidgets('同址无变化显式勾选不通知书源提交且回报跳过', (tester) async {
      // 新语义按（原始地址, 名称）判重：已有记录保留上次导入的原始地址，
      // 再次导入同原文同内容才算「无变化」而跳过。
      final repository = _ControlledSourceRepository(
        initialSources: [
          _localUpdateSource.copyWith(
            rawBookSourceUrl: _localUpdateSource.bookSourceUrl,
          ),
        ],
      );
      var committedCalls = 0;
      await _pumpHost(
        tester,
        repository: repository,
        onSourcesCommitted: () => committedCalls += 1,
      );
      await _openAddSourceDialog(tester);
      await _previewInput(tester, '''{
        "bookSourceUrl":"https://example.test/update",
        "bookSourceName":"本地名称",
        "bookSourceGroup":"本地分组",
        "searchUrl":"/old?q={{key}}",
        "ruleSearch":{"bookList":"class.old"},
        "exploreUrl":"分类::/old-list",
        "enabled":false,
        "enabledExplore":true,
        "lastUpdateTime":100
      }''');
      expect(_previewCheckbox(tester, 0).value, isFalse);
      await _togglePreviewChoice(tester, 0);
      expect(find.text('已选：新增 0 个，替换 1 个'), findsOneWidget);
      await _confirmPreview(tester);

      expect(repository.commitCalls, 1);
      expect(committedCalls, 0);
      expect(find.text('跳过 1 个。'), findsOneWidget);
      final kept = await repository.getByUrl(_localUpdateSource.bookSourceUrl);
      expect(kept?.bookSourceName, '本地名称');
      expect(kept?.bookSourceGroup, '本地分组');
      expect(kept?.enabled, isFalse);
      expect(kept?.lastUpdateTime, 100);
    });

    testWidgets('onSourcesCommitted 抛错不影响保存成功与结果', (tester) async {
      final repository = _ControlledSourceRepository();
      var committedCalls = 0;
      final host = await _pumpHost(
        tester,
        repository: repository,
        onSourcesCommitted: () {
          committedCalls += 1;
          throw StateError('callback failure');
        },
      );
      await _openAddSourceDialog(tester);
      await _previewInput(tester, _fileSourceJson);
      await _confirmPreview(tester);

      expect(committedCalls, 1);
      expect(find.text('搜索并加入书架'), findsOneWidget);
      expect(find.text('成功导入 1 个书源。'), findsOneWidget);
      expect(find.text('保存书源失败，请重试。'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();
      expect(await host.dialogResult, 0);
    });
  });

  group('添加书源 · 搜索阶段边界', () {
    testWidgets('已保存列表读取失败后重试成功恢复可操作状态', (tester) async {
      final repository = _ControlledSourceRepository(
        failFirstGetAllAfterCommit: true,
      );
      await _pumpHost(
        tester,
        repository: repository,
        onSearch: (source, keyword) async => <SearchBook>[
          SearchBook(
            name: '重试结果',
            author: '作者',
            bookUrl: '/retry',
            origin: source.bookSourceUrl,
            originName: source.bookSourceName,
          ),
        ],
      );
      await _openAddSourceDialog(tester);
      await _previewInput(tester, _fileSourceJson);
      await _confirmPreview(tester);

      expect(repository.commitCalls, 1);
      expect(repository.getAllCalls, 4);
      expect(find.text('书源已保存，无法读取书源列表'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);
      expect(find.text('搜索关键词'), findsNothing);

      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();

      expect(repository.getAllCalls, 5);
      expect(find.text('书源已保存，无法读取书源列表'), findsNothing);
      expect(find.text('搜索关键词'), findsOneWidget);
      expect(_isEnabled(tester, '搜索'), isTrue);
      await tester.enterText(find.byType(TextField), '重试');
      await tester.tap(find.text('搜索'));
      await tester.pumpAndSettle();
      expect(find.text('重试结果'), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets('保存前读取现有书源失败留在预览且不当作已保存', (tester) async {
      final repository = _ControlledSourceRepository();
      var committedCalls = 0;
      await _pumpHost(
        tester,
        repository: repository,
        onSourcesCommitted: () => committedCalls += 1,
      );
      await _openAddSourceDialog(tester);
      await _previewInput(tester, _fileSourceJson);
      repository.failNextGetAll = true;
      await _confirmPreview(tester);

      expect(repository.commitCalls, 0);
      expect(committedCalls, 0);
      expect(find.text('导入书源失败：读取现有书源时出现异常。'), findsOneWidget);
      expect(find.text('书源已保存，无法读取书源列表'), findsNothing);
      expect(find.text('确认导入书源'), findsOneWidget);
      expect(find.text('搜索并加入书架'), findsNothing);
      expect(await repository.getAll(), isEmpty);
    });

    testWidgets('切换书源清理旧结果，迟到成功或错误不污染新书源', (tester) async {
      final first = Completer<List<SearchBook>>();
      final second = Completer<List<SearchBook>>();
      var calls = 0;
      await _pumpHost(
        tester,
        initialJson: const [_oldSourceJson, _fileSourceJson],
        onSearch: (source, keyword) async {
          calls += 1;
          if (calls == 1) return first.future;
          if (calls == 2) return second.future;
          if (calls == 3) {
            return <SearchBook>[
              SearchBook(
                name: '新源结果',
                author: '作者',
                bookUrl: '/new',
                origin: source.bookSourceUrl,
                originName: source.bookSourceName,
              ),
            ];
          }
          throw const SourceSearchException('token=private-error');
        },
      );
      await _openAddSourceDialog(tester);
      expect(_selectedDropdownValue(tester), 'https://example.test/old');

      await tester.enterText(find.byType(TextField), '旧关键词');
      await tester.tap(find.text('搜索'));
      await tester.pump();
      expect(find.text('正在搜索书源…'), findsOneWidget);
      await _selectSource(tester, '文件书源');
      expect(_selectedDropdownValue(tester), 'https://example.test/from-file');
      expect(find.text('正在搜索书源…'), findsNothing);
      expect(_isEnabled(tester, '搜索'), isTrue);

      first.complete(<SearchBook>[
        const SearchBook(name: '祖源结果', author: '作者', bookUrl: '/old'),
      ]);
      await tester.pumpAndSettle();
      expect(find.text('祖源结果'), findsNothing);
      expect(find.text('找到 1 本'), findsNothing);

      await tester.enterText(find.byType(TextField), '新关键词');
      await tester.tap(find.text('搜索'));
      await tester.pump();
      expect(find.text('正在搜索书源…'), findsOneWidget);
      await _selectSource(tester, '旧书源');
      second.completeError(TimeoutException('token=stale'));
      await tester.pumpAndSettle();
      expect(find.text('搜索超时，请稍后重试。'), findsNothing);
      expect(find.text('正在搜索书源…'), findsNothing);
      expect(_selectedDropdownValue(tester), 'https://example.test/old');

      await tester.enterText(find.byType(TextField), '可搜');
      await tester.tap(find.text('搜索'));
      await tester.pumpAndSettle();
      expect(find.text('找到 1 本'), findsOneWidget);
      expect(find.text('新源结果'), findsWidgets);

      await _selectSource(tester, '文件书源');
      expect(find.text('找到 1 本'), findsNothing);
      expect(find.text('新源结果'), findsNothing);

      await tester.enterText(find.byType(TextField), '触发失败');
      await tester.tap(find.text('搜索'));
      await tester.pumpAndSettle();
      expect(find.text('搜索时出了点问题，请稍后重试。'), findsOneWidget);
      expect(find.textContaining('token=private-error'), findsNothing);
      await _selectSource(tester, '旧书源');
      expect(find.text('搜索时出了点问题，请稍后重试。'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('在此搜书切回图片源、清理错误并聚焦搜索关键词', (tester) async {
      await _pumpHost(
        tester,
        initialJson: const [_oldSourceJson],
        onSearch: (source, keyword) async {
          throw TimeoutException('token=private');
        },
      );
      await _openAddSourceDialog(tester);
      expect(find.text('旧书源'), findsOneWidget);
      await tester.tap(find.text('再导入一个'));
      await tester.pumpAndSettle();
      await _previewInput(tester, _imageSourceJson);
      await _confirmPreview(tester);
      expect(_selectedDropdownValue(tester), 'https://example.test/comic');
      expect(find.text('在此搜书'), findsOneWidget);

      await _selectSource(tester, '旧书源');
      expect(_selectedDropdownValue(tester), 'https://example.test/old');
      await tester.enterText(find.byType(TextField), '关键词');
      await tester.tap(find.text('搜索'));
      await tester.pumpAndSettle();
      expect(find.text('搜索超时，请稍后重试。'), findsOneWidget);
      expect(find.textContaining('token=private'), findsNothing);

      await tester.tap(find.text('在此搜书'));
      await tester.pumpAndSettle();
      expect(_selectedDropdownValue(tester), 'https://example.test/comic');
      expect(find.text('搜索超时，请稍后重试。'), findsNothing);
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.focusNode?.hasFocus, isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('回到输入清理上轮摘要与搜索错误', (tester) async {
      await _pumpHost(tester);
      await _openAddSourceDialog(tester);
      await _previewInput(tester, _fileSourceJson);
      await _confirmPreview(tester);
      expect(find.text('成功导入 1 个书源。'), findsOneWidget);

      await tester.tap(find.text('搜索'));
      await tester.pumpAndSettle();
      expect(find.text('先输入书名或作者，再开始搜索。'), findsOneWidget);

      await tester.tap(find.text('再导入一个'));
      await tester.pumpAndSettle();

      expect(find.text('添加书源'), findsOneWidget);
      expect(find.text('成功导入 1 个书源。'), findsNothing);
      expect(find.text('先输入书名或作者，再开始搜索。'), findsNothing);
      expect(find.text('请勾选至少一个需要保存的书源。'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('同一弹窗多轮导入只回传实际累计入架数量', (tester) async {
      final host = await _pumpHost(
        tester,
        onSearch: (source, keyword) async => <SearchBook>[
          SearchBook(
            name: '书$keyword',
            author: '作者',
            bookUrl: '/$keyword',
            origin: source.bookSourceUrl,
            originName: source.bookSourceName,
          ),
        ],
      );
      await _openAddSourceDialog(tester);
      await _previewInput(tester, _fileSourceJson);
      await _confirmPreview(tester);
      await tester.enterText(find.byType(TextField), '一');
      await tester.tap(find.text('搜索'));
      await tester.pumpAndSettle();
      expect(find.text('书一'), findsWidgets);
      await tester.tap(find.text('加入书架'));
      await tester.pumpAndSettle();
      expect(find.text('已加入 1 本书到书架。'), findsOneWidget);

      await tester.tap(find.text('再导入一个'));
      await tester.pumpAndSettle();
      await _previewInput(tester, _oldSourceJson);
      await _confirmPreview(tester);
      await tester.enterText(find.byType(TextField), '二');
      await tester.tap(find.text('搜索'));
      await tester.pumpAndSettle();
      expect(find.text('书二'), findsWidgets);
      await tester.tap(find.text('加入书架'));
      await tester.pumpAndSettle();
      expect(find.text('已加入 2 本书到书架。'), findsOneWidget);

      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();
      expect(await host.dialogResult, 2);
      expect(host.controller.books, hasLength(2));
      expect(tester.takeException(), isNull);
    });

    testWidgets('多轮导入未加入书籍不虚增回传数量', (tester) async {
      final host = await _pumpHost(
        tester,
        onSearch: (source, keyword) async => <SearchBook>[
          SearchBook(
            name: '书$keyword',
            author: '作者',
            bookUrl: '/$keyword',
            origin: source.bookSourceUrl,
            originName: source.bookSourceName,
          ),
        ],
      );
      await _openAddSourceDialog(tester);
      await _previewInput(tester, _fileSourceJson);
      await _confirmPreview(tester);
      await tester.enterText(find.byType(TextField), '一');
      await tester.tap(find.text('搜索'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('加入书架'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('再导入一个'));
      await tester.pumpAndSettle();
      await _previewInput(tester, _oldSourceJson);
      await _confirmPreview(tester);
      await tester.enterText(find.byType(TextField), '二');
      await tester.tap(find.text('搜索'));
      await tester.pumpAndSettle();
      expect(find.text('书二'), findsWidgets);
      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();

      expect(await host.dialogResult, 1);
      expect(host.controller.books, hasLength(1));
    });
  });

  group('添加书源 · 复用已有书源', () {
    testWidgets('没有书源时停在输入阶段并提示先导入', (tester) async {
      await _pumpHost(tester);
      await _openAddSourceDialog(tester);

      expect(find.text('添加书源'), findsOneWidget);
      expect(find.text('还没有书源，请先导入书源。'), findsOneWidget);
      expect(find.text('搜索并加入书架'), findsNothing);
      expect(find.text('从文件导入'), findsOneWidget);
      expect(find.text('书源链接或 JSON'), findsOneWidget);
      expect(_isEnabled(tester, '从文件导入'), isTrue);
      expect(_isEnabled(tester, '导入书源'), isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('已有可搜书源时直接进入搜索阶段且不显示导入摘要', (tester) async {
      await _pumpHost(tester, initialJson: const [_oldSourceJson]);
      await _openAddSourceDialog(tester);

      expect(find.text('搜索并加入书架'), findsOneWidget);
      expect(find.text('添加书源'), findsNothing);
      expect(find.text('旧书源'), findsOneWidget);
      expect(find.text('搜索关键词'), findsOneWidget);
      expect(find.text('从文件导入'), findsNothing);
      expect(find.text('书源链接或 JSON'), findsNothing);
      expect(find.text('导入书源'), findsNothing);
      expect(find.text('书源已导入。'), findsNothing);
      expect(find.textContaining('成功导入'), findsNothing);
      expect(find.text('再导入一个'), findsOneWidget);

      await tester.tap(find.text('再导入一个'));
      await tester.pumpAndSettle();

      expect(find.text('添加书源'), findsOneWidget);
      expect(find.text('从文件导入'), findsOneWidget);
      expect(find.text('导入书源'), findsOneWidget);
      expect(_isEnabled(tester, '从文件导入'), isTrue);
      expect(_isEnabled(tester, '导入书源'), isTrue);
      expect(find.text('搜索并加入书架'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('关闭弹窗后重开仍能直接进入已有可搜源搜索', (tester) async {
      await _pumpHost(tester, initialJson: const [_oldSourceJson]);
      await _openAddSourceDialog(tester);
      expect(find.text('搜索并加入书架'), findsOneWidget);

      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);

      await tester.tap(find.text('打开添加书源'));
      await tester.pumpAndSettle();

      expect(find.text('搜索并加入书架'), findsOneWidget);
      expect(find.text('添加书源'), findsNothing);
      expect(find.text('书源已导入。'), findsNothing);
      expect(find.textContaining('成功导入'), findsNothing);
      expect(find.byType(Dialog), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('同址异名书源分别展示并独立选中后搜索', (tester) async {
      const base = BookSource(
        bookSourceUrl: 'https://shared.example.test/source',
        bookSourceName: '同址甲书局',
        searchUrl: '/search?q={{key}}',
        ruleSearch: BookListRule(bookList: 'tag.li'),
      );
      const variantRaw = BookSource(
        bookSourceUrl: 'https://shared.example.test/source',
        bookSourceName: '同址乙书局',
        searchUrl: '/search?q={{key}}',
        ruleSearch: BookListRule(bookList: 'tag.li'),
      );
      final variant = variantRaw.copyWith(
        sourceKey: BookSource.allocateSourceKey(
          variantRaw.bookSourceUrl,
          variantRaw.bookSourceName,
          {base.sourceKey},
        ),
      );
      final repository = _ControlledSourceRepository(
        initialSources: [base, variant],
      );
      final searched = <BookSource>[];
      await _pumpHost(
        tester,
        repository: repository,
        onSearch: (source, keyword) async {
          searched.add(source);
          return const <SearchBook>[];
        },
      );
      await _openAddSourceDialog(tester);
      expect(_selectedDropdownValue(tester), base.sourceKey);
      expect(find.text(base.bookSourceName), findsOneWidget);

      await _selectSource(tester, variant.bookSourceName);
      expect(_selectedDropdownValue(tester), variant.sourceKey);
      expect(find.text(variant.bookSourceName), findsOneWidget);

      await tester.enterText(find.byType(TextField), '关键词');
      await tester.tap(find.text('搜索'));
      await tester.pumpAndSettle();
      expect(searched, hasLength(1));
      expect(searched.single.sourceKey, variant.sourceKey);
      expect(searched.single.bookSourceName, variant.bookSourceName);
      expect(searched.single.bookSourceUrl, base.bookSourceUrl);

      await _selectSource(tester, base.bookSourceName);
      expect(_selectedDropdownValue(tester), base.sourceKey);
      await tester.tap(find.text('搜索'));
      await tester.pumpAndSettle();
      expect(searched, hasLength(2));
      expect(searched.last.sourceKey, base.sourceKey);
      expect(tester.takeException(), isNull);
    });

    testWidgets('同址异名只选一条保存后搜索复用精确选中实际保存书源', (tester) async {
      final repository = _ControlledSourceRepository();
      final searched = <BookSource>[];
      await _pumpHost(
        tester,
        repository: repository,
        initialJson: const [_oldSourceJson],
        onSearch: (source, keyword) async {
          searched.add(source);
          return const <SearchBook>[];
        },
      );
      await _openAddSourceDialog(tester);
      expect(find.text('搜索并加入书架'), findsOneWidget);
      await tester.tap(find.text('再导入一个'));
      await tester.pumpAndSettle();

      await _previewInput(tester, '''[
          {
            "bookSourceUrl":"https://shared.example.test/source",
            "bookSourceName":"同址新甲",
            "searchUrl":"/search?q={{key}}",
            "ruleSearch":{"bookList":"tag.li"}
          },
          {
            "bookSourceUrl":"https://shared.example.test/source",
            "bookSourceName":"同址新乙",
            "searchUrl":"/search?q={{key}}",
            "ruleSearch":{"bookList":"tag.li"}
          }
        ]''');
      expect(find.text('已选：新增 2 个，替换 0 个'), findsOneWidget);
      await _togglePreviewChoice(tester, 0);
      expect(_previewCheckbox(tester, 0).value, isFalse);
      expect(_previewCheckbox(tester, 1).value, isTrue);
      expect(find.text('已选：新增 1 个，替换 0 个'), findsOneWidget);

      await _confirmPreview(tester);
      expect(find.text('搜索并加入书架'), findsOneWidget);
      expect(find.text('同址新甲'), findsNothing);

      final sources = await repository.getAll();
      expect(sources, hasLength(2));
      expect(
        sources.where((source) => source.bookSourceName == '同址新甲'),
        isEmpty,
      );
      final savedB = sources.singleWhere(
        (source) => source.bookSourceName == '同址新乙',
      );
      expect(savedB.bookSourceUrl, 'https://shared.example.test/source');
      expect(savedB.sourceKey, 'https://shared.example.test/source');
      expect(_selectedDropdownValue(tester), savedB.sourceKey);
      expect(_selectedDropdownValue(tester), isNot('https://example.test/old'));

      await tester.enterText(find.byType(TextField), '关键词');
      await tester.tap(find.text('搜索'));
      await tester.pumpAndSettle();
      expect(searched, hasLength(1));
      expect(searched.single.sourceKey, savedB.sourceKey);
      expect(searched.single.bookSourceName, '同址新乙');
      expect(
        searched.single.bookSourceUrl,
        'https://shared.example.test/source',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('全部书源停用时停在输入阶段并提示停用', (tester) async {
      final repository = _ControlledSourceRepository();
      await _pumpHost(
        tester,
        repository: repository,
        initialJson: const [_disabledSourceJson],
      );
      await _openAddSourceDialog(tester);

      expect(find.text('添加书源'), findsOneWidget);
      expect(find.text('所有书源均已停用。请导入可用于搜书的书源。'), findsOneWidget);
      expect(find.text('搜索并加入书架'), findsNothing);
      expect(find.text('还没有书源，请先导入书源。'), findsNothing);
      expect(_isEnabled(tester, '从文件导入'), isTrue);
      expect(_isEnabled(tester, '导入书源'), isTrue);
      expect(
        (await repository.getAll())
            .where((s) => !s.enabled)
            .map((s) => s.bookSourceUrl)
            .toList(),
        ['https://example.test/disabled'],
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('启用源缺少搜索地址时提示对应空态', (tester) async {
      await _pumpHost(tester, initialJson: const [_noSearchSourceJson]);
      await _openAddSourceDialog(tester);

      expect(find.text('添加书源'), findsOneWidget);
      expect(find.text('已启用的书源缺少搜索地址。请导入可用于搜书的书源。'), findsOneWidget);
      expect(find.text('所有书源均已停用。请导入可用于搜书的书源。'), findsNothing);
      expect(find.text('搜索并加入书架'), findsNothing);
      expect(_isEnabled(tester, '从文件导入'), isTrue);
      expect(_isEnabled(tester, '导入书源'), isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('按插入顺序跳过停用源并选中第一条可搜书源', (tester) async {
      await _pumpHost(
        tester,
        initialJson: const [
          _disabledSourceJson,
          _oldSourceJson,
          _fileSourceJson,
        ],
      );
      await _openAddSourceDialog(tester);

      expect(find.text('搜索并加入书架'), findsOneWidget);
      expect(find.text('选择要搜索的书源'), findsOneWidget);
      expect(_selectedDropdownValue(tester), 'https://example.test/old');
      expect(find.text('停用书源'), findsNothing);
      expect(find.text('旧书源'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('仓库读取失败时停在输入阶段且原有导入入口可用', (tester) async {
      final repository = _ControlledSourceRepository(throwOnFirstGetAll: true);
      final host = await _pumpHost(
        tester,
        repository: repository,
        onPickFile: (service) => service.previewJsonText(_fileSourceJson),
      );
      await _openAddSourceDialog(tester);

      expect(repository.getAllCalls, 1);
      expect(find.text('添加书源'), findsOneWidget);
      expect(find.text('还没有书源，请先导入书源。'), findsNothing);
      expect(find.text('所有书源均已停用。请导入可用于搜书的书源。'), findsNothing);
      expect(find.text('已启用的书源缺少搜索地址。请导入可用于搜书的书源。'), findsNothing);
      expect(_isEnabled(tester, '从文件导入'), isTrue);
      expect(_isEnabled(tester, '导入书源'), isTrue);

      await tester.tap(find.text('从文件导入'));
      await tester.pumpAndSettle();

      expect(host.importService.pickCalls, 1);
      await _confirmPreview(tester);
      expect(find.text('搜索并加入书架'), findsOneWidget);
      expect(find.text('成功导入 1 个书源。'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('关闭弹窗后延迟读取返回不抛异常', (tester) async {
      final repository = _ControlledSourceRepository(delayFirstGetAll: true);
      final host = await _pumpHost(tester, repository: repository);
      await _openAddSourceDialog(tester);

      expect(repository.getAllCalls, 1);
      expect(find.text('添加书源'), findsOneWidget);

      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);

      repository.firstGetAll.complete(const <BookSource>[]);
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(await host.dialogResult, 0);
    });

    testWidgets('导入进行中时复用读取结果不覆盖当前导入', (tester) async {
      final initialSource = BookSource.fromJson(const <String, dynamic>{
        'bookSourceUrl': 'https://example.test/old',
        'bookSourceName': '旧书源',
        'searchUrl': 'https://example.test/old/s?q={{key}}',
        'ruleSearch': {'bookList': 'books'},
      });
      final repository = _ControlledSourceRepository(
        initialSources: <BookSource>[initialSource],
        delayFirstGetAll: true,
      );
      final pendingFile = Completer<SourceImportPreview?>();
      final host = await _pumpHost(
        tester,
        repository: repository,
        onPickFile: (_) => pendingFile.future,
      );
      await _openAddSourceDialog(tester);
      expect(find.text('添加书源'), findsOneWidget);

      await tester.tap(find.text('从文件导入'));
      await tester.pump();
      await tester.pump();
      expect(find.text('正在导入文件…'), findsOneWidget);
      expect(repository.getAllCalls, 1);

      repository.firstGetAll.complete(<BookSource>[initialSource]);
      await tester.pump();

      // 复用结果不覆盖进行中的导入。
      expect(find.text('添加书源'), findsOneWidget);
      expect(find.text('正在导入文件…'), findsOneWidget);
      expect(find.text('搜索并加入书架'), findsNothing);

      pendingFile.complete(
        await host.importService.previewJsonText(_fileSourceJson),
      );
      await tester.pumpAndSettle();
      await _confirmPreview(tester);

      expect(find.text('搜索并加入书架'), findsOneWidget);
      expect(find.text('成功导入 1 个书源。'), findsOneWidget);
      expect(find.text('选择要搜索的书源'), findsOneWidget);
      expect(_selectedDropdownValue(tester), 'https://example.test/from-file');
      expect(tester.takeException(), isNull);
    });
  });

  group('添加书源 · 大量书源选择器', () {
    List<BookSource> bulkSources(int count) => <BookSource>[
      for (var i = 0; i < count; i++)
        BookSource(
          bookSourceUrl: 'https://bulk.example.test/source-$i',
          bookSourceName: '批量书源${i.toString().padLeft(3, '0')}',
          searchUrl: '/bulk/$i?q={{key}}',
          ruleSearch: const BookListRule(bookList: 'books'),
        ),
    ];

    Future<void> openPicker(WidgetTester tester, int total) async {
      await tester.tap(find.byType(DropdownButton<String>));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.text('搜索全部 $total 个书源…').last);
      await tester.pumpAndSettle();
      expect(find.text('选择书源'), findsOneWidget);
    }

    testWidgets('书源超过 12 个时下拉截断，并可打开弹窗搜索全部书源', (tester) async {
      final sources = bulkSources(25);
      await _pumpHost(
        tester,
        repository: _ControlledSourceRepository(initialSources: sources),
      );
      await _openAddSourceDialog(tester);

      // 下拉只保留当前选中项 + 少量候选，再加一个哨兵项，不会为 25 条全建菜单。
      final dropdown = tester.widget<DropdownButton<String>>(
        find.byType(DropdownButton<String>),
      );
      expect(dropdown.items, hasLength(13));
      expect((dropdown.items!.first.child as Text).data, '搜索全部 25 个书源…');
      expect(
        dropdown.items!.map((item) => item.value),
        contains(sources.first.sourceKey),
      );
      expect(_selectedDropdownValue(tester), sources.first.sourceKey);

      await openPicker(tester, 25);
      // 打开弹窗不改变当前选中源。
      expect(_selectedDropdownValue(tester), sources.first.sourceKey);
      expect(find.text('共 25 个书源，匹配 25 个，已显示 25 个'), findsOneWidget);

      final query = find.byKey(const ValueKey('source-picker-query'));
      await tester.enterText(query, '批量书源023');
      await tester.pump();
      expect(find.text('共 25 个书源，匹配 1 个，已显示 1 个'), findsOneWidget);
      final tile = find.byKey(
        const ValueKey('source-picker-https://bulk.example.test/source-23'),
      );
      expect(tile, findsOneWidget);
      await tester.tap(tile);
      await tester.pumpAndSettle();

      expect(find.text('选择书源'), findsNothing);
      expect(_selectedDropdownValue(tester), sources[23].sourceKey);
      expect(find.text('批量书源023'), findsWidgets);
      // 选中的源即使不在前 12 个候选里，也会补进截断后的下拉，避免断言失败。
      final refreshed = tester.widget<DropdownButton<String>>(
        find.byType(DropdownButton<String>),
      );
      expect(
        refreshed.items!.map((item) => item.value),
        contains(sources[23].sourceKey),
      );
      expect(refreshed.items, hasLength(13));

      // 再次打开弹窗：当前选中项置顶展示。
      await openPicker(tester, 25);
      final firstTile = tester.widget<ListTile>(find.byType(ListTile).first);
      expect((firstTile.title! as Text).data, '批量书源023');
      await tester.tap(find.widgetWithText(TextButton, '取消'));
      await tester.pumpAndSettle();
      expect(find.text('选择书源'), findsNothing);
      expect(_selectedDropdownValue(tester), sources[23].sourceKey);
      expect(tester.takeException(), isNull);
    });

    testWidgets('弹窗按页渲染候选，搜索与空态都不会一次建满全部菜单项', (tester) async {
      final sources = bulkSources(120);
      await _pumpHost(
        tester,
        repository: _ControlledSourceRepository(initialSources: sources),
      );
      await _openAddSourceDialog(tester);
      await openPicker(tester, 120);

      expect(find.text('共 120 个书源，匹配 120 个，已显示 50 个'), findsOneWidget);
      final results = find.byKey(const PageStorageKey('source-picker-results'));
      expect(
        tester.widget<ListView>(results).childrenDelegate.estimatedChildCount,
        50,
      );
      expect(
        tester.widgetList<ListTile>(find.byType(ListTile)).length,
        lessThan(120),
      );

      await tester.tap(find.byKey(const ValueKey('source-picker-more')));
      await tester.pump();
      expect(find.text('共 120 个书源，匹配 120 个，已显示 100 个'), findsOneWidget);
      expect(
        tester.widget<ListView>(results).childrenDelegate.estimatedChildCount,
        100,
      );

      await tester.tap(find.byKey(const ValueKey('source-picker-more')));
      await tester.pump();
      expect(find.text('共 120 个书源，匹配 120 个，已显示 120 个'), findsOneWidget);
      expect(find.byKey(const ValueKey('source-picker-more')), findsNothing);

      final query = find.byKey(const ValueKey('source-picker-query'));
      await tester.enterText(query, '批量书源119');
      await tester.pump();
      // 换关键词后回到第一页，只渲染命中项。
      expect(find.text('共 120 个书源，匹配 1 个，已显示 1 个'), findsOneWidget);
      expect(
        tester.widget<ListView>(results).childrenDelegate.estimatedChildCount,
        1,
      );

      await tester.enterText(query, '无此源');
      await tester.pump();
      expect(find.text('共 120 个书源，匹配 0 个，已显示 0 个'), findsOneWidget);
      expect(find.text('没有匹配的书源，换个关键词试试。'), findsOneWidget);

      await tester.tap(find.widgetWithText(TextButton, '取消'));
      await tester.pumpAndSettle();
      expect(find.text('选择书源'), findsNothing);
      expect(_selectedDropdownValue(tester), sources.first.sourceKey);
      expect(tester.takeException(), isNull);
    });
  });

  group('添加书源 · 离线回放样本', () {
    testWidgets('复用 04 图库漫画可搜可看分类，但加入书架被拦截且无写入', (tester) async {
      final fixtureText = loadTukuFixture04Text();
      final networkGuard = ReplayNetworkGuard();
      final ruleGuard = ReplayRuleGuard();
      final storage = InMemoryReaderStorage();
      BookSource? discovered;
      final host = await _pumpHost(
        tester,
        initialJson: [fixtureText],
        networkGuard: networkGuard,
        ruleGuard: ruleGuard,
        storage: storage,
        onDiscoverSource: (source) => discovered = source,
      );
      final storageBefore = storage.snapshot;
      expect(storageBefore, isEmpty);

      await _openAddSourceDialog(tester);
      expect(find.text('搜索并加入书架'), findsOneWidget);
      expect(find.text('图库漫画'), findsOneWidget);
      expect(_isEnabled(tester, '看分类'), isTrue);
      expect(_isEnabled(tester, '在此搜书'), isTrue);

      const keyword = '和青梅竹马之间不会有恋爱喜剧';
      final field = find.byType(TextField);
      await tester.ensureVisible(field);
      await tester.enterText(field, keyword);
      await tester.pump();
      await tester.tap(find.text('搜索'));
      await tester.pumpAndSettle();

      expect(find.text(keyword), findsWidgets);
      expect(host.importService.searchCalls, 1);
      final addButton = find.text('加入书架');
      expect(addButton, findsWidgets);
      await tester.ensureVisible(addButton.first);
      await tester.pumpAndSettle();
      await tester.tap(addButton.first);
      await tester.pumpAndSettle();

      expect(find.text('离线回放样本暂不支持加入书架，仍可阅读。'), findsOneWidget);
      expect(host.controller.books, isEmpty);
      expect(storage.snapshot, equals(storageBefore));
      expect(networkGuard.attempts, isEmpty);
      expect(ruleGuard.attempts, isEmpty);

      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();
      expect(await host.dialogResult, 0);
      expect(discovered, isNull);
      expect(host.controller.books, isEmpty);
      expect(storage.snapshot, equals(storageBefore));

      await tester.tap(find.text('打开添加书源'));
      await tester.pumpAndSettle();
      expect(find.text('搜索并加入书架'), findsOneWidget);
      expect(_isEnabled(tester, '看分类'), isTrue);
      await tester.tap(find.text('看分类'));
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
      expect(await host.dialogResult, 0);
      expect(discovered?.bookSourceUrl, 'https://www.tuku.cc/');
      expect(discovered?.bookSourceType, 2);
      expect(host.controller.books, isEmpty);
      expect(storage.snapshot, equals(storageBefore));
      expect(networkGuard.attempts, isEmpty);
      expect(ruleGuard.attempts, isEmpty);
      expect(tester.takeException(), isNull);
    });
  });
}
