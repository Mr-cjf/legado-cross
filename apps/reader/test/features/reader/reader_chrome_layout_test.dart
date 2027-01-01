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

// 阅读页菜单与正文的分层回归：菜单可见时正文让出顶/底栏的真实高度（分页按避让后的
// 高度排版，底栏不再盖住正文末行），菜单隐藏时正文铺满整屏且阅读位置不丢。
// 正文由测试自带的超长章节给出，全程离线，不触网、不读写用户数据。

const Size _phoneSize = Size(390, 844);
const Size _desktopSize = Size(1280, 800);

const ValueKey<String> _topChromeKey = ValueKey('reader-top-chrome');
const ValueKey<String> _bottomDockKey = ValueKey('reader-bottom-dock');
const ValueKey<String> _contentRefreshKey = ValueKey('reader-content-refresh');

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

/// 当前这一屏排出来的分页内容（含真实文字布局，用来验证末行有没有被底栏裁掉）。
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

ScrollPosition _bodyScroll(WidgetTester tester) {
  final scrollable = find.descendant(
    of: find.byKey(_contentRefreshKey),
    matching: find.byType(Scrollable),
  );
  expect(scrollable, findsOneWidget, reason: '文字正文应只有一个滚动区');
  return tester.state<ScrollableState>(scrollable).position;
}

void main() {
  testWidgets('手机分页：菜单可见时正文让出底栏高度，隐藏菜单后铺满且不丢阅读位置', (tester) async {
    await _pumpReader(tester, size: _phoneSize);

    final initial = _parsePagedLabel(_pagedLabel(tester));
    expect(initial.$3, 0, reason: '应从第 1 章开始');
    expect(initial.$4, _chapters.length);
    expect(initial.$2, greaterThan(1), reason: '长章应超过一页以验证页内排版');

    // 菜单默认可见：正文让出顶栏与底栏的真实高度，底栏不再压在正文上。
    final bodyRect = _rect(tester, _contentRefreshKey);
    final topRect = _rect(tester, _topChromeKey);
    final dockRect = _rect(tester, _bottomDockKey);
    expect(
      bodyRect.top,
      greaterThanOrEqualTo(topRect.bottom),
      reason: '菜单可见时正文应让出顶栏高度',
    );
    expect(
      bodyRect.bottom,
      lessThanOrEqualTo(dockRect.top),
      reason: '菜单可见时正文不得进入底栏区域，否则末行会被底栏裁掉',
    );
    expect(
      dockRect.top,
      lessThan(_phoneSize.height),
      reason: '底栏应可见地停在视口内',
    );
    expect(
      dockRect.height,
      greaterThanOrEqualTo(87),
      reason: '手机底栏最小高度 87',
    );
    // 真正排出来的分页内容（含真实文字）也不越过底栏上沿。
    final spreadRect = tester.getRect(_spreadFinder());
    expect(
      spreadRect.bottom,
      lessThanOrEqualTo(dockRect.top),
      reason: '排出来的正文末行不得越过底栏上沿',
    );
    final probe = _pageProbe(tester);
    expect(find.textContaining(probe, findRichText: true), findsWidgets);

    // 点中间隐藏菜单：正文铺满整屏，底栏降为不可交互的透明覆盖层。
    await tester.tapAt(bodyRect.center);
    await tester.pumpAndSettle();
    final hiddenBody = _rect(tester, _contentRefreshKey);
    expect(
      hiddenBody.height,
      greaterThan(bodyRect.height),
      reason: '隐藏菜单后正文区域应变大（不再让位）',
    );
    expect(
      hiddenBody.bottom,
      greaterThan(dockRect.top),
      reason: '隐藏菜单后正文应铺满整屏，不再留占位空白',
    );
    expect(
      _ignoringIn(tester, _bottomDockKey),
      isTrue,
      reason: '隐藏后的底栏必须不可交互',
    );
    final hidden = _parsePagedLabel(_pagedLabel(tester));
    expect(hidden.$3, 0, reason: '隐藏菜单不得跳章');
    expect(
      hidden.$2,
      lessThanOrEqualTo(initial.$2),
      reason: '正文区域变大后每页应能容纳更多行，总页数不应变多',
    );
    expect(
      find.textContaining(probe, findRichText: true),
      findsWidgets,
      reason: '隐藏菜单后应仍停在原来的阅读位置，而不是回到章首',
    );

    // 再点中间恢复菜单：正文重新让位，阅读位置仍锚在原处。
    await tester.tapAt(hiddenBody.center);
    await tester.pumpAndSettle();
    final shownBody = _rect(tester, _contentRefreshKey);
    final shownDock = _rect(tester, _bottomDockKey);
    expect(
      shownBody.height,
      closeTo(bodyRect.height, 0.5),
      reason: '恢复菜单后正文区域回到让位后的高度',
    );
    expect(
      shownBody.bottom,
      lessThanOrEqualTo(shownDock.top),
      reason: '恢复菜单后正文仍不得进入底栏区域',
    );
    expect(
      _ignoringIn(tester, _bottomDockKey),
      isFalse,
      reason: '恢复后底栏应可交互',
    );
    final restored = _parsePagedLabel(_pagedLabel(tester));
    expect(restored.$3, 0, reason: '恢复菜单不得跳章');
    expect(
      restored.$1,
      initial.$1,
      reason: '菜单显隐往返后应回到原来的那一页（锚点留在原字符偏移）',
    );
    expect(find.textContaining(probe, findRichText: true), findsWidgets);
  });

  testWidgets('桌面滚动：滚到底时章末内容不越过底栏，切换菜单保持滚动位置', (tester) async {
    // 从最后一章开始：章末会渲染「已读到最后一章」提示，作为最后一块正文。
    await _pumpReader(tester, size: _desktopSize, chapterIndex: 2);

    final bodyRect = _rect(tester, _contentRefreshKey);
    final dockRect = _rect(tester, _bottomDockKey);
    expect(
      bodyRect.bottom,
      lessThanOrEqualTo(dockRect.top),
      reason: '菜单可见时滚动视口应让出底栏高度',
    );

    final position = _bodyScroll(tester);
    expect(position.maxScrollExtent, greaterThan(0), reason: '长章应可滚动');
    position.jumpTo(position.maxScrollExtent);
    await tester.pumpAndSettle();

    final footer = find.textContaining('已读到最后一章');
    expect(footer, findsOneWidget, reason: '最后一章章末应有读完了提示');
    expect(
      tester.getRect(footer).bottom,
      lessThanOrEqualTo(_rect(tester, _bottomDockKey).top),
      reason: '滚到底后最后一块正文不得被底栏遮住',
    );

    // 停在中段再切换菜单：字符偏移错位会立刻暴露成滚动跳变。
    _bodyScroll(tester).jumpTo(240);
    await tester.pumpAndSettle();
    final scrolled = _bodyScroll(tester).pixels;
    expect(scrolled, 240);

    final beforeToggle = _rect(tester, _contentRefreshKey);
    await tester.tapAt(beforeToggle.center);
    await tester.pumpAndSettle();
    final hiddenBody = _rect(tester, _contentRefreshKey);
    expect(
      hiddenBody.height,
      greaterThan(beforeToggle.height),
      reason: '隐藏菜单后滚动视口应铺满整屏',
    );
    expect(
      _bodyScroll(tester).pixels,
      closeTo(scrolled, 0.5),
      reason: '切换菜单不得让滚动正文跳回章首或错位',
    );
  });
}
