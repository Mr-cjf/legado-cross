import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/models/rules.dart';
import 'package:legado_cross/core/parser/parse_models.dart';
import 'package:legado_cross/core/services/app_services.dart';
import 'package:legado_cross/features/reader/data/reader_content_repository.dart';
import 'package:legado_cross/features/reader/data/reader_controller.dart';
import 'package:legado_cross/features/reader/data/reader_models.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/features/reader/presentation/pagination.dart';
import 'package:legado_cross/features/reader/presentation/reader_page.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:material_ui/material_ui.dart';

// 阅读页沉浸浮层的分层回归：文字阅读的正文始终占满同一块区域（只固定留出一行
// 小进度的高度），顶栏、底栏与小进度都是不参与布局的浮层。菜单显隐只改浮层的
// 透明度与位移，不改正文矩形、分页页高与页号、字符锚点与滚动偏移。
// 正文由测试自带的超长章节给出，全程离线，不触网、不读写用户数据。

const Size _phoneSize = Size(390, 844);
const Size _desktopSize = Size(1280, 800);

const ValueKey<String> _topChromeKey = ValueKey('reader-top-chrome');
const ValueKey<String> _bottomDockKey = ValueKey('reader-bottom-dock');
/// 正文区容器 key（原 `reader-content-refresh`；下拉刷新已移除，改为顶栏刷新按钮）。
const ValueKey<String> _contentRefreshKey = ValueKey('reader-content-body');
const ValueKey<String> _smallProgressKey = ValueKey('reader-small-progress');
const ValueKey<String> _smallProgressTitleKey = ValueKey(
  'reader-small-progress-title',
);
const ValueKey<String> _smallProgressLabelKey = ValueKey(
  'reader-small-progress-label',
);

/// 菜单收起时的底部小进度行高度：正文在两种菜单状态下都留出这段页脚。
const double _smallProgressHeight = 36;

final RegExp _pagedLabelPattern = RegExp(
  r'^第 (\d+)/(\d+) 页 · 第 (\d+)/(\d+) 章$',
);

const _source = BookSource(
  bookSourceUrl: 'https://one.example',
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
  id: 'layout-clip-shelf-id',
  title: '雾港来信',
  author: '林舟',
  origin: BookOrigin.network,
  sourceUrl: 'https://one.example',
  sourceName: '松窗书房',
  bookUrl: 'https://one.example/book/1',
);

/// 每章 30 段的长正文：手机分页下多页，桌面滚动下远超一屏。
String _longChapter(int chapter) => List.generate(
  30,
  (index) =>
      '第${index + 1}段（第${chapter + 1}章）：潮声一层层推上岸，把旧木牌打得发亮，'
      '守夜人提着灯走上石阶，听见远处传来船笛，也听见灯塔下的刻痕在风里轻响。',
).join('\n');

final List<String> _contents = <String>[
  for (var i = 0; i < _chapters.length; i++) _longChapter(i),
];

class _LayoutContent extends ReaderContentRepository {
  _LayoutContent(InMemoryReaderStorage storage, AppServices services)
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

class _LayoutController extends ReaderController {
  _LayoutController(
    InMemoryReaderStorage storage,
    AppServices services,
    this._repository,
  ) : super(
        storage: storage,
        services: services,
        progressSaveDebounce: const Duration(milliseconds: 1),
      );

  final _LayoutContent _repository;

  @override
  ReaderContentRepository get content => _repository;
}

Future<ReaderController> _pumpReader(
  WidgetTester tester, {
  required Size size,
  int chapterIndex = 0,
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
  expect(await setup.addBook(_book), isTrue);
  await setup.saveProgress(
    ReadingProgress(
      bookId: _book.id,
      chapterIndex: chapterIndex,
      charOffset: 0,
      chapterLength: 0,
      chapterCount: _chapters.length,
      updatedAt: DateTime(2026, 1, 1, 12),
    ),
    immediate: true,
  );
  await setup.flush();
  setup.dispose();

  final controller = _LayoutController(
    storage,
    services,
    _LayoutContent(storage, services),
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

Rect _rect(WidgetTester tester, Key key) => tester.getRect(find.byKey(key));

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

/// 当前这一屏排出来的分页内容（含真实文字布局，用来验证是否被重新分页）。
Finder _spreadFinder() => find.byWidgetPredicate(
  (widget) =>
      widget.key is ValueKey<String> &&
      (widget.key! as ValueKey<String>).value.startsWith('paged-'),
);

/// 取当前页最长的一段正文前 14 字，作为「还在原来那段文字上」的锚点探针。
String _pageProbe(WidgetTester tester) {
  final texts = tester
      .widgetList<Text>(
        find.descendant(of: _spreadFinder(), matching: find.byType(Text)),
      )
      .map((text) => text.data ?? '')
      .where((value) => value.length > 16)
      .toList();
  expect(texts, isNotEmpty, reason: '当前页应排出了正文文字');
  final longest = texts.reduce(
    (a, b) => a.length >= b.length ? a : b,
  );
  return longest.substring(0, 14);
}

bool _ignoringIn(WidgetTester tester, Key key) {
  return tester
      .widget<IgnorePointer>(
        find
            .descendant(
              of: find.byKey(key),
              matching: find.byType(IgnorePointer),
            )
            .first,
      )
      .ignoring;
}

double _opacityIn(WidgetTester tester, Key key) {
  return tester
      .widget<AnimatedOpacity>(
        find
            .descendant(
              of: find.byKey(key),
              matching: find.byType(AnimatedOpacity),
            )
            .first,
      )
      .opacity;
}

void _expectRectClose(Rect actual, Rect expected, String reason) {
  expect(actual.top, closeTo(expected.top, 0.01), reason: '$reason（上沿）');
  expect(actual.left, closeTo(expected.left, 0.01), reason: '$reason（左沿）');
  expect(actual.right, closeTo(expected.right, 0.01), reason: '$reason（右沿）');
  expect(actual.bottom, closeTo(expected.bottom, 0.01), reason: '$reason（下沿）');
}

ScrollPosition _bodyScroll(WidgetTester tester) {
  final scrollable = find.descendant(
    of: find.byKey(_contentRefreshKey),
    matching: find.byType(Scrollable),
  );
  expect(scrollable, findsOneWidget, reason: '文字正文应只有一个滚动区');
  return tester.state<ScrollableState>(scrollable).position;
}

void main() {
  testWidgets('手机分页：菜单显隐不改正文矩形与页码，小进度交替显示', (tester) async {
    await _pumpReader(tester, size: _phoneSize);

    final initial = _parsePagedLabel(_pagedLabel(tester));
    expect(initial.$3, 0, reason: '应从第 1 章开始');
    expect(initial.$4, _chapters.length);
    expect(initial.$2, greaterThan(1), reason: '长章应超过一页以验证页内排版');

    // 菜单展开时顶/底栏是浮层：正文从屏幕顶端铺到固定页脚上沿，不被顶栏推开。
    final bodyRect = _rect(tester, _contentRefreshKey);
    expect(bodyRect.top, closeTo(0, 0.01), reason: '正文从视口顶端开始（顶栏浮在上面）');
    expect(
      bodyRect.bottom,
      closeTo(_phoneSize.height - _smallProgressHeight, 0.01),
      reason: '正文在两种菜单状态下都只让出固定的一行小进度高度',
    );
    expect(
      _rect(tester, _topChromeKey).top,
      closeTo(bodyRect.top, 0.01),
      reason: '顶栏贴在视口顶端，覆盖正文而不推开它',
    );
    expect(
      _rect(tester, _bottomDockKey).bottom,
      closeTo(_phoneSize.height, 0.01),
      reason: '底栏贴底浮在正文之上',
    );
    expect(
      _rect(tester, _bottomDockKey).height,
      greaterThanOrEqualTo(87),
      reason: '手机底栏最小高度 87（浮层化不改变底栏自身高度与触区）',
    );
    expect(_opacityIn(tester, _smallProgressKey), 0, reason: '菜单展开时小进度隐藏');
    final probe = _pageProbe(tester);
    expect(find.textContaining(probe, findRichText: true), findsWidgets);

    // 点中间收起菜单：正文矩形不变、页码与总页数不变（不重新分页），小进度淡入。
    await tester.tapAt(bodyRect.center);
    await tester.pumpAndSettle();
    final hiddenBody = _rect(tester, _contentRefreshKey);
    _expectRectClose(hiddenBody, bodyRect, '菜单显隐不得改变正文矩形');
    expect(_ignoringIn(tester, _bottomDockKey), isTrue, reason: '隐藏后的底栏必须不可交互');
    final hidden = _parsePagedLabel(_pagedLabel(tester));
    expect(hidden.$1, initial.$1, reason: '菜单显隐不得换页');
    expect(hidden.$2, initial.$2, reason: '正文区域不变，菜单显隐不得重新分页');
    expect(_opacityIn(tester, _smallProgressKey), 1, reason: '菜单收起后小进度淡入');
    expect(
      tester.widget<Text>(find.byKey(_smallProgressTitleKey)).data,
      _chapters[0].title,
      reason: '小进度左侧显示章节名',
    );
    expect(
      tester.widget<Text>(find.byKey(_smallProgressLabelKey)).data,
      matches(RegExp(r'^\d+/\d+ \d+\.\d+%$')),
      reason: '小进度右侧显示章内页码与全书百分比（如 6/6 99.9%）',
    );
    expect(
      _rect(tester, _smallProgressKey).bottom,
      closeTo(_phoneSize.height, 0.01),
      reason: '小进度贴底，正文末行不被它压住',
    );
    expect(
      find.textContaining(probe, findRichText: true),
      findsWidgets,
      reason: '隐藏菜单后应仍停在原来的阅读位置，而不是回到章首',
    );

    // 再点中间恢复菜单：正文矩形与页码仍不变，小进度隐藏。
    await tester.tapAt(hiddenBody.center);
    await tester.pumpAndSettle();
    _expectRectClose(
      _rect(tester, _contentRefreshKey),
      bodyRect,
      '恢复菜单后正文矩形不变',
    );
    expect(_ignoringIn(tester, _bottomDockKey), isFalse, reason: '恢复后底栏应可交互');
    final restored = _parsePagedLabel(_pagedLabel(tester));
    expect(restored.$1, initial.$1, reason: '菜单显隐往返后应仍在原来的那一页');
    expect(restored.$2, initial.$2, reason: '菜单显隐往返后总页数不变');
    expect(_opacityIn(tester, _smallProgressKey), 0, reason: '恢复菜单后小进度隐藏');
    expect(find.textContaining(probe, findRichText: true), findsWidgets);
  });

  testWidgets('桌面滚动：切换菜单不改正文矩形与滚动位置，小进度显示章名与百分比', (tester) async {
    // 从最后一章开始：章末会渲染「已读到最后一章」提示，作为最后一块正文。
    await _pumpReader(tester, size: _desktopSize, chapterIndex: 2);

    final bodyRect = _rect(tester, _contentRefreshKey);
    expect(
      bodyRect.bottom,
      closeTo(_desktopSize.height - _smallProgressHeight, 0.01),
      reason: '滚动视口也只让出固定的一行小进度高度',
    );
    final position = _bodyScroll(tester);
    expect(position.maxScrollExtent, greaterThan(0), reason: '长章应可滚动');
    final footer = find.textContaining('已读到最后一章');
    expect(footer, findsOneWidget, reason: '最后一章章末应有读完了提示');

    // 停在中段再切换菜单：字符偏移错位会立刻暴露成滚动跳变。
    position.jumpTo(240);
    await tester.pumpAndSettle();
    final scrolled = _bodyScroll(tester).pixels;
    expect(scrolled, 240);
    expect(_opacityIn(tester, _smallProgressKey), 0, reason: '菜单展开时小进度隐藏');

    await tester.tapAt(bodyRect.center);
    await tester.pumpAndSettle();
    _expectRectClose(
      _rect(tester, _contentRefreshKey),
      bodyRect,
      '切换菜单不得改变滚动视口的矩形',
    );
    expect(
      _bodyScroll(tester).pixels,
      closeTo(scrolled, 0.5),
      reason: '切换菜单不得让滚动正文跳回章首或错位',
    );
    expect(
      tester.widget<Text>(find.byKey(_smallProgressTitleKey)).data,
      _chapters[2].title,
      reason: '滚动模式小进度左侧显示章节名',
    );
    expect(
      tester.widget<Text>(find.byKey(_smallProgressLabelKey)).data,
      matches(RegExp(r'^\d+\.\d+%$')),
      reason: '滚动模式小进度只显示全书百分比，不显示页号',
    );
    expect(_opacityIn(tester, _smallProgressKey), 1, reason: '菜单收起后小进度淡入');
  });

  testWidgets('手机分页：渲染样式与分页测量一致，末行不被页底裁切', (tester) async {
    await _pumpReader(tester, size: _phoneSize);

    // 页高 = 正文区高度（屏高 − 36 小进度）− 页内上下各 8 的留白，分页与渲染共用。
    final spreadRect = tester.getRect(_spreadFinder());
    expect(
      spreadRect.height,
      closeTo(_phoneSize.height - _smallProgressHeight - 16, 0.01),
      reason: '页高必须等于传给分页的 maxHeight',
    );

    final measured = readerBodyTextStyle(kModuReaderDefaults);
    // 期望值独立写死（半个字号），不引用被测函数做阈值：否则安全余量函数一旦被
    // 改回 0，断言阈值跟着变松，这条回归测试就失去鉴别力。
    final expectedBottomSafety = measured.fontSize! * 0.5;
    expect(
      readerPageBottomSafety(kModuReaderDefaults),
      expectedBottomSafety,
      reason: '页底安全余量应为半个字号',
    );
    final bodyTexts = find.descendant(
      of: _spreadFinder(),
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is Text &&
            widget.style != null &&
            widget.style!.fontSize == measured.fontSize,
      ),
    );
    expect(bodyTexts, findsWidgets, reason: '当前页应排出正文块');

    for (final element in bodyTexts.evaluate()) {
      final text = element.widget as Text;
      // Text 渲染时会合并 DefaultTextStyle（应用主题是 PingFang SC）：合并后的
      // 有效样式必须与分页测量用的样式一致，否则字族/行高换掉，页内会多出一行
      // 而把末行裁掉。
      final effective = DefaultTextStyle.of(element).style.merge(text.style);
      expect(
        effective.fontFamily,
        measured.fontFamily,
        reason: '有效字族必须与分页测量一致（不能落回应用主题字族）',
      );
      expect(effective.fontFamilyFallback, measured.fontFamilyFallback);
      expect(effective.fontSize, measured.fontSize);
      expect(effective.height, measured.height);
      expect(effective.letterSpacing, measured.letterSpacing);
      expect(effective.fontWeight, measured.fontWeight);
      expect(effective.textBaseline, measured.textBaseline);
      expect(effective.leadingDistribution, measured.leadingDistribution);

      final rect = tester.getRect(
        find.byElementPredicate((candidate) => candidate == element),
      );
      expect(
        rect.bottom,
        lessThanOrEqualTo(spreadRect.bottom - expectedBottomSafety + 0.01),
        reason: '末行下缘必须留在页底安全余量之上（不被页底裁切）',
      );
    }
    expect(tester.takeException(), isNull, reason: '分页渲染不应有溢出等异常');

    // 模型层：分页器算出的每页内容高度都要让出同一份页底安全余量，且真实页框
    // maxHeight 不扣余量（渲染复用页框高度）。
    final pagination = paginateChapter(
      title: _chapters[0].title,
      paragraphs: _contents[0].split('\n'),
      settings: kModuReaderDefaults,
      maxWidth: spreadRect.width,
      maxHeight: spreadRect.height,
      showTitle: true,
    );
    expect(
      pagination.maxHeight,
      spreadRect.height,
      reason: '分页 maxHeight 应等于渲染页框高度',
    );
    expect(pagination.pages.length, greaterThan(1), reason: '长正文应排出多页');

    double pageContentHeight(PageSlice slice) {
      var height = 0.0;
      for (var i = 0; i < slice.blocks.length; i++) {
        final block = slice.blocks[i];
        final top = i > 0 && !block.isTitle && block.isParagraphStart
            ? kModuReaderDefaults.paragraphGapPixels()
            : 0.0;
        final bottom = block.isTitle
            ? readerTitleGap(kModuReaderDefaults)
            : 0.0;
        height += top + block.height + bottom;
      }
      return height;
    }

    final pageHeights = pagination.pages.map(pageContentHeight).toList();
    for (final height in pageHeights) {
      expect(
        height,
        lessThanOrEqualTo(pagination.maxHeight - expectedBottomSafety + 0.01),
        reason: '每页内容高度必须让出页底安全余量，否则末行下缘会被页底裁掉',
      );
    }

    // 页高扫描：页框高度连续变化时，总有些页高卡在「再多放一行/一段就超」的
    // 边界上。若分页的可放高度漏扣了安全余量，这里必然出现越界的页；只测一个
    // 页高会因贪心留白恰好绕开边界，失去鉴别力。
    var scannedPages = 0;
    for (var maxHeight = 360.0; maxHeight <= 600.0; maxHeight += 4.0) {
      final scanned = paginateChapter(
        title: _chapters[0].title,
        paragraphs: _contents[0].split('\n').take(6).toList(),
        settings: kModuReaderDefaults,
        maxWidth: spreadRect.width,
        maxHeight: maxHeight,
        showTitle: true,
      );
      scannedPages += scanned.pages.length;
      for (final page in scanned.pages) {
        expect(
          pageContentHeight(page),
          lessThanOrEqualTo(maxHeight - expectedBottomSafety + 0.01),
          reason: '页高 $maxHeight 下每页内容高度必须让出页底安全余量',
        );
      }
    }
    expect(scannedPages, greaterThan(100), reason: '扫描应覆盖足够多的分页样本');
  });
}
