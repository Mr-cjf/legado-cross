import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/models/rules.dart';
import 'package:legado_cross/core/parser/parse_models.dart';
import 'package:legado_cross/core/services/app_services.dart';
import 'package:legado_cross/features/reader/data/reader_content_repository.dart';
import 'package:legado_cross/features/reader/data/reader_controller.dart';
import 'package:legado_cross/features/reader/data/reader_models.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/features/reader/presentation/reader_page.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:material_ui/material_ui.dart';

// 多角色朗读第 1 阶段冒烟：文本菜单出现「多角色朗读」入口，点击后打开朗读面板
// （手机为底部弹层、桌面 ≥1200 为右侧栏），面板展示引擎状态、播放控制与角色区。
// 全程离线，不触网、不读写用户数据；不实际触发 TTS（避免平台通道与定时器）。

const Size _phoneSize = Size(390, 844);
const Size _desktopSize = Size(1280, 800);

const ValueKey<String> _speechButtonKey = ValueKey('reader-speech-button');
const ValueKey<String> _speechPanelKey = ValueKey('speech-panel');
const ValueKey<String> _engineLabelKey = ValueKey('speech-engine-label');
const ValueKey<String> _progressLabelKey = ValueKey('speech-progress-label');

const _source = BookSource(
  bookSourceUrl: 'https://speech.example',
  bookSourceName: '朗读联调源',
  searchUrl: '/search?q={{key}}',
  ruleSearch: BookListRule(bookList: 'books'),
);

const _chapters = <ChapterInfo>[
  ChapterInfo(title: '第一章 灯下', url: 'chapter/1'),
  ChapterInfo(title: '第二章 远行', url: 'chapter/2'),
];

const _book = BookshelfBook(
  id: 'speech-smoke-shelf-id',
  title: '朗读联调',
  author: '林舟',
  origin: BookOrigin.network,
  sourceUrl: 'https://speech.example',
  sourceName: '朗读联调源',
  bookUrl: 'https://speech.example/book/1',
);

const String _chapterContent =
    '张三推门进来，灯影晃了一下。\n“你来了。”他低声说。\n窗外起了风，檐下的铃铛轻轻响。';

class _SpeechSmokeContent extends ReaderContentRepository {
  _SpeechSmokeContent(InMemoryReaderStorage storage, AppServices services)
    : super(storage: storage, services: services);

  @override
  Future<BookSource?> findSource(String sourceUrl) async => _source;

  @override
  Future<String> sourceNameFor(String sourceUrl) async =>
      _source.bookSourceName;

  @override
  Future<BookInfo?> loadBookInfoFor(ContentBookRef ref) async => null;

  @override
  Future<List<ChapterInfo>> loadTocFor(
    ContentBookRef ref, {
    String origin = 'user',
  }) async => _chapters;

  @override
  Future<ChapterText> loadChapterFor(ContentBookRef ref, int index) async {
    return ChapterText(
      title: _chapters[index].title,
      content: _chapterContent,
      fromCache: true,
    );
  }
}

class _SpeechSmokeController extends ReaderController {
  _SpeechSmokeController(
    InMemoryReaderStorage storage,
    AppServices services,
    this._repository,
  ) : super(
        storage: storage,
        services: services,
        progressSaveDebounce: const Duration(milliseconds: 1),
      );

  final _SpeechSmokeContent _repository;

  @override
  ReaderContentRepository get content => _repository;
}

Future<ReaderController> _pumpReader(
  WidgetTester tester, {
  required Size size,
}) async {
  tester.view.physicalSize = size;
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
  await setup.addBook(_book);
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

  final controller = _SpeechSmokeController(
    storage,
    services,
    _SpeechSmokeContent(storage, services),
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

void main() {
  testWidgets('手机：文本菜单出现「多角色朗读」入口，点击打开朗读面板并可关闭', (tester) async {
    await _pumpReader(tester, size: _phoneSize);

    expect(
      find.byKey(_speechButtonKey),
      findsOneWidget,
      reason: '文本菜单应有「多角色朗读」按钮',
    );
    expect(find.byTooltip('多角色朗读'), findsOneWidget);

    await tester.tap(find.byKey(_speechButtonKey));
    await tester.pumpAndSettle();

    expect(find.byKey(_speechPanelKey), findsOneWidget, reason: '底部弹层应出现朗读面板');
    expect(find.text('多角色朗读'), findsWidgets);
    expect(
      tester.widget<Text>(find.byKey(_engineLabelKey)).data,
      '系统语音',
      reason: '未开始朗读时默认展示系统语音状态',
    );
    expect(
      tester.widget<Text>(find.byKey(_progressLabelKey)).data,
      '未开始',
      reason: '尚无分段时句进度显示「未开始」',
    );
    expect(
      find.byKey(const ValueKey<String>('speech-play-button')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('speech-narrator-row')),
      findsOneWidget,
      reason: '角色与音色区固定有旁白行',
    );
    expect(
      find.byKey(const ValueKey<String>('speech-current-card')),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey<String>('speech-close-button')));
    await tester.pumpAndSettle();
    expect(find.byKey(_speechPanelKey), findsNothing, reason: '点关闭应收起朗读面板');
    expect(
      find.byKey(_speechButtonKey),
      findsOneWidget,
      reason: '关闭面板后阅读页入口仍在',
    );
  });

  testWidgets('手机：点「播放」进入朗读（测试环境无系统语音，降级静音跟读），随后可停止', (
    tester,
  ) async {
    await _pumpReader(tester, size: _phoneSize);
    await tester.tap(find.byKey(_speechButtonKey));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey<String>('speech-play-button')));
    await tester.pump();
    // 系统语音探测在无平台通道时最多等 3 秒超时后降级为静音跟读。
    await tester.pump(const Duration(seconds: 4));
    await tester.pump();

    expect(
      find.byKey(const ValueKey<String>('speech-pause-button')),
      findsOneWidget,
      reason: '播放中主按钮变为暂停',
    );
    expect(
      tester.widget<Text>(find.byKey(_engineLabelKey)).data,
      '静音跟读 · 本机无可用中文语音',
      reason: '测试环境无系统语音通道，应降级静音跟读',
    );
    expect(
      tester.widget<Text>(find.byKey(_progressLabelKey)).data,
      isNot('未开始'),
      reason: '开始后应显示「当前句/总句数」',
    );
    expect(
      find.byKey(const ValueKey<String>('speech-current-text')),
      findsOneWidget,
      reason: '当前句卡片应展示正在朗读的句子',
    );

    await tester.tap(find.byKey(const ValueKey<String>('speech-stop-button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(
      find.byKey(const ValueKey<String>('speech-play-button')),
      findsOneWidget,
      reason: '停止后主按钮回到播放',
    );
    // 卸载页面，释放朗读控制器与静音引擎的定时器。
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('桌面：≥1200 宽时「多角色朗读」打开右侧栏并可再次点击收起', (tester) async {
    await _pumpReader(tester, size: _desktopSize);

    await tester.tap(find.byKey(_speechButtonKey));
    await tester.pumpAndSettle();

    expect(find.byKey(_speechPanelKey), findsOneWidget, reason: '桌面应显示右侧栏朗读面板');
    expect(find.byKey(_engineLabelKey), findsOneWidget);

    await tester.tap(find.byKey(_speechButtonKey));
    await tester.pumpAndSettle();
    expect(find.byKey(_speechPanelKey), findsNothing, reason: '再次点击入口应收起右侧栏');
  });

  testWidgets('面板空态：未开始朗读时显示提示且不出现改派下拉', (tester) async {
    await _pumpReader(tester, size: _phoneSize);
    await tester.tap(find.byKey(_speechButtonKey));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey<String>('speech-current-empty')),
      findsOneWidget,
      reason: '未开始朗读时「当前句」卡片显示空态提示',
    );
    expect(
      find.byKey(const ValueKey<String>('speech-assign-dropdown')),
      findsNothing,
      reason: '空态下不提供「改派这句」下拉',
    );
    expect(
      find.byKey(const ValueKey<String>('speech-play-button')),
      findsOneWidget,
      reason: '空态下播放按钮仍可操作',
    );
    expect(
      find.byKey(const ValueKey<String>('speech-narrator-row')),
      findsOneWidget,
    );
  });

  testWidgets('面板表单：添加角色空名 / 超长 / 重名给提示且不保存', (tester) async {
    await _pumpReader(tester, size: _phoneSize);
    await tester.tap(find.byKey(_speechButtonKey));
    await tester.pumpAndSettle();

    final addButton = find.byKey(const ValueKey<String>('speech-add-character'));
    final nameField = find.byKey(const ValueKey<String>('speech-character-name'));
    final saveButton = find.byKey(
      const ValueKey<String>('speech-character-save'),
    );
    final errorText = find.byKey(
      const ValueKey<String>('speech-character-error'),
    );
    String? errorOf(WidgetTester t) => t.widget<Text>(errorText).data;

    await tester.ensureVisible(addButton);
    await tester.pumpAndSettle();
    await tester.tap(addButton);
    await tester.pumpAndSettle();

    // 空名：提示且对话框不关闭。
    await tester.tap(saveButton);
    await tester.pumpAndSettle();
    expect(errorText, findsOneWidget);
    expect(errorOf(tester), contains('不能为空'));
    expect(nameField, findsOneWidget, reason: '校验失败不应关闭对话框');

    // 超过 12 字：提示且不保存。
    await tester.enterText(nameField, '张三李四王五赵六钱七孙八周九');
    await tester.tap(saveButton);
    await tester.pumpAndSettle();
    expect(errorText, findsOneWidget);
    expect(errorOf(tester), contains('最多 12 个字'));
    expect(nameField, findsOneWidget);

    // 合法名字：保存成功并关闭对话框。
    await tester.enterText(nameField, '张三');
    await tester.tap(saveButton);
    await tester.pumpAndSettle();
    expect(nameField, findsNothing, reason: '保存成功后对话框关闭');
    expect(find.text('张三'), findsWidgets);

    // 重名：再次添加同名角色应提示且不关闭。
    await tester.ensureVisible(addButton);
    await tester.pumpAndSettle();
    await tester.tap(addButton);
    await tester.pumpAndSettle();
    await tester.enterText(nameField, '张三');
    await tester.tap(saveButton);
    await tester.pumpAndSettle();
    expect(errorText, findsOneWidget);
    expect(errorOf(tester), contains('同名'));
    expect(nameField, findsOneWidget, reason: '重名不应关闭对话框');
  });
}
