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
import 'package:legado_cross/features/reader/data/source_import_service.dart';
import 'package:legado_cross/features/reader/presentation/reader_shell.dart';
import 'package:material_ui/material_ui.dart';

// CASE-SOURCE-SWITCH-PRESERVE：真实 ReaderApp/ReaderShell + 实际 ReaderPage，
// 走已在架入口（非搜书试读、非图库、非导入链路）验证阅读器内换源后的保留语义。

const _savedId = 'mist-harbor-shelf-id';
const _savedOffset = 43;
final RegExp _pagedLabelPattern = RegExp(
  r'^第 (\d+)/(\d+) 页 · 第 (\d+)/(\d+) 章$',
);

const _first = SearchBook(
  name: '雾港来信',
  author: '林舟',
  bookUrl: 'https://one.example/book/1',
  origin: 'https://one.example',
  originName: '松窗书房',
);
const _second = SearchBook(
  name: '雾港来信',
  author: '林舟',
  bookUrl: 'https://two.example/novel/23',
  origin: 'https://two.example',
  originName: '白鹭书屋',
);

const _firstSource = BookSource(
  bookSourceUrl: 'https://one.example',
  bookSourceName: '松窗书房',
  searchUrl: '/search?q={{key}}',
  ruleSearch: BookListRule(bookList: 'books'),
);
const _secondSource = BookSource(
  bookSourceUrl: 'https://two.example',
  bookSourceName: '白鹭书屋',
  searchUrl: '/search?q={{key}}',
  ruleSearch: BookListRule(bookList: 'books'),
);

const _firstChapters = [
  ChapterInfo(title: '第一章 灯塔', url: 'chapter/1'),
  ChapterInfo(title: '第二章 退潮刻痕', url: 'chapter/2'),
  ChapterInfo(title: '第三章 雨灯', url: 'chapter/3'),
];
const _secondChapters = [
  ChapterInfo(title: '第一章 远岸', url: 'chapter/1'),
  ChapterInfo(title: '第二章 白鹭归巢', url: 'chapter/2'),
  ChapterInfo(title: '第三章 长夜灯', url: 'chapter/3'),
];

const _firstOpening = '松窗书房正文';
const _secondOpening = '白鹭书屋正文';

/// 长章节填充段：让第 2 章在手机视口下超过一屏，
/// 滚动模式恢复时才不会走「整章不足一屏视为已读完整章」的分支，字符偏移才能被断言保留。
String _fillerParagraphs(int count) => List.generate(
  count,
  (index) =>
      '第${index + 7}段：潮声退去后石阶上留着一层亮，守夜人把灯举高，照见远处归航的桅影。',
).join('\n');

final _firstContents = <String>[
  '$_firstOpening：开篇的灯塔在雾里明明灭灭，守夜人提着灯走上石阶。\n'
      '第二段：潮声一层层推上岸，把旧木牌打得发亮。\n'
      '第三段：她在门口停下，听见远处传来船笛。',
  '$_firstOpening：潮水退去后，灯塔下的刻痕显出一行小字。\n'
      '第二段：字迹沿着防波堤延伸，一直没入雾里。\n'
      '第三段：她记下了退潮的时刻，又回头望了一眼灯塔。\n'
      '第四段：风从海面吹来，带着咸味和远处的钟声。\n'
      '第五段：她把纸条折好，放回外套的内袋。\n'
      '第六段：夜色渐深，港口的灯一盏接一盏亮起。\n'
      '${_fillerParagraphs(30)}',
  '$_firstOpening：雨夜里，油灯的光在窗上晃成一小团暖黄。\n'
      '第二段：她合上日志，听见屋檐滴水的声音。',
];
final _secondContents = <String>[
  '$_secondOpening：清晨的渡船离岸，甲板上堆着几只旧木箱。\n'
      '第二段：远岸的灯塔在薄雾里只剩一个影子。',
  '$_secondOpening：清晨的潮沟里浮着一层薄雾，白鹭贴着水面飞过。\n'
      '第二段：守灯人把梯子靠在塔身上，慢慢向上攀。\n'
      '第三段：他检查了灯芯和透镜，确认每颗螺丝都紧着。\n'
      '第四段：远处的渔船拉响了汽笛，惊起一片水鸟。\n'
      '第五段：他在日志上写下日期，又添了一句今天的风向。\n'
      '第六段：黄昏时分，灯塔的光束扫过整个港湾。\n'
      '${_fillerParagraphs(30)}',
  '$_secondOpening：长夜将尽，灯室里的铜件泛着微光。\n'
      '第二段：他把最后一罐灯油放回木架。',
];

/// 换源前后同排版的长章节：每段都以同长度的来源开头，保证分页页界一致。
String _longPagedChapter(String opening, int chapter) => List.generate(
  28,
  (index) =>
      '$opening·第${index + 1}段：灯塔下的刻痕显出一行小字，潮声一层层推上岸，'
      '旧木牌被打得发亮。守夜人提着灯走上石阶，听见远处传来船笛。',
).join('\n');

final List<String> _firstPagedContents = [
  for (var i = 0; i < _firstChapters.length; i++)
    _longPagedChapter(_firstOpening, i),
];
final List<String> _secondPagedContents = [
  for (var i = 0; i < _secondChapters.length; i++)
    _longPagedChapter(_secondOpening, i),
];

BookshelfBook _saved(SearchBook entry) => BookshelfBook(
  id: _savedId,
  title: entry.name,
  author: entry.author,
  origin: BookOrigin.network,
  sourceUrl: entry.origin,
  sourceName: entry.originName,
  bookUrl: entry.bookUrl,
);

class _ShellContent extends ReaderContentRepository {
  _ShellContent(
    InMemoryReaderStorage storage,
    AppServices services, {
    Map<String, List<String>>? contents,
  }) : _contents =
           contents ??
           {
             'https://one.example': _firstContents,
             'https://two.example': _secondContents,
           },
       super(storage: storage, services: services);

  final Map<String, List<String>> _contents;
  final tocRequests = <String>[];
  final chapterRequests = <(String, int)>[];

  @override
  Future<BookSource?> findSource(String sourceUrl) async =>
      switch (sourceUrl.trim()) {
        'https://one.example' => _firstSource,
        'https://two.example' => _secondSource,
        _ => null,
      };

  @override
  Future<String> sourceNameFor(String sourceUrl) async =>
      (await findSource(sourceUrl))?.bookSourceName.trim() ?? '';

  @override
  Future<BookInfo?> loadBookInfoFor(ContentBookRef ref) async => null;

  @override
  Future<List<ChapterInfo>> loadTocFor(ContentBookRef ref, {String origin = 'user'}) async {
    final source = ref.sourceUrl.trim();
    tocRequests.add(source);
    return switch (source) {
      'https://one.example' => _firstChapters,
      'https://two.example' => _secondChapters,
      _ => throw ReaderLoadException('未知来源：$source', canRetry: false),
    };
  }

  @override
  Future<ChapterText> loadChapterFor(ContentBookRef ref, int index) async {
    final source = ref.sourceUrl.trim();
    chapterRequests.add((source, index));
    final chapters = switch (source) {
      'https://one.example' => _firstChapters,
      'https://two.example' => _secondChapters,
      _ => throw ReaderLoadException('未知来源：$source', canRetry: false),
    };
    final contents = _contents[source];
    if (contents == null || index < 0 || index >= chapters.length) {
      throw ReaderLoadException('章节不存在：$index', canRetry: false);
    }
    return ChapterText(
      title: chapters[index].title,
      content: contents[index],
      fromCache: true,
    );
  }
}

class _ShellController extends ReaderController {
  _ShellController(
    InMemoryReaderStorage storage,
    AppServices services,
    this._repository,
  ) : super(
        storage: storage,
        services: services,
        progressSaveDebounce: const Duration(milliseconds: 1),
      );

  final _ShellContent _repository;

  @override
  ReaderContentRepository get content => _repository;
}

class _SourceSearchService extends SourceImportService {
  _SourceSearchService(super.services, this.respond);

  final Future<List<SearchBook>> Function(BookSource, String) respond;
  final requests = <(String, String)>[];

  @override
  Future<List<SearchBook>> search(BookSource source, String keyword) {
    requests.add((source.bookSourceUrl, keyword));
    return respond(source, keyword);
  }
}

Future<void> _tapText(WidgetTester tester, String label) async {
  final target = find.text(label);
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

String _pagedLabel(WidgetTester tester) {
  final matches = tester
      .widgetList<Text>(find.byType(Text))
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

/// 预置一本已在架的书：第 2 章进度 + 第 2 章书签，模拟「上次读到一半并加了书签」。
Future<InMemoryReaderStorage> _seedShelf(AppServices services) async {
  final storage = InMemoryReaderStorage();
  final setup = ReaderController(
    storage: storage,
    services: services,
    progressSaveDebounce: const Duration(milliseconds: 1),
  );
  await setup.load();
  // 滚动模式以字符偏移记录阅读位置；分页模式会把偏移归一到页首，无法断言字符偏移级保留。
  await setup.updateSettings(
    setup.settings.copyWith(pageMode: ReaderPageMode.scroll),
  );
  final saved = _saved(_first);
  expect(await setup.addBook(saved), isTrue);
  await setup.saveProgress(
    ReadingProgress(
      bookId: saved.id,
      chapterIndex: 1,
      charOffset: _savedOffset,
      chapterLength: 100,
      chapterCount: _firstChapters.length,
      updatedAt: DateTime(2025, 1, 1, 12),
    ),
    immediate: true,
  );
  expect(await setup.toggleBookmark(saved.id, 1), isTrue);
  await setup.flush();
  setup.dispose();
  return storage;
}

/// 预置一本已在架的书：保持默认分页模式，从第 2 章第 1 页开始。
Future<InMemoryReaderStorage> _seedShelfPaged(AppServices services) async {
  final storage = InMemoryReaderStorage();
  final setup = ReaderController(
    storage: storage,
    services: services,
    progressSaveDebounce: const Duration(milliseconds: 1),
  );
  await setup.load();
  final saved = _saved(_first);
  expect(await setup.addBook(saved), isTrue);
  await setup.saveProgress(
    ReadingProgress(
      bookId: saved.id,
      chapterIndex: 1,
      charOffset: 0,
      chapterLength: 0,
      chapterCount: _firstChapters.length,
      updatedAt: DateTime(2025, 1, 1, 12),
    ),
    immediate: true,
  );
  await setup.flush();
  setup.dispose();
  return storage;
}

Future<(_ShellController, _ShellContent)> _pumpShelfSwitchFlow(
  WidgetTester tester, {
  Future<InMemoryReaderStorage> Function(AppServices services)? seed,
  Map<String, List<String>>? contents,
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  final services = createDefaultAppServices(
    initialSources: const [_firstSource, _secondSource],
  );
  final storage = await (seed ?? _seedShelf)(services);
  final repository = _ShellContent(storage, services, contents: contents);
  final controller = _ShellController(storage, services, repository);
  addTearDown(controller.dispose);

  final searchService = _SourceSearchService(services, (source, keyword) async {
    if (source.bookSourceUrl == _secondSource.bookSourceUrl) {
      return const [_second];
    }
    return const <SearchBook>[];
  });
  await tester.pumpWidget(
    ReaderApp(controller: controller, importService: searchService),
  );
  await tester.pumpAndSettle();
  return (controller, repository);
}

void main() {
  testWidgets('壳层在架换源：阅读器内换源后正文更新，章节、书签与单本条目保留', (tester) async {
    final (controller, repository) = await _pumpShelfSwitchFlow(tester);

    // 1. 启动后壳层恢复到上次阅读的在架书：第 2 章正文来自松窗书房，第 2 章已加书签。
    expect(
      find.byTooltip('返回书架'),
      findsOneWidget,
      reason: '启动后应恢复到上次阅读的在架书阅读页',
    );
    expect(
      find.textContaining(_firstOpening, findRichText: true),
      findsWidgets,
    );
    expect(find.textContaining('第 2/3 章'), findsWidgets);
    expect(find.byTooltip('移除本章书签'), findsOneWidget);

    // 2. 从书架入口重新打开这本已在架的书（不是搜书试读入口）。
    await tester.tap(find.byTooltip('返回书架'));
    await tester.pumpAndSettle();
    final shelfTitle = find.text(_first.name);
    expect(shelfTitle, findsWidgets, reason: '书架应显示这本已在架的书');
    await tester.tap(shelfTitle.first);
    await tester.pumpAndSettle();
    expect(find.byTooltip('目录'), findsOneWidget, reason: '点书架条目应进入阅读页');
    expect(
      find.textContaining(_firstOpening, findRichText: true),
      findsWidgets,
    );
    expect(find.byTooltip('移除本章书签'), findsOneWidget);
    expect(repository.tocRequests, contains(_first.origin));
    expect(repository.chapterRequests, contains((_first.origin, 1)));

    // 3. 阅读器内进入详情/换源，并选择另一条可读来源。
    final switchEntry = find.byTooltip('换源');
    expect(
      switchEntry,
      findsOneWidget,
      reason: '阅读器应由壳层接线提供换源入口（ReaderPage.onSwitchSource）',
    );
    await tester.tap(switchEntry);
    await tester.pumpAndSettle();
    if (find.text('选择书源').evaluate().isEmpty) {
      // 壳层若先进入详情而未自动打开选源面板，则在详情里点“换源”。
      expect(find.text('换源'), findsWidgets, reason: '阅读器换源入口应打开详情或选源面板');
      await _tapText(tester, '换源');
    }
    expect(find.text('选择书源'), findsOneWidget);
    expect(find.text('当前来源'), findsOneWidget);
    await _tapText(tester, _second.originName);

    // 4. 换源落在真实详情上：单本条目、真实来源，无重复“放入书架”按钮。
    final switched = controller.books.single;
    expect(switched.id, _savedId);
    expect(switched.sourceUrl, _second.origin);
    expect(switched.sourceName, _second.originName);
    expect(switched.bookUrl, _second.bookUrl);
    expect(repository.tocRequests.last, _second.origin);
    expect(find.text('白鹭书屋'), findsWidgets);
    expect(find.widgetWithText(OutlinedButton, '已在书架'), findsOneWidget);
    expect(find.text('继续阅读'), findsOneWidget);
    expect(find.text('放入书架'), findsNothing);

    // 5. 返回阅读：正文与目录来自新来源，仍在第 2 章，书签保留。
    await _tapText(tester, '继续阅读');
    expect(find.byTooltip('目录'), findsOneWidget, reason: '应返回阅读页');
    expect(
      find.textContaining(_secondOpening, findRichText: true),
      findsWidgets,
      reason: '换源后正文应来自白鹭书屋',
    );
    expect(
      find.textContaining(_firstOpening, findRichText: true),
      findsNothing,
      reason: '换源后不应残留旧来源正文',
    );
    expect(find.textContaining('第 2/3 章'), findsWidgets);
    expect(find.byTooltip('移除本章书签'), findsOneWidget);
    expect(find.byTooltip('添加本章书签'), findsNothing);
    expect(find.text('放入书架'), findsNothing);
    expect(repository.chapterRequests.last, (_second.origin, 1));
    expect(
      repository.chapterRequests.any((request) => request.$1 == _second.origin),
      isTrue,
    );

    final book = controller.books.single;
    expect(book.id, _savedId);
    expect(controller.books, hasLength(1));
    final progress = controller.progressFor(book);
    expect(progress, isNotNull);
    expect(progress!.chapterIndex, 1);
    expect(progress.charOffset, _savedOffset);
    expect(controller.bookmarksFor(_savedId), [1]);
  });

  testWidgets('默认分页模式：真实 UI 翻到非首页后换源、回书架并重开，仍停在同一章同一非首页', (tester) async {
    final (controller, repository) = await _pumpShelfSwitchFlow(
      tester,
      seed: _seedShelfPaged,
      contents: {
        'https://one.example': _firstPagedContents,
        'https://two.example': _secondPagedContents,
      },
    );
    final shelfBook = controller.books.single;

    // 1. 启动自动续读：默认分页模式从第 2 章第 1 页开始。
    expect(find.byTooltip('返回书架'), findsOneWidget);
    expect(find.byTooltip('目录'), findsOneWidget);
    final initialLabel = _pagedLabel(tester);
    final (initialPage, totalPages, initialChapter, totalChapters) =
        _parsePagedLabel(initialLabel);
    expect(initialChapter, 1);
    expect(totalChapters, _firstChapters.length);
    expect(totalPages, greaterThan(3), reason: '长章节应跨多页，才能验证非首页');
    expect(initialPage, 1);
    expect(repository.chapterRequests.last, (_first.origin, 1));

    // 2. 用真实翻页操作（方向键）翻到非首页，并等待进度落盘。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 20));
    final beforeLabel = _pagedLabel(tester);
    final (beforePage, beforeTotal, beforeChapter, _) = _parsePagedLabel(
      beforeLabel,
    );
    expect(beforeChapter, 1, reason: '翻页不应离开第 2 章');
    expect(beforePage, greaterThan(1), reason: '应已翻到非首页');
    expect(beforeTotal, totalPages);
    expect(
      find.textContaining(_firstOpening, findRichText: true),
      findsWidgets,
    );
    final progressBefore = controller.progressFor(shelfBook)!;
    expect(progressBefore.chapterIndex, 1);
    expect(progressBefore.charOffset, greaterThan(0), reason: '非首页的页首偏移应 > 0');

    // 3. 阅读器内换源到白鹭书屋：同排版正文重新分页后应停在同一页。
    await tester.tap(find.byTooltip('换源'));
    await tester.pumpAndSettle();
    if (find.text('选择书源').evaluate().isEmpty) {
      expect(find.text('换源'), findsWidgets);
      await _tapText(tester, '换源');
    }
    expect(find.text('选择书源'), findsOneWidget);
    await _tapText(tester, _second.originName);
    expect(controller.books.single.id, _savedId);
    expect(controller.books.single.sourceUrl, _second.origin);
    expect(repository.tocRequests.last, _second.origin);

    await _tapText(tester, '继续阅读');
    expect(find.byTooltip('目录'), findsOneWidget, reason: '应返回阅读页');
    expect(_pagedLabel(tester), beforeLabel, reason: '换源后仍应停在同一非首页');
    expect(
      find.textContaining(_secondOpening, findRichText: true),
      findsWidgets,
      reason: '换源后正文应来自白鹭书屋',
    );
    expect(
      find.textContaining(_firstOpening, findRichText: true),
      findsNothing,
      reason: '换源后不应残留旧来源正文',
    );
    final afterSwitch = controller.progressFor(shelfBook)!;
    expect(afterSwitch.chapterIndex, 1);
    expect(afterSwitch.charOffset, progressBefore.charOffset);

    // 4. 退出阅读回书架，再从书架重开：进度未丢，仍在同一非首页。
    await tester.tap(find.byTooltip('返回书架'));
    await tester.pumpAndSettle();
    final shelfProgress = controller.progressFor(shelfBook)!;
    expect(shelfProgress.chapterIndex, 1);
    expect(shelfProgress.charOffset, progressBefore.charOffset);
    final shelfTitle = find.text(_first.name);
    expect(shelfTitle, findsWidgets, reason: '书架应显示这本已在架的书');
    await tester.tap(shelfTitle.first);
    await tester.pumpAndSettle();
    expect(_pagedLabel(tester), beforeLabel, reason: '重开后仍应停在同一非首页');
    expect(
      find.textContaining(_secondOpening, findRichText: true),
      findsWidgets,
    );
    expect(
      find.textContaining(_firstOpening, findRichText: true),
      findsNothing,
    );
    final reopened = controller.progressFor(shelfBook)!;
    expect(reopened.chapterIndex, 1);
    expect(reopened.charOffset, progressBefore.charOffset);
    expect(controller.books.single.id, _savedId);
    expect(controller.books.single.sourceUrl, _second.origin);
  });
}
