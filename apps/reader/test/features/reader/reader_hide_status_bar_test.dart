import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/models/rules.dart';
import 'package:legado_cross/core/parser/parse_models.dart';
import 'package:legado_cross/core/services/app_services.dart';
import 'package:legado_cross/features/reader/data/reader_content_repository.dart';
import 'package:legado_cross/features/reader/data/reader_controller.dart';
import 'package:legado_cross/features/reader/data/reader_models.dart';
import 'package:legado_cross/features/reader/data/reader_settings.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/features/reader/presentation/reader_page.dart';
import 'package:legado_cross/features/reader/presentation/reader_style_panel.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:material_ui/material_ui.dart';

// 「隐藏状态栏」偏好：默认关闭，开启后只在阅读期间调用 SystemChrome 隐藏系统栏，
// 关闭开关或退出阅读恢复；桌面平台禁用开关且不调用系统栏 API。
// 系统栏调用经 SystemChannels.platform 的 mock 记录，全程离线。

const Size _phoneSize = Size(390, 844);
const ValueKey<String> _hideStatusBarSwitchKey = ValueKey(
  'reader-hide-status-bar',
);
const String _uiModeMethod = 'SystemChrome.setEnabledSystemUIMode';

const _source = BookSource(
  bookSourceUrl: 'https://statusbar.example',
  bookSourceName: '松窗书房',
  searchUrl: '/search?q={{key}}',
  ruleSearch: BookListRule(bookList: 'books'),
);

const _chapters = <ChapterInfo>[
  ChapterInfo(title: '第一章 灯塔', url: 'chapter/1'),
  ChapterInfo(title: '第二章 退潮刻痕', url: 'chapter/2'),
];

const _book = BookshelfBook(
  id: 'status-bar-shelf-id',
  title: '雾港来信',
  author: '林舟',
  origin: BookOrigin.network,
  sourceUrl: 'https://statusbar.example',
  sourceName: '松窗书房',
  bookUrl: 'https://statusbar.example/book/1',
);

String _longChapter(int chapter) => List.generate(
  12,
  (index) =>
      '第${index + 1}段（第${chapter + 1}章）：潮声一层层推上岸，把旧木牌打得发亮，'
      '守夜人提着灯走上石阶，听见远处传来船笛，也听见灯塔下的刻痕在风里轻响。',
).join('\n');

final List<String> _contents = <String>[
  for (var i = 0; i < _chapters.length; i++) _longChapter(i),
];

class _StatusBarContent extends ReaderContentRepository {
  _StatusBarContent(InMemoryReaderStorage storage, AppServices services)
    : super(storage: storage, services: services);

  @override
  Future<BookSource?> findSource(String sourceUrl) async => _source;

  @override
  Future<String> sourceNameFor(String sourceUrl) async =>
      _source.bookSourceName;

  @override
  Future<BookInfo?> loadBookInfoFor(ContentBookRef ref) async => null;

  @override
  Future<List<ChapterInfo>> loadTocFor(ContentBookRef ref, {String origin = 'user'}) async => _chapters;

  @override
  Future<ChapterText> loadChapterFor(ContentBookRef ref, int index) async {
    return ChapterText(
      title: _chapters[index].title,
      content: _contents[index],
      fromCache: true,
    );
  }
}

class _StatusBarController extends ReaderController {
  _StatusBarController(
    InMemoryReaderStorage storage,
    AppServices services,
    this._repository,
  ) : super(
        storage: storage,
        services: services,
        progressSaveDebounce: const Duration(milliseconds: 1),
      );

  final _StatusBarContent _repository;

  @override
  ReaderContentRepository get content => _repository;
}

Future<ReaderController> _pumpReader(
  WidgetTester tester, {
  bool hideStatusBar = false,
}) async {
  tester.view.physicalSize = _phoneSize;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  final services = createDefaultAppServices(
    initialSources: const <BookSource>[_source],
  );
  final storage = InMemoryReaderStorage();
  final setup = ReaderController(
    storage: storage,
    services: services,
    progressSaveDebounce: const Duration(milliseconds: 1),
  );
  await setup.load();
  expect(await setup.addBook(_book), isTrue);
  if (hideStatusBar) {
    await setup.updateSettings(
      ReaderSettings.defaults.copyWith(hideStatusBar: true),
    );
  }
  await setup.saveProgress(
    ReadingProgress(
      bookId: _book.id,
      chapterIndex: 0,
      charOffset: 0,
      chapterLength: 0,
      chapterCount: _chapters.length,
      updatedAt: DateTime(2026, 1, 1, 12),
    ),
    immediate: true,
  );
  await setup.flush();
  setup.dispose();

  final controller = _StatusBarController(
    storage,
    services,
    _StatusBarContent(storage, services),
  );
  addTearDown(controller.dispose);
  await controller.load();
  await tester.pumpWidget(
    MaterialApp(
      theme: buildModuTheme(),
      home: ReaderPage(book: _book, controller: controller),
    ),
  );
  await tester.pumpAndSettle();
  return controller;
}

/// 记录经 SystemChannels.platform 发出的全部调用；其余平台调用照常返回 null。
List<MethodCall> _mockSystemChrome() {
  final calls = <MethodCall>[];
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    calls.add(call);
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
  return calls;
}

List<String> _uiModeCalls(List<MethodCall> calls) => calls
    .where((call) => call.method == _uiModeMethod)
    .map((call) => call.arguments as String)
    .toList();

Future<void> _openStylePanel(WidgetTester tester) async {
  await tester.tap(find.byTooltip('样式设置'));
  await tester.pumpAndSettle();
  expect(find.byType(ReaderStylePanel), findsOneWidget);
}

Future<void> _tapStatusBarSwitch(WidgetTester tester) async {
  final finder = find.byKey(_hideStatusBarSwitchKey);
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('默认关闭：进入阅读页不调用系统栏 API', (tester) async {
    final calls = _mockSystemChrome();
    await _pumpReader(tester);
    expect(
      _uiModeCalls(calls),
      isEmpty,
      reason: '默认不隐藏状态栏，普通进入阅读不应改系统栏',
    );
  });

  testWidgets('偏好已开启：进入阅读隐藏状态栏，卸载阅读页恢复', (tester) async {
    final calls = _mockSystemChrome();
    await _pumpReader(tester, hideStatusBar: true);
    expect(
      _uiModeCalls(calls),
      <String>['SystemUiMode.immersiveSticky'],
      reason: '阅读期间按偏好隐藏系统状态栏',
    );

    // 退出阅读（卸载阅读页）：恢复系统栏，下次进入再重新应用偏好。
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(
      _uiModeCalls(calls),
      <String>['SystemUiMode.immersiveSticky', 'SystemUiMode.edgeToEdge'],
      reason: '离开阅读页必须恢复系统栏',
    );
  });

  testWidgets('界面面板开关：切换即隐藏/恢复状态栏并保存偏好', (tester) async {
    final calls = _mockSystemChrome();
    final controller = await _pumpReader(tester);
    expect(controller.settings.hideStatusBar, isFalse);
    expect(_uiModeCalls(calls), isEmpty);

    await _openStylePanel(tester);
    expect(
      tester.widget<Switch>(find.byKey(_hideStatusBarSwitchKey)).value,
      isFalse,
      reason: '开关默认关闭',
    );

    await _tapStatusBarSwitch(tester);
    expect(controller.settings.hideStatusBar, isTrue);
    expect(
      _uiModeCalls(calls),
      <String>['SystemUiMode.immersiveSticky'],
      reason: '开启开关立即隐藏状态栏',
    );

    await _tapStatusBarSwitch(tester);
    expect(controller.settings.hideStatusBar, isFalse);
    expect(
      _uiModeCalls(calls),
      <String>['SystemUiMode.immersiveSticky', 'SystemUiMode.edgeToEdge'],
      reason: '关闭开关立即恢复状态栏',
    );
  });

  testWidgets('桌面平台：开关禁用并说明，且不调用系统栏 API', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final calls = _mockSystemChrome();
    await _pumpReader(tester, hideStatusBar: true);
    expect(
      _uiModeCalls(calls),
      isEmpty,
      reason: '桌面平台不改变系统窗口栏与任务栏',
    );

    await _openStylePanel(tester);
    final switchFinder = find.byKey(_hideStatusBarSwitchKey);
    await tester.ensureVisible(switchFinder);
    await tester.pumpAndSettle();
    expect(
      tester.widget<Switch>(switchFinder).onChanged,
      isNull,
      reason: '桌面平台禁用隐藏状态栏开关',
    );
    expect(find.textContaining('仅移动端可用'), findsOneWidget);
  });
}
