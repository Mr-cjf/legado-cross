import 'package:flutter/services.dart' show LogicalKeyboardKey;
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

// 文字分页翻页动画（pageTurnAnimation）的回归：
// - cover（默认）：旧页位置与不透明度不变，新页整页滑入覆盖，前缘淡阴影，
//   旧页不接受触摸与读屏焦点，最多保留一层旧页，约 280 ms 后移除旧页；
// - slideFade：沿用 210 ms 淡变与 4.5% 短距离滑入；
// - none / 减少动效：直接替换，不创建过渡层；
// - 同一章内翻页才播动画；切换动画设置不重分页（不改分页键与页码）。
// 正文由测试自带的超长章节给出，全程离线，不触网、不读写用户数据。

const Size _phoneSize = Size(390, 844);

/// 覆盖翻页的两层：底层旧页（IgnorePointer）与上层滑入的新页（SlideTransition）。
const ValueKey<String> _underlayKey = ValueKey('reader-page-turn-underlay');
const ValueKey<String> _foregroundKey = ValueKey(
  'reader-page-turn-foreground',
);

final RegExp _pagedLabelPattern = RegExp(
  r'^第 (\d+)/(\d+) 页 · 第 (\d+)/(\d+) 章$',
);

const _source = BookSource(
  bookSourceUrl: 'https://turn.example',
  bookSourceName: '松窗书房',
  searchUrl: '/search?q={{key}}',
  ruleSearch: BookListRule(bookList: 'books'),
);

const _chapters = <ChapterInfo>[
  ChapterInfo(title: '第一章 灯塔', url: 'chapter/1'),
  ChapterInfo(title: '第二章 退潮刻痕', url: 'chapter/2'),
  ChapterInfo(title: '第三章 雨灯', url: 'chapter/3'),
];

const _book = BookshelfBook(
  id: 'reader-turn-shelf-id',
  title: '雾港来信',
  author: '林舟',
  origin: BookOrigin.network,
  sourceUrl: 'https://turn.example',
  sourceName: '松窗书房',
  bookUrl: 'https://turn.example/book/1',
);

/// 每章 30 段的长正文：手机分页下多页，章内可连续翻页。
String _longChapter(int chapter) => List.generate(
  30,
  (index) =>
      '第${index + 1}段（第${chapter + 1}章）：潮声一层层推上岸，把旧木牌打得发亮，'
      '守夜人提着灯走上石阶，听见远处传来船笛，也听见灯塔下的刻痕在风里轻响。',
).join('\n');

final List<String> _contents = <String>[
  for (var i = 0; i < _chapters.length; i++) _longChapter(i),
];

class _TurnContent extends ReaderContentRepository {
  _TurnContent(InMemoryReaderStorage storage, AppServices services)
    : super(storage: storage, services: services);

  @override
  Future<BookSource?> findSource(String sourceUrl) async => _source;

  @override
  Future<String> sourceNameFor(String sourceUrl) async =>
      _source.bookSourceName;

  @override
  Future<BookInfo?> loadBookInfoFor(ContentBookRef ref) async => null;

  @override
  Future<List<ChapterInfo>> loadTocFor(ContentBookRef ref) async => _chapters;

  @override
  Future<ChapterText> loadChapterFor(ContentBookRef ref, int index) async {
    return ChapterText(
      title: _chapters[index].title,
      content: _contents[index],
      fromCache: true,
    );
  }
}

class _TurnController extends ReaderController {
  _TurnController(
    InMemoryReaderStorage storage,
    AppServices services,
    this._repository,
  ) : super(
        storage: storage,
        services: services,
        progressSaveDebounce: const Duration(milliseconds: 1),
      );

  final _TurnContent _repository;

  @override
  ReaderContentRepository get content => _repository;
}

Future<ReaderController> _pumpReader(
  WidgetTester tester, {
  ReaderPageTurnAnimation? animation,
  bool reduceMotion = false,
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
  if (animation != null) {
    await setup.updateSettings(
      setup.settings.copyWith(pageTurnAnimation: animation),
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

  final controller = _TurnController(
    storage,
    services,
    _TurnContent(storage, services),
  );
  addTearDown(controller.dispose);
  await controller.load();
  await tester.pumpWidget(
    MaterialApp(
      theme: buildModuTheme(),
      builder: reduceMotion
          ? (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: true),
              child: child!,
            )
          : null,
      home: ReaderPage(book: _book, controller: controller),
    ),
  );
  await tester.pumpAndSettle();
  return controller;
}

/// 当前这一屏排出来的分页内容（含真实文字布局，用来验证层数与否重新分页）。
Finder _spreadFinder() => find.byWidgetPredicate(
  (widget) =>
      widget.key is ValueKey<String> &&
      (widget.key! as ValueKey<String>).value.startsWith('paged-'),
);

/// 当前跨页的完整分页键（含看 layoutKey 哈希），用于判断是否重新分页。
String _spreadKey(WidgetTester tester) {
  final spread = tester.widget(_spreadFinder());
  return (spread.key! as ValueKey<String>).value;
}

/// 分页模式底栏的「第 x/y 页 · 第 a/b 章」标签文本。
String _pagedLabel(WidgetTester tester) {
  final matches = tester
      .widgetList<Text>(
        find.descendant(
          of: find.byType(ReaderPage),
          matching: find.byType(Text),
        ),
      )
      .map((text) => text.data ?? '')
      .where((value) => _pagedLabelPattern.hasMatch(value))
      .toList();
  expect(matches, isNotEmpty, reason: '分页模式底栏应显示「第 x/y 页 · 第 a/b 章」');
  return matches.first;
}

/// 返回 (当前页, 总页数, 当前章序号 0 起, 总章数)。
(int, int, int, int) _parsePagedLabel(String label) {
  final match = _pagedLabelPattern.firstMatch(label)!;
  return (
    int.parse(match.group(1)!),
    int.parse(match.group(2)!),
    int.parse(match.group(3)!) - 1,
    int.parse(match.group(4)!),
  );
}

/// 当前页排版出的最长一段正文前 14 字，作为「还是原来那段文字」的锚点。
String _pageProbe(WidgetTester tester) {
  final texts = tester
      .widgetList<Text>(
        find.descendant(of: _spreadFinder(), matching: find.byType(Text)),
      )
      .map((text) => text.data ?? '')
      .where((value) => value.length > 16)
      .toList();
  expect(texts, isNotEmpty, reason: '当前页应排出了正文文字');
  final longest = texts.reduce((a, b) => a.length >= b.length ? a : b);
  return longest.substring(0, 14);
}

/// 覆盖层前景（滑入的新页）当前滑动偏移。
double _foregroundDx(WidgetTester tester) {
  final slide = tester.widget<SlideTransition>(
    find.byKey(_foregroundKey),
  );
  return slide.position.value.dx;
}

Future<void> _pressKey(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pump();
}

void _expectRectClose(Rect actual, Rect expected, String reason) {
  expect(actual.top, closeTo(expected.top, 0.01), reason: '$reason（上沿）');
  expect(actual.left, closeTo(expected.left, 0.01), reason: '$reason（左沿）');
  expect(actual.right, closeTo(expected.right, 0.01), reason: '$reason（右沿）');
  expect(actual.bottom, closeTo(expected.bottom, 0.01), reason: '$reason（下沿）');
}

/// 打开「样式设置」面板，点一个动画选项，再关闭面板。
Future<void> _pickAnimation(
  WidgetTester tester,
  String label,
) async {
  await tester.tap(find.byTooltip('样式设置'));
  await tester.pumpAndSettle();
  await tester.ensureVisible(find.text(label));
  await tester.pumpAndSettle();
  await tester.tap(find.text(label));
  await tester.pumpAndSettle();
  // 选项列表滚动后关闭按钮可能滚出屏幕，点顶部遮罩关闭底部弹层。
  await tester.tapAt(const Offset(195, 8));
  await tester.pumpAndSettle();
  expect(find.text('翻页动画'), findsNothing, reason: '样式面板应已关闭');
}

void main() {
  test('默认翻页动画为覆盖（cover）', () {
    expect(ReaderSettings().pageTurnAnimation, ReaderPageTurnAnimation.cover);
    expect(
      ReaderSettings.moduDefaults.pageTurnAnimation,
      ReaderPageTurnAnimation.cover,
    );
  });

  testWidgets('cover：旧页位置不动、新页从右侧整页滑入，结束后只剩一层', (tester) async {
    await _pumpReader(tester);
    final before = _parsePagedLabel(_pagedLabel(tester));
    expect(before.$2, greaterThan(2), reason: '长章应超过两页以验证连续翻页');
    final rectBefore = tester.getRect(_spreadFinder());
    final probeBefore = _pageProbe(tester);

    await _pressKey(tester, LogicalKeyboardKey.arrowRight);
    expect(
      find.byKey(_foregroundKey),
      findsOneWidget,
      reason: 'cover 应创建滑入的新页层',
    );
    expect(
      find.byKey(_underlayKey),
      findsOneWidget,
      reason: '过渡中应保留一层旧页',
    );
    expect(
      _foregroundDx(tester),
      closeTo(1.0, 0.01),
      reason: 'cover 开始时新页位于右侧整页之外（Offset(1,0)）',
    );

    // 推进一段：新页向右滑入，旧页仍在原位且内容还是旧页。
    await tester.pump(const Duration(milliseconds: 60));
    final dxMid = _foregroundDx(tester);
    expect(dxMid, greaterThan(0.0), reason: '过渡中新页尚未到位');
    expect(dxMid, lessThan(1.0), reason: '过渡中新页已开始滑入');
    _expectRectClose(
      tester.getRect(find.byKey(_underlayKey)),
      rectBefore,
      '旧页位置不得随新页滑动',
    );
    expect(
      tester.getRect(
        find.descendant(
          of: find.byKey(_foregroundKey),
          matching: _spreadFinder(),
        ),
      ).left,
      greaterThan(rectBefore.left + 1),
      reason: '向前翻：新页从右侧滑入',
    );
    expect(
      find.descendant(
        of: find.byKey(_underlayKey),
        matching: find.byType(FadeTransition),
      ),
      findsNothing,
      reason: '旧页不参与淡变，只做原位底页',
    );
    expect(
      find.textContaining(probeBefore, findRichText: true),
      findsWidgets,
      reason: '旧页在覆盖期间仍保留原有内容',
    );

    await tester.pump(const Duration(milliseconds: 80));
    expect(
      _foregroundDx(tester),
      lessThan(dxMid),
      reason: 'cover 应持续推进到目标位置',
    );

    await tester.pumpAndSettle();
    expect(
      find.byKey(_underlayKey),
      findsNothing,
      reason: '覆盖结束后移除旧页',
    );
    expect(_spreadFinder(), findsOneWidget, reason: '结束后只剩当前这一层跨页');
    expect(_foregroundDx(tester), closeTo(0.0, 1e-6), reason: '新页停在原位');
    final after = _parsePagedLabel(_pagedLabel(tester));
    expect(after.$1, before.$1 + 1, reason: 'cover 翻页应前进一页');
    expect(after.$3, 0, reason: '章内翻页不换章');
    expect(
      find.byKey(_underlayKey),
      findsNothing,
      reason: '结束时只保留一层旧页的移除结果',
    );
  });

  testWidgets('cover：旧页不接受触摸与读屏焦点', (tester) async {
    await _pumpReader(tester);
    final before = _parsePagedLabel(_pagedLabel(tester));

    await _pressKey(tester, LogicalKeyboardKey.arrowRight);
    final underlay = find.byKey(_underlayKey);
    expect(underlay, findsOneWidget);
    expect(
      tester.widget<IgnorePointer>(underlay).ignoring,
      isTrue,
      reason: '旧页必须 IgnorePointer，不接受触摸',
    );
    final excluded = find.descendant(
      of: underlay,
      matching: find.byType(ExcludeSemantics),
    );
    expect(excluded, findsOneWidget, reason: '旧页必须 ExcludeSemantics，不进读屏');
    expect(
      tester.widget<ExcludeSemantics>(excluded).excluding,
      isTrue,
      reason: '旧页文字不得被读屏读到',
    );
    expect(
      find.descendant(of: underlay, matching: find.byType(ExcludeFocus)),
      findsOneWidget,
      reason: '旧页必须 ExcludeFocus，不接收焦点',
    );

    await tester.pumpAndSettle();
    expect(_parsePagedLabel(_pagedLabel(tester)).$1, before.$1 + 1);
  });

  testWidgets('cover：向后翻从左侧滑入', (tester) async {
    await _pumpReader(tester);
    // 先翻到第 2 页并等过渡结束，再向后翻回第 1 页。
    await _pressKey(tester, LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    final before = _parsePagedLabel(_pagedLabel(tester));
    expect(before.$1, 2);
    final rectBefore = tester.getRect(_spreadFinder());

    await _pressKey(tester, LogicalKeyboardKey.arrowLeft);
    expect(
      _foregroundDx(tester),
      closeTo(-1.0, 0.01),
      reason: '向后翻的新页从左侧整页之外起步（Offset(-1,0)）',
    );
    await tester.pump(const Duration(milliseconds: 60));
    final dxMid = _foregroundDx(tester);
    expect(dxMid, lessThan(0.0), reason: '向后翻从左侧滑入');
    expect(dxMid, greaterThan(-1.0), reason: '向后翻已开始滑入');
    _expectRectClose(
      tester.getRect(find.byKey(_underlayKey)),
      rectBefore,
      '向后翻时旧页位置同样不动',
    );
    expect(
      tester.getRect(
        find.descendant(
          of: find.byKey(_foregroundKey),
          matching: _spreadFinder(),
        ),
      ).left,
      lessThan(rectBefore.left - 1),
      reason: '向后翻：新页从左侧滑入',
    );

    await tester.pumpAndSettle();
    expect(find.byKey(_underlayKey), findsNothing);
    expect(_spreadFinder(), findsOneWidget);
    expect(_parsePagedLabel(_pagedLabel(tester)).$1, 1, reason: '翻回第 1 页');
  });

  testWidgets('cover：约 280ms 完成，覆盖中前缘有阴影，结束后收回', (tester) async {
    await _pumpReader(tester);
    await _pressKey(tester, LogicalKeyboardKey.arrowRight);

    Finder foregroundShadowed() => find.descendant(
      of: find.byKey(_foregroundKey),
      matching: find.byWidgetPredicate((widget) {
        if (widget is! DecoratedBox) return false;
        final decoration = widget.decoration;
        return decoration is BoxDecoration &&
            (decoration.boxShadow?.isNotEmpty ?? false);
      }),
    );
    expect(
      foregroundShadowed(),
      findsOneWidget,
      reason: '覆盖进行中，滑入的新页前缘应带一层阴影',
    );
    expect(
      find.ancestor(
        of: find.byKey(_foregroundKey),
        matching: find.byType(ClipRect),
      ),
      findsWidgets,
      reason: '滑入的新页应被 ClipRect 裁在跨页区域内',
    );

    // 约 280 ms 的过渡：270 ms 时尚未结束，再多一点应已完成并移除旧页。
    await tester.pump(const Duration(milliseconds: 270));
    expect(
      find.byKey(_underlayKey),
      findsOneWidget,
      reason: 'cover 过渡约 280ms：270ms 时旧页尚未移除',
    );
    await tester.pump(const Duration(milliseconds: 20));
    await tester.pump();
    expect(
      find.byKey(_underlayKey),
      findsNothing,
      reason: 'cover 应在约 280ms 内结束并移除旧页',
    );
    expect(
      foregroundShadowed(),
      findsNothing,
      reason: '过渡结束后前缘阴影收回，静止时不再有阴影',
    );
    expect(_foregroundDx(tester), closeTo(0.0, 1e-6));
  });

  testWidgets('cover：快速连翻先结束上一段过渡，始终最多保留一层旧页', (tester) async {
    await _pumpReader(tester);
    final before = _parsePagedLabel(_pagedLabel(tester));

    await _pressKey(tester, LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.byKey(_underlayKey), findsOneWidget);
    // 上一段过渡还没结束就再次翻页。
    await _pressKey(tester, LogicalKeyboardKey.arrowRight);

    expect(
      _parsePagedLabel(_pagedLabel(tester)).$1,
      before.$1 + 2,
      reason: '连翻两次应前进两页',
    );
    expect(
      find.byKey(_underlayKey),
      findsOneWidget,
      reason: '连翻时旧页仍只保留一层',
    );
    expect(find.byKey(_foregroundKey), findsOneWidget);
    expect(
      _spreadFinder(),
      findsNWidgets(2),
      reason: '连翻时树上只有旧页与新页两层跨页',
    );
    expect(
      _foregroundDx(tester),
      closeTo(1.0, 0.01),
      reason: '连翻重新从右侧整页外开始新的一段',
    );

    await tester.pumpAndSettle();
    expect(find.byKey(_underlayKey), findsNothing);
    expect(_spreadFinder(), findsOneWidget);
    expect(_foregroundDx(tester), closeTo(0.0, 1e-6));
  });

  testWidgets('cover：换章直切，不播覆盖动画', (tester) async {
    await _pumpReader(tester, animation: ReaderPageTurnAnimation.cover);
    final before = _parsePagedLabel(_pagedLabel(tester));
    expect(before.$3, 0);

    // 翻到章末再多次前进，直到进入下一章。
    var current = before;
    var guard = 0;
    while (current.$3 == 0 && guard < 40) {
      await _pressKey(tester, LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      current = _parsePagedLabel(_pagedLabel(tester));
      guard++;
    }
    expect(current.$3, 1, reason: '应已进入下一章');
    expect(current.$1, 1, reason: '换章后停在新章第 1 页');
    expect(
      find.byKey(_underlayKey),
      findsNothing,
      reason: '换章不播覆盖动画，不留旧页',
    );
    expect(_spreadFinder(), findsOneWidget);
  });

  testWidgets('cover：重排（排版签名变化）直切，不播覆盖动画', (tester) async {
    final controller = await _pumpReader(tester);

    // 触发入口：样式面板的字号步进。改字号会改分页签名 → 重排（不换章）。
    await tester.tap(find.byTooltip('样式设置'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byTooltip('增大字号'));
    await tester.pumpAndSettle();

    final chapterBefore = _parsePagedLabel(_pagedLabel(tester)).$3;
    final spreadKeyBefore = _spreadKey(tester);
    final fontSizeBefore = controller.settings.fontSize;

    await tester.tap(find.byTooltip('增大字号'));
    await tester.pump();

    expect(
      controller.settings.fontSize,
      greaterThan(fontSizeBefore),
      reason: '字号步进应写回控制器',
    );
    expect(
      _spreadKey(tester),
      isNot(spreadKeyBefore),
      reason: '改字号应换掉分页键（确实发生了重排）',
    );
    expect(
      find.byKey(_underlayKey),
      findsNothing,
      reason: '重排直切不得保留旧页底层',
    );
    expect(
      _foregroundDx(tester),
      closeTo(0.0, 1e-6),
      reason: '重排直切：新跨页直接到位，不从整页外滑入',
    );
    expect(
      _spreadFinder(),
      findsOneWidget,
      reason: '重排直切：树上只有重排后的这一层跨页',
    );
    expect(
      find.byKey(_foregroundKey),
      findsOneWidget,
      reason: '仍是 cover 形态，只是重排时不播过渡',
    );

    // 再推进一段，确认不会补播覆盖动画。
    await tester.pump(const Duration(milliseconds: 60));
    expect(
      find.byKey(_underlayKey),
      findsNothing,
      reason: '重排后不得补播覆盖动画',
    );
    expect(_foregroundDx(tester), closeTo(0.0, 1e-6));
    await tester.pumpAndSettle();

    // 关闭样式面板回到正文，确认重排结果与「不换章」。
    await tester.tapAt(const Offset(195, 8));
    await tester.pumpAndSettle();
    expect(find.text('翻页动画'), findsNothing, reason: '样式面板应已关闭');
    expect(
      _parsePagedLabel(_pagedLabel(tester)).$3,
      chapterBefore,
      reason: '这里是排版重排，不是换章',
    );
    expect(_spreadFinder(), findsOneWidget);
    expect(find.byKey(_underlayKey), findsNothing);
  });

  testWidgets('reduce motion：直切，不创建过渡层', (tester) async {
    await _pumpReader(tester, reduceMotion: true);
    final before = _parsePagedLabel(_pagedLabel(tester));

    await _pressKey(tester, LogicalKeyboardKey.arrowRight);
    expect(
      find.byKey(_foregroundKey),
      findsNothing,
      reason: '减少动效时不得创建覆盖过渡层',
    );
    expect(find.byKey(_underlayKey), findsNothing, reason: '减少动效不保留旧页');
    expect(
      find.byType(AnimatedSwitcher),
      findsNothing,
      reason: '减少动效时滑淡过渡层也不得创建',
    );
    expect(_spreadFinder(), findsOneWidget);
    expect(
      _parsePagedLabel(_pagedLabel(tester)).$1,
      before.$1 + 1,
      reason: '减少动效仍应翻页',
    );
  });

  testWidgets('none：直切，不创建过渡层', (tester) async {
    await _pumpReader(tester, animation: ReaderPageTurnAnimation.none);
    final before = _parsePagedLabel(_pagedLabel(tester));

    await _pressKey(tester, LogicalKeyboardKey.arrowRight);
    expect(find.byKey(_foregroundKey), findsNothing, reason: '无动画不创建覆盖层');
    expect(find.byKey(_underlayKey), findsNothing, reason: '无动画不保留旧页');
    expect(find.byType(AnimatedSwitcher), findsNothing, reason: '无动画不创建淡变层');
    expect(_spreadFinder(), findsOneWidget);
    expect(_parsePagedLabel(_pagedLabel(tester)).$1, before.$1 + 1);
  });

  testWidgets('slideFade：仍是 210ms 淡变 + 4.5% 短距离滑入', (tester) async {
    await _pumpReader(tester, animation: ReaderPageTurnAnimation.slideFade);
    final before = _parsePagedLabel(_pagedLabel(tester));

    await _pressKey(tester, LogicalKeyboardKey.arrowRight);
    expect(
      find.byType(AnimatedSwitcher),
      findsOneWidget,
      reason: 'slideFade 沿用 AnimatedSwitcher 过渡',
    );
    expect(find.byKey(_foregroundKey), findsNothing, reason: 'slideFade 不建覆盖层');
    expect(find.byKey(_underlayKey), findsNothing);

    final slides = tester.widgetList<SlideTransition>(
      find.descendant(
        of: find.byType(AnimatedSwitcher),
        matching: find.byType(SlideTransition),
      ),
    );
    expect(slides, isNotEmpty, reason: 'slideFade 应有短距离滑入');
    for (final slide in slides) {
      expect(
        slide.position.value.dx.abs(),
        lessThanOrEqualTo(0.045 + 1e-6),
        reason: 'slideFade 短距离滑入不超过 4.5%',
      );
    }
    expect(
      find.descendant(
        of: find.byType(AnimatedSwitcher),
        matching: find.byType(FadeTransition),
      ),
      findsWidgets,
      reason: 'slideFade 应有淡变',
    );
    final initialDx = slides
        .map((slide) => slide.position.value.dx)
        .reduce((a, b) => a.abs() >= b.abs() ? a : b);
    expect(initialDx, greaterThan(0.0), reason: '向前翻短距离滑入从右侧开始');

    await tester.pump(const Duration(milliseconds: 80));
    final after = tester
        .widgetList<SlideTransition>(
          find.descendant(
            of: find.byType(AnimatedSwitcher),
            matching: find.byType(SlideTransition),
          ),
        )
        .map((slide) => slide.position.value.dx.abs())
        .reduce((a, b) => a > b ? a : b);
    expect(after, lessThan(initialDx), reason: 'slideFade 应继续滑入到位');

    await tester.pumpAndSettle();
    expect(_spreadFinder(), findsOneWidget, reason: 'slideFade 结束后只剩一层跨页');
    expect(_parsePagedLabel(_pagedLabel(tester)).$1, before.$1 + 1);
  });

  testWidgets('切换翻页动画设置不重新分页：不改分页键、页码与内容', (tester) async {
    final controller = await _pumpReader(tester);
    final labelBefore = _pagedLabel(tester);
    final parsedBefore = _parsePagedLabel(labelBefore);
    final spreadKeyBefore = _spreadKey(tester);
    final probeBefore = _pageProbe(tester);

    // 覆盖 → 无动画：页码、分页键与正文位置都不应改变。
    await _pickAnimation(tester, '无动画');
    expect(
      controller.settings.pageTurnAnimation,
      ReaderPageTurnAnimation.none,
      reason: '设置应写回控制器',
    );
    expect(_pagedLabel(tester), labelBefore, reason: '切换动画设置不得改动页码');
    expect(
      _spreadKey(tester),
      spreadKeyBefore,
      reason: '切换动画设置不得改动分页键（不重新分页）',
    );
    expect(
      find.textContaining(probeBefore, findRichText: true),
      findsWidgets,
      reason: '切换动画设置后仍停在原页面文字上',
    );
    expect(_parsePagedLabel(_pagedLabel(tester)).$2, parsedBefore.$2);

    // 无动画 → 覆盖：同样不重分页。
    await _pickAnimation(tester, '覆盖');
    expect(
      controller.settings.pageTurnAnimation,
      ReaderPageTurnAnimation.cover,
    );
    expect(_pagedLabel(tester), labelBefore);
    expect(_spreadKey(tester), spreadKeyBefore);
    expect(find.textContaining(probeBefore, findRichText: true), findsWidgets);
  });

  testWidgets('cover：菜单与小进度不跟着新页滑动', (tester) async {
    await _pumpReader(tester);
    final topChrome = find.byKey(const ValueKey('reader-top-chrome'));
    final smallProgress = find.byKey(const ValueKey('reader-small-progress'));
    expect(topChrome, findsOneWidget, reason: '顶栏浮层存在');
    expect(smallProgress, findsOneWidget, reason: '底部小进度存在');
    final chromeBefore = tester.getRect(topChrome);
    final progressBefore = tester.getRect(smallProgress);

    await _pressKey(tester, LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.byKey(_foregroundKey), findsOneWidget, reason: '覆盖过渡进行中');
    _expectRectClose(
      tester.getRect(topChrome),
      chromeBefore,
      '菜单浮层不跟着新页滑动',
    );
    _expectRectClose(
      tester.getRect(smallProgress),
      progressBefore,
      '底部小进度不跟着新页滑动',
    );
    await tester.pumpAndSettle();
  });

  testWidgets('showPageMode:false（图文流）不显示翻页动画选项', (tester) async {
    var current = ReaderSettings();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildModuTheme(),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => SingleChildScrollView(
              child: ReaderStylePanel(
                settings: current,
                palette: current.palette,
                showPageMode: false,
                onChanged: (next) => setState(() => current = next),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('翻页方式'), findsNothing, reason: '图文流不提供翻页方式');
    expect(find.text('翻页动画'), findsNothing, reason: '图文流不提供翻页动画');
    expect(find.text('无动画'), findsNothing, reason: '图文流不显示动画三选项');
  });
}
