import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/data/reader_content_repository.dart';
import 'package:legado_cross/features/reader/data/reader_controller.dart';
import 'package:legado_cross/features/reader/data/reader_models.dart';
import 'package:legado_cross/features/reader/data/reader_settings.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/features/reader/presentation/reader_page.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:legado_cross/features/reader/presentation/reader_toc_panel.dart';
import 'package:material_ui/material_ui.dart';

// B3b 下拉刷新回归：目录面板与阅读页正文区都能下拉强制重拉（绕过缓存），
// 未提供刷新回调时目录面板不渲染刷新指示器。全程离线：目录与正文由测试替身
// 直接给出，不触网、不读取真实书源。

const Size _phoneSize = Size(390, 844);
const ValueKey<String> _tocRefreshKey = ValueKey('reader-toc-refresh');
const ValueKey<String> _contentRefreshKey = ValueKey('reader-content-refresh');
const ValueKey<String> _pagedScrollKey = ValueKey('reader-paged-scroll');

const _toc = <ChapterInfo>[
  ChapterInfo(title: '第一章 灯塔', url: 'chapter/1'),
  ChapterInfo(title: '第二章 退潮刻痕', url: 'chapter/2'),
  ChapterInfo(title: '第三章 雨灯', url: 'chapter/3'),
];

const _refreshSourceUrl = 'https://refresh.example';
const _refreshBookUrl = 'https://refresh.example/book/1';

final _refreshBook = BookshelfBook(
  id: BookshelfBook.networkId(_refreshSourceUrl, _refreshBookUrl),
  title: '刷新之书',
  author: '林舟',
  origin: BookOrigin.network,
  sourceUrl: _refreshSourceUrl,
  sourceName: '刷新书源',
  bookUrl: _refreshBookUrl,
);

void _usePhoneSurface(WidgetTester tester) {
  tester.view.physicalSize = _phoneSize;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
}

/// 从 [finder] 向下拉过刷新阈值：先等滚动物理回弹，再等指示器收尾。
Future<void> _pullToRefresh(WidgetTester tester, Finder finder) async {
  await tester.fling(finder, const Offset(0, 400), 1000);
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
  await tester.pump(const Duration(seconds: 1));
  await tester.pumpAndSettle();
}

Future<void> _pumpTocPanel(
  WidgetTester tester, {
  required List<ChapterInfo> toc,
  Future<void> Function()? onRefresh,
}) async {
  _usePhoneSurface(tester);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildModuTheme(),
      home: Scaffold(
        body: ReaderTocPanel(
          toc: toc,
          currentIndex: 0,
          palette: ReaderThemes.paper,
          bookTitle: '刷新之书',
          onSelect: (_) {},
          onRefresh: onRefresh,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('目录面板传入 onRefresh 时下拉触发刷新回调', (tester) async {
    var refreshes = 0;
    await _pumpTocPanel(
      tester,
      toc: _toc,
      onRefresh: () async {
        refreshes++;
      },
    );
    expect(find.byType(RefreshIndicator), findsOneWidget);
    expect(find.byKey(_tocRefreshKey), findsOneWidget);
    // 章节不足一屏也必须能拖动，否则下拉手势到不了指示器。
    expect(
      tester.widget<ListView>(find.byType(ListView)).physics,
      isA<AlwaysScrollableScrollPhysics>(),
    );

    await _pullToRefresh(tester, find.byKey(_tocRefreshKey));

    expect(refreshes, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('目录面板未传 onRefresh 时不渲染刷新指示器', (tester) async {
    await _pumpTocPanel(tester, toc: _toc);
    expect(find.byType(RefreshIndicator), findsNothing);
    expect(find.byKey(_tocRefreshKey), findsNothing);
    // 未开启下拉刷新时列表保持默认物理特性。
    expect(tester.widget<ListView>(find.byType(ListView)).physics, isNull);
  });

  testWidgets('目录为空时同样可以下拉刷新目录', (tester) async {
    var refreshes = 0;
    await _pumpTocPanel(
      tester,
      toc: const <ChapterInfo>[],
      onRefresh: () async {
        refreshes++;
      },
    );
    expect(find.byKey(_tocRefreshKey), findsOneWidget);
    expect(find.byType(SingleChildScrollView), findsOneWidget);

    await _pullToRefresh(tester, find.byKey(_tocRefreshKey));

    expect(refreshes, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('正文区下拉刷新先清本书缓存再重拉当前章', (tester) async {
    _usePhoneSurface(tester);
    final storage = InMemoryReaderStorage();
    final repository = _RefreshContent(storage);
    final controller = _RefreshController(storage, repository);
    addTearDown(controller.dispose);
    await controller.load();
    final book = _refreshBook;

    await tester.pumpWidget(
      MaterialApp(
        theme: buildModuTheme(),
        home: ReaderPage(book: book, controller: controller),
      ),
    );
    await tester.pumpAndSettle();

    final refresh = find.byKey(_contentRefreshKey);
    expect(refresh, findsOneWidget);
    expect(
      tester.widget<RefreshIndicator>(refresh).onRefresh,
      isA<Function>(),
    );
    // 手机宽度下为翻页模式：正文区由带 key 的滚动视图承接下拉手势。
    expect(find.byKey(_pagedScrollKey), findsOneWidget);
    expect(repository.events, <String>['toc', 'chapter:0']);

    await _pullToRefresh(tester, find.byKey(_pagedScrollKey));

    expect(repository.clearedBooks, <String>[book.id]);
    expect(repository.events, <String>[
      'toc',
      'chapter:0',
      'clear',
      'chapter:0',
    ]);
    expect(repository.chapterCalls, <int>[0, 0]);
    expect(tester.takeException(), isNull);
  });
}

/// 记录调用顺序的刷新用内容仓库：目录与正文均由测试给出，不触网。
class _RefreshContent extends ReaderContentRepository {
  _RefreshContent(ReaderStorage storage) : super(storage: storage);

  /// 按发生顺序记录目录加载、清缓存与章节加载。
  final List<String> events = <String>[];
  final List<int> chapterCalls = <int>[];
  final List<String> clearedBooks = <String>[];

  @override
  Future<({List<ChapterInfo> chapters, bool isComplete})> loadTocWithStatus(
    BookshelfBook book,
  ) async {
    events.add('toc');
    return (chapters: _toc, isComplete: true);
  }

  @override
  Future<ChapterText> loadChapter(BookshelfBook book, int index) async {
    events.add('chapter:$index');
    chapterCalls.add(index);
    return ChapterText(
      title: _toc[index].title,
      content: '第 ${index + 1} 章正文第一段。\n第 ${index + 1} 章正文第二段。',
      fromCache: false,
    );
  }

  @override
  Future<void> clearBookCache(String bookId) async {
    events.add('clear');
    clearedBooks.add(bookId);
    await super.clearBookCache(bookId);
  }
}

class _RefreshController extends ReaderController {
  _RefreshController(ReaderStorage storage, this._repository)
    : super(storage: storage);

  final _RefreshContent _repository;

  @override
  ReaderContentRepository get content => _repository;
}
