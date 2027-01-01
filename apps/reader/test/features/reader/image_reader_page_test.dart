import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/parser/content_blocks.dart';
import 'package:legado_cross/core/parser/source_dispatch.dart'
    show bookSourceTypeImage;
import 'package:legado_cross/features/reader/data/reader_content_repository.dart';
import 'package:legado_cross/features/reader/data/reader_controller.dart';
import 'package:legado_cross/features/reader/data/reader_models.dart';
import 'package:legado_cross/features/reader/data/reader_settings.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/features/reader/presentation/image_reader_page.dart';
import 'package:legado_cross/features/reader/presentation/image_rotation_state.dart';
import 'package:legado_cross/features/reader/presentation/offline_comic_illustration.dart';
import 'package:legado_cross/features/reader/presentation/reader_page.dart';
import 'package:legado_cross/features/reader/presentation/reader_style_panel.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:legado_cross/features/reader/presentation/reader_toc_panel.dart';
import 'package:legado_cross/features/reader/presentation/region_status.dart';
import 'package:material_ui/material_ui.dart';

import '../../support/modu_fixtures.dart';

const _book = BookshelfBook(
  id: 'image-book',
  title: '海边画册',
  author: '林舟',
  origin: BookOrigin.network,
  sourceUrl: 'https://pictures.example',
  sourceName: '海图书房',
  bookUrl: 'https://pictures.example/book',
);

const _toc = [
  ChapterInfo(title: '海边', url: 'https://pictures.example/book/first'),
  ChapterInfo(title: '归航', url: 'https://pictures.example/book/second'),
];

const _firstImage = ContentBlock(
  type: ContentBlock.typeImage,
  src: 'data:image/png;base64,AA==',
  referer: 'https://pictures.example/',
  encoding: 'base64-data-url',
  alt: '海边的灯塔',
  note: '夜幕将落',
);

const _failedImage = ContentBlock(
  type: ContentBlock.typeImage,
  src: 'missing.png',
  alt: '远处的船',
  note: '测试回放中的失效地址',
  intendedError: true,
);

const _mixedChapter = ChapterText(
  title: '海边',
  content: '块存在时不重复呈现这段纯文本。',
  fromCache: true,
  blocks: [
    ContentBlock(type: ContentBlock.typeText, text: '旅行从这里开始。'),
    _firstImage,
    ContentBlock(type: ContentBlock.typeText, text: '潮水正在上涨。'),
    ContentBlock(type: ContentBlock.typeImage, alt: '丢失的图'),
    _failedImage,
  ],
);

const _nextChapter = ChapterText(
  title: '归航',
  content: '只有文字的图文卷。',
  fromCache: false,
);

Map<String, dynamic> _fixture04() {
  final file = moduFixtureFile('04-tuku-comic.json');
  return jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
}

List<Map<String, dynamic>> _fixture04Chapters(Map<String, dynamic> fixture) {
  final sample = fixture['offlineSample'] as Map<String, dynamic>;
  final detail = sample['detail'] as Map<String, dynamic>;
  return (detail['chapters'] as List<dynamic>).cast<Map<String, dynamic>>();
}

Map<String, dynamic> _fixture04Variant(
  Map<String, dynamic> fixture,
  String key,
) {
  final sample = fixture['offlineSample'] as Map<String, dynamic>;
  return (sample['variants'] as Map<String, dynamic>)[key]
      as Map<String, dynamic>;
}

List<ChapterInfo> _tocFromMaps(List<Map<String, dynamic>> raws) => [
  for (final raw in raws)
    ChapterInfo(
      title: raw['title'] as String,
      url: raw['chapterUrl'] as String,
    ),
];

ChapterText _chapterFromMap(Map<String, dynamic> raw) => ChapterText(
  title: raw['title'] as String,
  content: '',
  fromCache: true,
  blocks: parseContentBlocks(raw['blocks']),
);

BookshelfBook _offlineBook({
  String bookUrl = '/offline-sample/comic/tk-g02-1/',
}) => BookshelfBook(
  id: BookshelfBook.networkId('https://www.tuku.cc/', bookUrl),
  title: '和青梅竹马之间不会有恋爱喜剧',
  author: '青叶遥（演示）',
  origin: BookOrigin.network,
  sourceUrl: 'https://www.tuku.cc/',
  sourceName: '图库漫画',
  bookUrl: bookUrl,
);

_FixtureRepository _offlineRepository(
  Map<String, dynamic> fixture,
  List<Map<String, dynamic>> raws, {
  BookSource? source,
}) => _FixtureRepository(
  source: source ?? BookSource.fromJson(fixture),
  toc: _tocFromMaps(raws),
  onChapter: (index) async => _chapterFromMap(raws[index]),
);

class _CountingHttpOverrides extends HttpOverrides {
  int clients = 0;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    clients++;
    throw StateError('离线回放不应创建网络客户端');
  }
}

class _FixtureRepository extends ReaderContentRepository {
  _FixtureRepository({
    this.sourceType = bookSourceTypeImage,
    this.hasSource = true,
    this.source,
    this.toc,
    this.onToc,
    this.onChapter,
  }) : super(storage: InMemoryReaderStorage());

  final int sourceType;
  final bool hasSource;
  final BookSource? source;
  final List<ChapterInfo>? toc;
  final Future<List<ChapterInfo>> Function()? onToc;
  final Future<ChapterText> Function(int)? onChapter;

  @override
  Future<BookSource?> findSource(String sourceUrl) async {
    if (!hasSource) return null;
    return source ??
        BookSource(
          bookSourceUrl: sourceUrl,
          bookSourceName: '海图书房',
          bookSourceType: sourceType,
        );
  }

  @override
  Future<List<ChapterInfo>> loadToc(BookshelfBook book) async {
    if (onToc != null) return onToc!();
    return toc ?? _toc;
  }

  @override
  Future<ChapterText> loadChapter(BookshelfBook book, int index) async =>
      onChapter == null
      ? [_mixedChapter, _nextChapter][index]
      : await onChapter!(index);
}

class _FixtureController extends ReaderController {
  _FixtureController(this._content)
    : super(
        storage: InMemoryReaderStorage(),
        progressSaveDebounce: const Duration(milliseconds: 1),
      );

  final ReaderContentRepository _content;

  @override
  ReaderContentRepository get content => _content;
}

class _PendingImage extends ImageProvider<_PendingImage> {
  final result = Completer<ImageInfo>();

  @override
  Future<_PendingImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
    _PendingImage key,
    ImageDecoderCallback decode,
  ) => OneFrameImageStreamCompleter(key.result.future);

  void complete() {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawPaint(ui.Paint()..color = const Color(0xff275044));
    final picture = recorder.endRecording();
    result.complete(ImageInfo(image: picture.toImageSync(3, 4)));
    picture.dispose();
  }
}

_FixtureController _controller(_FixtureRepository repository) {
  final controller = _FixtureController(repository);
  addTearDown(controller.dispose);
  return controller;
}

Future<void> _pumpReader(
  WidgetTester tester,
  Widget reader, {
  Size size = const Size(390, 844),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildModuTheme(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: true),
        child: child!,
      ),
      home: reader,
    ),
  );
}

Finder _block(int index) => find.byKey(ValueKey('reader-block-$index'));

Finder get _selector =>
    find.byKey(const ValueKey('reader-image-chapter-selector'));

ScrollController _imageScroll(WidgetTester tester) => tester
    .widget<SingleChildScrollView>(
      find.byKey(const ValueKey('reader-image-scroll')),
    )
    .controller!;

void main() {
  testWidgets('图文流按块顺序排版、串行加载，单图失败后可重试', (tester) async {
    final semantics = tester.ensureSemantics();
    final controller = _controller(_FixtureRepository());
    final requested = <ContentBlock>[];
    final attempts = <_PendingImage>[];
    await _pumpReader(
      tester,
      ReaderPage(
        book: _book,
        controller: controller,
        imageLoader: (block) {
          requested.add(block);
          final attempt = _PendingImage();
          attempts.add(attempt);
          return attempt;
        },
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(ReaderImageFlow), findsOneWidget, reason: '图文混排章节按块显示');
    expect(find.textContaining(_mixedChapter.content), findsNothing);
    for (var index = 1; index < _mixedChapter.blocks.length; index++) {
      expect(
        tester.getTopLeft(_block(index)).dy,
        greaterThan(tester.getTopLeft(_block(index - 1)).dy),
      );
    }
    expect(find.text('加载数据中...'), findsOneWidget);
    expect(find.text('图片加载中…'), findsOneWidget);
    expect(find.text('缺少图片地址'), findsOneWidget);
    expect(requested, [_firstImage]);
    expect(requested.single.referer, 'https://pictures.example/');
    expect(requested.single.encoding, 'base64-data-url');

    final scroll = _imageScroll(tester);
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(requested, [_firstImage], reason: '滚到卷末仍等待首张请求结束');
    attempts.first.complete();
    await tester.pumpAndSettle();
    expect(requested, [_firstImage, _failedImage]);
    expect(requested.last.intendedError, isTrue);

    attempts.last.result.completeError(StateError('图片不可用'));
    await tester.pumpAndSettle();
    expect(find.text('图片加载失败'), findsOneWidget);
    expect(find.bySemanticsLabel('远处的船。测试回放中的失效地址，图片加载失败'), findsOneWidget);
    final retry = find.bySemanticsLabel('重试远处的船');
    expect(tester.getSize(retry).height, greaterThanOrEqualTo(44));
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(requested, [_firstImage, _failedImage, _failedImage]);
    attempts.last.complete();
    await tester.pumpAndSettle();
    expect(find.text('图片加载失败'), findsNothing);
    final missing = find.text('缺少图片地址');
    expect(missing, findsOneWidget);
    await Scrollable.ensureVisible(tester.element(missing), alignment: 0.5);
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('丢失的图，缺少图片地址'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('图片工具栏支持缩放、回到适合窗口和章间导航', (tester) async {
    final controller = _controller(_FixtureRepository());
    await _pumpReader(
      tester,
      ReaderPage(
        book: _book,
        controller: controller,
        imageLoader: (_) => _PendingImage()..complete(),
      ),
      size: const Size(844, 390),
    );
    await tester.pumpAndSettle();
    final size = tester.getSize(_block(1));
    final zoom = find.byTooltip('放大');
    expect(tester.getSize(zoom).width, greaterThanOrEqualTo(44));
    expect(tester.getSize(zoom).height, greaterThanOrEqualTo(44));
    await tester.tap(zoom);
    await tester.pumpAndSettle();
    expect(tester.getSize(_block(1)).height, greaterThan(size.height));
    await tester.tap(find.byTooltip('适合窗口'));
    await tester.pumpAndSettle();
    expect(tester.getSize(_block(1)), size);

    final image = tester.getTopLeft(_block(1)) + const Offset(140, 50);
    final finger1 = await tester.startGesture(image - const Offset(35, 0));
    final finger2 = await tester.startGesture(image + const Offset(35, 0));
    await finger1.moveBy(const Offset(-25, 0));
    await finger2.moveBy(const Offset(25, 0));
    await finger1.up();
    await finger2.up();
    await tester.pumpAndSettle();
    expect(tester.getSize(_block(1)).height, greaterThan(size.height));
    await tester.tap(find.byTooltip('适合窗口'));
    await tester.pumpAndSettle();

    final slider = tester.widget<Slider>(
      find.byKey(const ValueKey('reader-image-brightness')),
    );
    expect((slider.min, slider.max), (0.4, 1.0));
    final seek = find.byKey(const ValueKey('reader-image-progress'));
    expect(tester.getSize(seek).height, greaterThanOrEqualTo(44));
    await tester.tapAt(tester.getCenter(seek));
    await tester.pumpAndSettle();
    expect(_imageScroll(tester).offset, greaterThan(0));
    _imageScroll(tester).jumpTo(0);
    await tester.pumpAndSettle();

    await tester.drag(_block(0), const Offset(0, -100));
    await tester.pumpAndSettle();
    expect(_imageScroll(tester).offset, greaterThan(0), reason: '单指可纵向滚动');
    _imageScroll(tester).jumpTo(0);
    await tester.pumpAndSettle();

    expect(tester.getSize(_selector).height, greaterThanOrEqualTo(44));
    final readerFocus = tester
        .widget<Focus>(
          find.byWidgetPredicate(
            (widget) =>
                widget is Focus && widget.focusNode?.debugLabel == '阅读正文',
          ),
        )
        .focusNode!;
    readerFocus.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
    expect(
      _imageScroll(tester).offset,
      greaterThan(0),
      reason: '减少动效时，键盘滚动同步更新',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('下一章'));
    await tester.pumpAndSettle();
    expect(find.textContaining(_nextChapter.content), findsOneWidget);
    expect(_imageScroll(tester).offset, 0);
    expect(
      find.textContaining('1/~'),
      findsOneWidget,
      reason: '图片书源的纯文本卷仍使用图文界面',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('图片阅读复用目录、书签和分亮暗保存的纸色', (tester) async {
    final controller = _controller(_FixtureRepository());
    controller.startTrial(_book);
    final preferences = <ReaderPaperPreferences>[];
    await _pumpReader(
      tester,
      ImageReaderPage(
        book: _book,
        controller: controller,
        imageLoader: (_) => _PendingImage()..complete(),
        onPaperPreferencesChanged: preferences.add,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('本卷书签'));
    await tester.pumpAndSettle();
    expect(controller.bookmarksFor(_book.id), [0]);
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, '朗读'))
          .onPressed,
      isNull,
    );
    final openToc = find.widgetWithText(TextButton, '目录').last;
    final tocTrigger = tester.widget<TextButton>(openToc).focusNode!;
    await tester.tap(openToc);
    await tester.pumpAndSettle();
    final toc = find.byType(ReaderTocPanel);
    expect(tester.getSize(toc).height, closeTo(844 * 0.82, 1));
    expect(tester.widget<ReaderTocPanel>(toc).bookmarks, {0});
    expect(find.byKey(ValueKey<String>(_toc[1].url)), findsOneWidget);
    await tester.tap(find.descendant(of: toc, matching: find.text('归航')));
    await tester.pumpAndSettle();
    expect(toc, findsNothing);
    expect(tocTrigger.hasPrimaryFocus, isTrue);
    expect(find.textContaining(_nextChapter.content), findsOneWidget);

    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    final style = find.byType(ReaderStylePanel);
    expect(tester.widget<ReaderStylePanel>(style).showPageMode, isFalse);
    expect(find.text('亮色模式纸张'), findsOneWidget);
    await tester.tap(find.text('柔沙'));
    await tester.pumpAndSettle();
    expect(preferences.last.light, ReaderPaper.sand);
    expect(preferences.last.dark, ReaderPaper.night);
    await tester.tap(find.byTooltip('关闭样式设置'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('夜读'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('界面'));
    await tester.pumpAndSettle();
    expect(find.text('暗色模式纸张'), findsOneWidget);
    await tester.tap(find.text('青瓷'));
    await tester.pumpAndSettle();
    expect(preferences.last.light, ReaderPaper.sand);
    expect(preferences.last.dark, ReaderPaper.celadon);
  });

  testWidgets('减少动效下的目录加载、章节失败重试与空章返回目录', (tester) async {
    final tocResult = Completer<List<ChapterInfo>>();
    var loads = 0;
    final controller = _controller(
      _FixtureRepository(
        onToc: () => tocResult.future,
        onChapter: (index) async {
          if (++loads == 1) throw const ReaderLoadException('正文暂时不可用');
          return const ChapterText(title: '海边', content: '', fromCache: false);
        },
      ),
    );
    await _pumpReader(
      tester,
      ImageReaderPage(book: _book, controller: controller),
    );
    await tester.pumpAndSettle();
    expect(find.byType(RegionStatus), findsOneWidget);
    expect(find.text('加载数据中...'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    tocResult.complete(_toc);
    await tester.pumpAndSettle();
    expect(find.text('章节加载失败'), findsOneWidget);
    expect(find.text('正文暂时不可用'), findsOneWidget);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(loads, 2);
    expect(find.text('本章暂无图文内容'), findsOneWidget);
    await tester.tap(find.text('返回目录'));
    await tester.pumpAndSettle();
    expect(find.byType(ReaderTocPanel), findsOneWidget);
  });

  testWidgets('离线图文试读可继续读或放弃并返回来处', (tester) async {
    final controller = _controller(_FixtureRepository());
    controller.startTrial(_book);
    var exits = 0;
    await _pumpReader(
      tester,
      ImageReaderPage(
        book: _book,
        controller: controller,
        initialChapterIndex: 1,
        allowTrialAdd: false,
        onBack: () => exits++,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('返回'));
    await tester.pumpAndSettle();
    expect(find.text('把这本书留在书架？'), findsNothing, reason: '不可入架试读不应询问是否留在书架');
    expect(find.text('退出试读？'), findsOneWidget);
    expect(find.text('此图文试读暂不支持加入书架。'), findsOneWidget);
    expect(find.text('退出后不保留本次阅读位置。'), findsOneWidget);
    expect(find.text('加入并返回'), findsNothing);
    expect(find.text('暂不加入，返回'), findsNothing);
    expect(find.text('再读一会儿'), findsOneWidget);
    expect(find.text('放弃并返回'), findsOneWidget);
    await tester.tap(find.text('再读一会儿'));
    await tester.pumpAndSettle();
    expect(exits, 0);
    expect(find.text('退出试读？'), findsNothing);
    expect(find.byType(ImageReaderPage), findsOneWidget);
    expect(controller.isTrialBook(_book.id), isTrue);
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, '返回'))
          .focusNode!
          .hasPrimaryFocus,
      isTrue,
    );
    await tester.tap(find.text('返回'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('放弃并返回'));
    await tester.pumpAndSettle();
    expect(exits, 1);
    expect(controller.trialSession, isNull);
    expect(controller.isInShelf(_book.id), isFalse);
  });

  testWidgets('文字试读从所选章开始，加入书架后保留进度和书签', (tester) async {
    final controller = _controller(
      _FixtureRepository(sourceType: 0, onChapter: (_) async => _nextChapter),
    );
    controller.startTrial(_book);
    var exits = 0;
    final switchRequests = <BookshelfBook>[];
    await _pumpReader(
      tester,
      ReaderPage(
        book: _book,
        controller: controller,
        initialChapterIndex: 1,
        onBack: () => exits++,
        onSwitchSource: switchRequests.add,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(ReaderImageFlow), findsNothing);
    expect(
      find.textContaining(_nextChapter.content, findRichText: true),
      findsOneWidget,
    );
    await tester.tap(find.byTooltip('换源'));
    expect(switchRequests, [_book]);
    await tester.tap(find.byTooltip('添加本章书签'));
    await tester.pumpAndSettle();
    expect(controller.bookmarksFor(_book.id), [1]);

    await tester.tap(find.byTooltip('返回来处'));
    await tester.pumpAndSettle();
    expect(find.text('已读 50%'), findsOneWidget);
    await tester.tap(find.text('加入并返回'));
    await tester.pumpAndSettle();
    expect(exits, 1);
    expect(controller.trialSession, isNull);
    expect(controller.books.single.sourceUrl, _book.sourceUrl);
    expect(controller.lastReadBook?.id, _book.id);
    expect(controller.progressFor(_book)?.chapterIndex, 1);
    expect(controller.progressFor(_book)?.bookFraction, 0.5);
    expect(controller.bookmarksFor(_book.id), [1]);
  });

  testWidgets('文字源章节带 imageStyle=FULL 图文块时按图文流排版', (tester) async {
    final controller = _controller(
      _FixtureRepository(
        sourceType: 0,
        onToc: () async => const [
          ChapterInfo(title: '海边', url: 'https://pictures.example/book/first'),
        ],
        onChapter: (_) async => const ChapterText(
          title: '海边',
          content: '第一段文字，附一张图。',
          fromCache: true,
          blocks: [
            ContentBlock(type: ContentBlock.typeText, text: '块内文字'),
            ContentBlock(
              type: ContentBlock.typeImage,
              src: 'art/attached.png',
              alt: '附图',
            ),
          ],
        ),
      ),
    );
    var imageRequests = 0;
    await _pumpReader(
      tester,
      ReaderPage(
        book: _book,
        controller: controller,
        imageLoader: (_) {
          imageRequests++;
          return _PendingImage()..complete();
        },
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(ReaderImageFlow), findsOneWidget, reason: '文字源章节带 imageStyle=FULL 图文块时按图文流排版');
    expect(find.textContaining('块内文字'), findsOneWidget);
    expect(
      find.textContaining('第一段文字，附一张图。', findRichText: true),
      findsNothing,
      reason: '块存在时不再重复呈现正文文本',
    );
    expect(imageRequests, 1, reason: '图文流请求图片块');
  });

  testWidgets('文字源章节有 blocks 时渲染 ReaderImageFlow，不显示『本章暂无图文内容』', (tester) async {
    final controller = _controller(
      _FixtureRepository(
        sourceType: 0,
        onToc: () async => const [
          ChapterInfo(title: '海边', url: 'https://pictures.example/book/first'),
        ],
        onChapter: (_) async => const ChapterText(
          title: '海边',
          content: '',
          fromCache: false,
          blocks: [
            ContentBlock(type: ContentBlock.typeText, text: '块内文字'),
            ContentBlock(
              type: ContentBlock.typeImage,
              src: 'art/attached.png',
              alt: '附图',
            ),
          ],
        ),
      ),
    );
    var imageRequests = 0;
    await _pumpReader(
      tester,
      ReaderPage(
        book: _book,
        controller: controller,
        imageLoader: (_) {
          imageRequests++;
          return _PendingImage()..complete();
        },
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(ReaderImageFlow), findsOneWidget, reason: '文字源章节带图文块时按图文流渲染');
    expect(find.text('本章暂无图文内容'), findsNothing);
    expect(find.textContaining('块内文字'), findsOneWidget);
    expect(imageRequests, 1, reason: '图文流请求图片块');
  });

  testWidgets('来源元数据缺失时缓存图文块仍按图文流回读', (tester) async {
    final controller = _controller(_FixtureRepository(hasSource: false));
    final requested = <ContentBlock>[];
    await _pumpReader(
      tester,
      ReaderPage(
        book: _book,
        controller: controller,
        imageLoader: (block) {
          requested.add(block);
          return _PendingImage()..complete();
        },
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.byType(ReaderImageFlow),
      findsOneWidget,
      reason: '无来源信息时由缓存图文块兜底',
    );
    expect(
      find.textContaining(_mixedChapter.blocks.first.text),
      findsOneWidget,
    );
    // 预取边界：ReaderImageFlow 串行队列按 2×视口高预取（top <= height*2）。
    // 单行页头下 390×844 正文视口高约 628（2×≈1256），第 5 块（_failedImage）top≈1175 落入范围，
    // 旧三行页头视口约低 67（2×≈1122）时在范围外；src 为空的「丢失的图」标记 missing 不加载，
    // 故按序恰好加载首图与失败图，不多加载。
    expect(requested, [
      _firstImage,
      _failedImage,
    ], reason: '按序串行预取，跳过空 src 图块且不过量');
  });

  testWidgets('同书重建仅在指定章指令变化时跳章', (tester) async {
    final controller = _controller(_FixtureRepository());
    Widget build(int? initialChapterIndex) => ReaderPage(
      key: const ValueKey('reader'),
      book: _book,
      controller: controller,
      initialChapterIndex: initialChapterIndex,
      imageLoader: (_) => _PendingImage()..complete(),
    );
    int selectedChapter() =>
        tester.widget<DropdownButton<int>>(_selector).value!;

    await _pumpReader(tester, build(0));
    await tester.pumpAndSettle();
    expect(selectedChapter(), 0);
    expect(
      find.textContaining(_mixedChapter.blocks.first.text),
      findsOneWidget,
    );

    await _pumpReader(tester, build(1));
    await tester.pumpAndSettle();
    expect(selectedChapter(), 1);
    expect(find.textContaining(_nextChapter.content), findsOneWidget);

    await tester.tap(find.text('上一章'));
    await tester.pumpAndSettle();
    expect(selectedChapter(), 0);

    // 指令未变的一般重建不会把用户跳回旧的指定章。
    await _pumpReader(tester, build(1));
    await tester.pumpAndSettle();
    expect(selectedChapter(), 0);

    // 指令确实变化（1 → 0 → 1）时生效。
    await _pumpReader(tester, build(0));
    await tester.pumpAndSettle();
    expect(selectedChapter(), 0);
    await _pumpReader(tester, build(1));
    await tester.pumpAndSettle();
    expect(selectedChapter(), 1);
    expect(find.textContaining(_nextChapter.content), findsOneWidget);
  });

  testWidgets('真实 04 离线回放无注入时按序展示本地示意图，外部注入仍走注入', (tester) async {
    final fixture = _fixture04();
    final chapters = _fixture04Chapters(fixture);
    final book = _offlineBook();
    final firstChapter = [chapters.first];
    final controller = _controller(_offlineRepository(fixture, firstChapter));
    await _pumpReader(tester, ReaderPage(book: book, controller: controller));
    await tester.pumpAndSettle();

    expect(find.byType(ReaderImageFlow), findsOneWidget);
    expect(find.textContaining('（演示旁白）青梅竹马的早晨'), findsOneWidget);
    expect(find.text('图片加载失败'), findsNothing);
    List<int> illustrations() => tester
        .widgetList<OfflineComicIllustration>(
          find.byType(OfflineComicIllustration),
        )
        .map((widget) => widget.index)
        .toList();
    var loaded = illustrations();
    expect(loaded, isNotEmpty);
    for (var i = 0; i < loaded.length; i++) {
      expect(loaded[i], 3 + i, reason: '按原始顺序映射 art/03.svg..art/08.svg');
    }
    expect(loaded.length, lessThanOrEqualTo(6));

    final scroll = _imageScroll(tester);
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    loaded = illustrations();
    expect(loaded, [3, 4, 5, 6, 7, 8]);
    expect(find.text('离线示意图'), findsNWidgets(6), reason: '本地示意图带明确离线标识');
    for (var i = 0; i < loaded.length; i++) {
      final size = tester.getSize(find.byType(OfflineComicIllustration).at(i));
      expect(
        size.width / size.height,
        closeTo(300 / 430, 0.01),
        reason: '本地示意图保持 300:430 等比尺寸',
      );
      if (i > 0) {
        expect(
          tester.getTopLeft(find.byType(OfflineComicIllustration).at(i)).dy,
          greaterThan(
            tester
                .getTopLeft(find.byType(OfflineComicIllustration).at(i - 1))
                .dy,
          ),
        );
      }
    }
    for (var block = 2; block <= 6; block++) {
      expect(
        tester.getTopLeft(_block(block)).dy,
        greaterThan(tester.getTopLeft(_block(block - 1)).dy),
      );
    }

    final injected = <ContentBlock>[];
    final injectedController = _controller(
      _offlineRepository(fixture, firstChapter),
    );
    await _pumpReader(
      tester,
      ReaderPage(
        key: const ValueKey('injected-reader'),
        book: book,
        controller: injectedController,
        imageLoader: (block) {
          injected.add(block);
          return _PendingImage()..complete();
        },
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.byType(OfflineComicIllustration),
      findsNothing,
      reason: '外部注入 imageLoader 时仍使用注入',
    );
    expect(injected, isNotEmpty);
    expect(injected.first.src, 'art/03.svg');
    expect(injected.first.referer, 'https://www.tuku.cc/');
    expect(find.text('图片加载失败'), findsNothing);
  });

  testWidgets('离线回放本地示意图保留亮度遮罩与等比尺寸', (tester) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await _pumpReader(
      tester,
      Scaffold(
        body: ReaderImageFlow(
          chapter: const ChapterText(
            title: '离线示意',
            content: '',
            fromCache: true,
            blocks: [
              ContentBlock(type: ContentBlock.typeImage, src: 'art/03.svg'),
              ContentBlock(type: ContentBlock.typeImage, src: 'art/04.svg'),
            ],
          ),
          settings: ReaderSettings.moduDefaults,
          paper: ReaderPaper.white,
          controller: scroll,
          initialFraction: 0,
          zoom: 1,
          brightness: 0.45,
          onPositionChanged: (_) {},
          onZoomChanged: (_) {},
          offlineReplay: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(OfflineComicIllustration), findsNWidgets(2));
    final indices = tester
        .widgetList<OfflineComicIllustration>(
          find.byType(OfflineComicIllustration),
        )
        .map((widget) => widget.index)
        .toList();
    expect(indices, [3, 4]);
    final filters = tester
        .widgetList<ColorFiltered>(
          find.ancestor(
            of: find.byType(OfflineComicIllustration).first,
            matching: find.byType(ColorFiltered),
          ),
        )
        .toList();
    expect(filters, isNotEmpty);
    expect(
      filters.first.colorFilter,
      ColorFilter.mode(
        Colors.black.withValues(alpha: 1 - 0.45),
        BlendMode.srcATop,
      ),
    );
  });

  testWidgets('真实 04 坏图与未知地址在回放中保持失败重试且不触网', (tester) async {
    final overrides = _CountingHttpOverrides();
    final previousOverrides = HttpOverrides.current;
    HttpOverrides.global = overrides;
    addTearDown(() => HttpOverrides.global = previousOverrides);

    final fixture = _fixture04();
    final broken = _fixture04Variant(fixture, 'brokenImageChapter');
    final book = _offlineBook();
    final brokenController = _controller(_offlineRepository(fixture, [broken]));
    await _pumpReader(
      tester,
      ReaderPage(book: book, controller: brokenController),
    );
    await tester.pumpAndSettle();
    final scroll = _imageScroll(tester);
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();

    expect(find.textContaining('（演示）下面的图片块刻意指向不存在的素材'), findsOneWidget);
    expect(find.text('图片加载失败'), findsOneWidget);
    final brokenIllustration = find.byType(OfflineComicIllustration);
    expect(brokenIllustration, findsOneWidget);
    expect(
      tester.widget<OfflineComicIllustration>(brokenIllustration).index,
      4,
    );
    expect(overrides.clients, 0, reason: '坏图不得发起网络请求或读取任意本地资源');

    await tester.ensureVisible(find.text('重试'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('图片加载失败'), findsOneWidget, reason: '重试后坏图仍保持失败状态');
    expect(overrides.clients, 0);
    expect(find.byType(OfflineComicIllustration), findsOneWidget);

    final Map<String, dynamic> unknownRaw = {
      'title': '未知地址章节',
      'chapterUrl': '/offline-sample/comic/tk-g02-1/unknown/',
      'blocks': [
        {
          'type': 'image',
          'src': 'https://unknown.invalid/outside.png',
          'alt': '外部图',
        },
        {'type': 'image', 'src': 'unknown/path.png', 'alt': '未知本地路径'},
      ],
    };
    final unknownController = _controller(
      _offlineRepository(fixture, [unknownRaw]),
    );
    await _pumpReader(
      tester,
      ReaderPage(
        key: const ValueKey('unknown-reader'),
        book: book,
        controller: unknownController,
      ),
    );
    await tester.pumpAndSettle();
    final unknownScroll = _imageScroll(tester);
    unknownScroll.jumpTo(unknownScroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(find.byType(OfflineComicIllustration), findsNothing);
    expect(find.text('图片加载失败'), findsNWidgets(2));
    expect(overrides.clients, 0, reason: '未知 URL 不得触网或读取任意本地资源');
    await tester.ensureVisible(find.text('重试').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('重试').first);
    await tester.pumpAndSettle();
    expect(find.text('图片加载失败'), findsNWidgets(2));
    expect(overrides.clients, 0);
  });

  testWidgets('真实 04 空章变体在回放中提示并返回目录', (tester) async {
    final fixture = _fixture04();
    final empty = _fixture04Variant(fixture, 'emptyChapter');
    final controller = _controller(_offlineRepository(fixture, [empty]));
    await _pumpReader(
      tester,
      ReaderPage(book: _offlineBook(), controller: controller),
    );
    await tester.pumpAndSettle();
    expect(find.text('本章暂无图文内容'), findsOneWidget);
    expect(find.byType(OfflineComicIllustration), findsNothing);
    await tester.tap(find.text('返回目录'));
    await tester.pumpAndSettle();
    expect(find.byType(ReaderTocPanel), findsOneWidget);
  });

  testWidgets('普通图源与同址正式路径不误用本地示意图', (tester) async {
    final fixture = _fixture04();
    final chapters = _fixture04Chapters(fixture);
    final normalController = _controller(
      _FixtureRepository(
        toc: _tocFromMaps([chapters.first]),
        onChapter: (_) async => _chapterFromMap(chapters.first),
      ),
    );
    await _pumpReader(
      tester,
      ReaderPage(book: _book, controller: normalController),
    );
    await tester.pumpAndSettle();
    expect(find.text('图片加载失败'), findsAtLeastNWidgets(1));
    expect(
      find.byType(OfflineComicIllustration),
      findsNothing,
      reason: '普通图源不得把 art/03.svg 当作离线示意图',
    );

    final sameSiteController = _controller(
      _offlineRepository(fixture, [chapters.first]),
    );
    await _pumpReader(
      tester,
      ReaderPage(
        key: const ValueKey('same-site-reader'),
        book: _offlineBook(bookUrl: 'https://www.tuku.cc/comic/normal/123/'),
        controller: sameSiteController,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('图片加载失败'), findsAtLeastNWidgets(1));
    expect(
      find.byType(OfflineComicIllustration),
      findsNothing,
      reason: '同址正式路径不满足离线回放路径',
    );
  });

  testWidgets('真实 04 元数据离线路径禁入架，仅注释、同址正式路径与无元数据不误伤', (tester) async {
    final fixture = _fixture04();
    final chapters = _fixture04Chapters(fixture);
    final firstChapter = [chapters.first];
    final book = _offlineBook();
    final realSource = BookSource.fromJson(fixture);
    var sequence = 0;

    Future<void> exitTrial({
      required BookSource source,
      required BookshelfBook trialBook,
      required bool add,
    }) async {
      final controller = _controller(
        _offlineRepository(fixture, firstChapter, source: source),
      );
      controller.startTrial(trialBook);
      var exits = 0;
      await _pumpReader(
        tester,
        ReaderPage(
          key: ValueKey('trial-reader-${sequence++}'),
          book: trialBook,
          controller: controller,
          imageLoader: (_) => _PendingImage()..complete(),
          onBack: () => exits++,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('返回'));
      await tester.pumpAndSettle();
      expect(find.text('把这本书留在书架？'), add ? findsOneWidget : findsNothing);
      expect(find.text('退出试读？'), add ? findsNothing : findsOneWidget);
      if (add) {
        expect(find.text('加入并返回'), findsOneWidget);
        expect(find.text('此图文试读暂不支持加入书架。'), findsNothing);
        expect(find.text('退出后不保留本次阅读位置。'), findsNothing);
        await tester.tap(find.text('加入并返回'));
        await tester.pumpAndSettle();
        expect(exits, 1);
        expect(controller.trialSession, isNull);
        expect(controller.isInShelf(trialBook.id), isTrue);
      } else {
        expect(find.text('加入并返回'), findsNothing);
        expect(find.text('暂不加入，返回'), findsNothing);
        expect(find.text('此图文试读暂不支持加入书架。'), findsOneWidget);
        expect(find.text('退出后不保留本次阅读位置。'), findsOneWidget);
        expect(find.text('再读一会儿'), findsOneWidget);
        expect(find.text('放弃并返回'), findsOneWidget);
        await tester.tap(find.text('放弃并返回'));
        await tester.pumpAndSettle();
        expect(exits, 1);
        expect(controller.trialSession, isNull);
        expect(controller.isInShelf(trialBook.id), isFalse);
      }
    }

    await exitTrial(source: realSource, trialBook: book, add: false);

    final removedComment = Map<String, dynamic>.from(fixture)
      ..remove('bookSourceComment');
    await exitTrial(
      source: BookSource.fromJson(removedComment),
      trialBook: book,
      add: false,
    );

    final changedComment = Map<String, dynamic>.from(fixture)
      ..['bookSourceComment'] = '普通书源说明（不含离线标记）';
    await exitTrial(
      source: BookSource.fromJson(changedComment),
      trialBook: book,
      add: false,
    );

    final commentOnly = Map<String, dynamic>.from(fixture)
      ..remove('offlineSample');
    await exitTrial(
      source: BookSource.fromJson(commentOnly),
      trialBook: book,
      add: true,
    );

    final noMarker = Map<String, dynamic>.from(fixture)
      ..remove('offlineSample')
      ..remove('bookSourceComment');
    await exitTrial(
      source: BookSource.fromJson(noMarker),
      trialBook: book,
      add: true,
    );

    final sameSiteBook = _offlineBook(
      bookUrl: 'https://www.tuku.cc/comic/normal/123/',
    );
    await exitTrial(source: realSource, trialBook: sameSiteBook, add: true);
  });

  testWidgets('章节请求编号递增可重复执行同一章并回到章首，普通重建保持位置', (tester) async {
    final requested = <int>[];
    final controller = _controller(
      _FixtureRepository(
        onChapter: (index) async {
          requested.add(index);
          return [_mixedChapter, _nextChapter][index];
        },
      ),
    );
    Widget build(int index, int requestId) => ReaderPage(
      key: const ValueKey('reader'),
      book: _book,
      controller: controller,
      initialChapterIndex: index,
      chapterRequestId: requestId,
      imageLoader: (_) => _PendingImage()..complete(),
    );

    await _pumpReader(tester, build(0, 0));
    await tester.pumpAndSettle();
    expect(tester.widget<DropdownButton<int>>(_selector).value, 0);
    final scroll = _imageScroll(tester);
    final scrolled = scroll.position.maxScrollExtent * 0.7;
    expect(scrolled, greaterThan(0));
    scroll.jumpTo(scrolled);
    await tester.pumpAndSettle();
    final loadsAfterOpen = requested.length;

    // 普通重建（编号不变）：不重新加载，保持当前章与阅读位置。
    await _pumpReader(tester, build(0, 0));
    await tester.pumpAndSettle();
    expect(requested.length, loadsAfterOpen);
    expect(tester.widget<DropdownButton<int>>(_selector).value, 0);
    expect(_imageScroll(tester).position.pixels, closeTo(scrolled, 1));

    // 同章重复指令（编号递增）：即使章节相同也重新加载并回到章首。
    await _pumpReader(tester, build(0, 1));
    await tester.pumpAndSettle();
    expect(requested.length, loadsAfterOpen + 1);
    expect(requested.last, 0);
    expect(tester.widget<DropdownButton<int>>(_selector).value, 0);
    expect(_imageScroll(tester).position.pixels, closeTo(0, 1));
    expect(find.textContaining('旅行从这里开始。'), findsOneWidget);

    // 编号与章节同时变化：切到指令章。
    await _pumpReader(tester, build(1, 2));
    await tester.pumpAndSettle();
    expect(requested.last, 1);
    expect(tester.widget<DropdownButton<int>>(_selector).value, 1);

    // 回到首章。
    await _pumpReader(tester, build(0, 3));
    await tester.pumpAndSettle();
    expect(requested.last, 0);
    expect(tester.widget<DropdownButton<int>>(_selector).value, 0);
    expect(find.textContaining('旅行从这里开始。'), findsOneWidget);
    expect(_imageScroll(tester).position.pixels, closeTo(0, 1));
  });

  testWidgets('同书换源同时递增章节请求编号时不套用过期章节指令', (tester) async {
    final controller = _controller(_FixtureRepository());
    final switched = BookshelfBook(
      id: _book.id,
      title: _book.title,
      author: _book.author,
      origin: BookOrigin.network,
      sourceUrl: 'https://other.example',
      sourceName: '白鹭书屋',
      bookUrl: 'https://other.example/book',
    );
    Widget build(BookshelfBook book, int index, int requestId) => ReaderPage(
      key: const ValueKey('reader'),
      book: book,
      controller: controller,
      initialChapterIndex: index,
      chapterRequestId: requestId,
      imageLoader: (_) => _PendingImage()..complete(),
    );

    await _pumpReader(tester, build(_book, 0, 0));
    await tester.pumpAndSettle();
    expect(tester.widget<DropdownButton<int>>(_selector).value, 0);

    // 同书换源同时带来递增的章节指令：不得套用过期的 initialChapterIndex，仍停在第 0 章。
    await _pumpReader(tester, build(switched, 1, 1));
    await tester.pumpAndSettle();
    expect(tester.widget<DropdownButton<int>>(_selector).value, 0);
    expect(find.textContaining('旅行从这里开始。'), findsOneWidget);
    expect(find.text('本章暂无图文内容'), findsNothing);

    // 之后的普通重建仍保持第 0 章。
    await _pumpReader(tester, build(switched, 1, 1));
    await tester.pumpAndSettle();
    expect(tester.widget<DropdownButton<int>>(_selector).value, 0);
  });

  testWidgets('图文页头常驻单行工具栏，手机宽度下标题单行省略，更多菜单保留全部操作与元信息', (tester) async {
    final requested = <int>[];
    final controller = _controller(
      _FixtureRepository(
        onChapter: (index) async {
          requested.add(index);
          return [_mixedChapter, _nextChapter][index];
        },
      ),
    );
    final switched = <BookshelfBook>[];
    final downloads = <BookshelfBook>[];
    final details = <BookshelfBook>[];
    await _pumpReader(
      tester,
      ReaderPage(
        book: _book,
        controller: controller,
        imageLoader: (_) => _PendingImage()..complete(),
        onSwitchSource: switched.add,
        onDownload: downloads.add,
        onOpenDetails: details.add,
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    final toolbar = find.byKey(const ValueKey('reader-image-toolbar'));
    expect(toolbar, findsOneWidget);
    final toolbarRect = tester.getRect(toolbar);
    expect(
      toolbarRect.height,
      lessThanOrEqualTo(64),
      reason: '图文页头应为单行工具栏（44 触区 + 布局余量）',
    );
    expect(toolbarRect.right, lessThanOrEqualTo(390));

    final backRect = tester.getRect(find.widgetWithText(TextButton, '返回'));
    final tocRect = tester.getRect(find.widgetWithText(TextButton, '目录').first);
    final selectorRect = tester.getRect(_selector);
    final moreRect = tester.getRect(find.byTooltip('更多'));
    for (final rect in [backRect, tocRect, selectorRect, moreRect]) {
      // 44 逻辑像素触区；Row 分配宽度存在浮点取整（如 43.99999999999999）。
      expect(rect.height, greaterThanOrEqualTo(43.9));
      expect(
        rect.center.dy,
        closeTo(selectorRect.center.dy, 1.0),
        reason: '返回/目录/选择器/更多应处于同一行',
      );
      expect(rect.left, greaterThanOrEqualTo(toolbarRect.left));
      expect(rect.right, lessThanOrEqualTo(toolbarRect.right));
    }
    expect(backRect.width, greaterThanOrEqualTo(43.9));
    expect(tocRect.width, greaterThanOrEqualTo(43.9));
    expect(moreRect.width, greaterThanOrEqualTo(43.9));
    expect(moreRect.left, greaterThanOrEqualTo(selectorRect.right));

    final titleTooltip = find.byWidgetPredicate(
      (widget) => widget is Tooltip && widget.message == '海边',
    );
    expect(titleTooltip, findsOneWidget);
    final titleText = tester.widget<Text>(
      find.descendant(of: titleTooltip, matching: find.byType(Text)),
    );
    expect(titleText.maxLines, 1);
    expect(titleText.overflow, TextOverflow.ellipsis);
    expect(titleText.style!.fontSize, inInclusiveRange(13.0, 18.0));

    // 可用高度：单行页头下滚动区仍占屏幕大部分，不被多行页头压缩。
    final scrollRect = tester.getRect(
      find.byKey(const ValueKey('reader-image-scroll')),
    );
    expect(scrollRect.top, greaterThanOrEqualTo(toolbarRect.bottom));
    expect(scrollRect.height, greaterThanOrEqualTo(844 * 0.68));

    // 末图无遮挡：滚到章末，最后一块完整落在滚动区内。
    final scroll = _imageScroll(tester);
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    final lastBlock = tester.getRect(_block(4));
    expect(lastBlock.bottom, lessThanOrEqualTo(scrollRect.bottom + 1));
    expect(lastBlock.top, lessThan(scrollRect.bottom));
    expect(lastBlock.bottom, greaterThan(scrollRect.top));

    // 更多菜单：原页头的换源/刷新/下载与书名、章节路径、来源元信息全部可见可操作。
    final more = find.byTooltip('更多');
    Future<void> openMenu() async {
      await tester.tap(more);
      await tester.pumpAndSettle();
    }

    await openMenu();
    expect(find.text('海边画册'), findsOneWidget);
    expect(find.text('https://pictures.example/book/first'), findsOneWidget);
    expect(find.text('来源：海图书房'), findsOneWidget);
    expect(find.text('书籍详情'), findsOneWidget);
    expect(find.text('换源'), findsOneWidget);
    expect(find.text('刷新'), findsOneWidget);
    expect(find.text('下载'), findsOneWidget);
    expect(find.text('夜读'), findsOneWidget);
    expect(find.text('加入书架'), findsOneWidget);
    await tester.tap(find.text('换源'));
    await tester.pumpAndSettle();
    expect(switched, hasLength(1));
    expect(switched.single.id, _book.id);

    await openMenu();
    await tester.tap(find.text('下载'));
    await tester.pumpAndSettle();
    expect(downloads, hasLength(1));
    expect(downloads.single.id, _book.id);

    final loadsBeforeRefresh = requested.length;
    await openMenu();
    await tester.tap(find.text('刷新'));
    await tester.pumpAndSettle();
    expect(
      requested.length,
      loadsBeforeRefresh + 1,
      reason: '更多菜单「刷新」应重新加载当前章',
    );
    expect(requested.last, 0);

    await openMenu();
    await tester.tap(find.text('书籍详情'));
    await tester.pumpAndSettle();
    expect(details, hasLength(1));
    expect(details.single.id, _book.id);
    expect(tester.takeException(), isNull);
  });

  testWidgets('844x390 紧凑横屏图文工具栏保持单行与可用高度，末图无遮挡且更多操作可操作', (tester) async {
    final controller = _controller(_FixtureRepository());
    final switched = <BookshelfBook>[];
    final downloads = <BookshelfBook>[];
    await _pumpReader(
      tester,
      ReaderPage(
        book: _book,
        controller: controller,
        imageLoader: (_) => _PendingImage()..complete(),
        onSwitchSource: switched.add,
        onDownload: downloads.add,
      ),
      size: const Size(844, 390),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    final toolbarRect = tester.getRect(
      find.byKey(const ValueKey('reader-image-toolbar')),
    );
    expect(toolbarRect.height, lessThanOrEqualTo(64));
    expect(toolbarRect.right, lessThanOrEqualTo(844));
    final selectorRect = tester.getRect(_selector);
    expect(selectorRect.height, greaterThanOrEqualTo(44));
    expect(selectorRect.right, lessThanOrEqualTo(toolbarRect.right));
    for (final finder in [
      find.widgetWithText(TextButton, '返回'),
      find.widgetWithText(TextButton, '目录').first,
      _selector,
      find.byTooltip('更多'),
    ]) {
      final rect = tester.getRect(finder);
      expect(rect.height, greaterThanOrEqualTo(44));
      expect(
        rect.center.dy,
        closeTo(selectorRect.center.dy, 1.0),
        reason: '紧凑横屏页头控件应同行',
      );
    }
    final scrollRect = tester.getRect(
      find.byKey(const ValueKey('reader-image-scroll')),
    );
    expect(
      scrollRect.height,
      greaterThanOrEqualTo(390 * 0.6),
      reason: '紧凑横屏滚动区应有足够可用高度',
    );

    final scroll = _imageScroll(tester);
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    final lastBlock = tester.getRect(_block(4));
    expect(lastBlock.bottom, lessThanOrEqualTo(scrollRect.bottom + 1));
    expect(lastBlock.top, lessThan(scrollRect.bottom));
    expect(lastBlock.bottom, greaterThan(scrollRect.top));

    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('换源'));
    await tester.pumpAndSettle();
    expect(switched, hasLength(1));
    expect(switched.single.id, _book.id);
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('下载'));
    await tester.pumpAndSettle();
    expect(downloads, hasLength(1));
    expect(downloads.single.id, _book.id);
    expect(tester.takeException(), isNull);
  });

  testWidgets('320 宽长章标题下图文单行工具栏不溢出，右侧选择与更多仍保持 44 触区', (tester) async {
    const longTitle = '第1话 在很长很长的章节标题里依然保持单行省略并且不挤掉右侧章节选择与更多按钮';
    final controller = _controller(
      _FixtureRepository(
        toc: const [
          ChapterInfo(
            title: longTitle,
            url: 'https://pictures.example/book/first',
          ),
          ChapterInfo(title: '归航', url: 'https://pictures.example/book/second'),
        ],
        onChapter: (index) async => index == 0 ? _mixedChapter : _nextChapter,
      ),
    );
    await _pumpReader(
      tester,
      ReaderPage(
        book: _book,
        controller: controller,
        imageLoader: (_) => _PendingImage()..complete(),
      ),
      size: const Size(320, 700),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    final toolbarRect = tester.getRect(
      find.byKey(const ValueKey('reader-image-toolbar')),
    );
    expect(toolbarRect.right, lessThanOrEqualTo(320));
    final titleTooltip = find.byWidgetPredicate(
      (widget) => widget is Tooltip && widget.message == longTitle,
    );
    expect(titleTooltip, findsOneWidget);
    final titleText = tester.widget<Text>(
      find.descendant(of: titleTooltip, matching: find.byType(Text)),
    );
    expect(titleText.maxLines, 1);
    expect(titleText.overflow, TextOverflow.ellipsis);
    expect(
      tester.getRect(titleTooltip).right,
      lessThanOrEqualTo(tester.getRect(_selector).left),
    );
    for (final finder in [
      find.widgetWithText(TextButton, '返回'),
      find.widgetWithText(TextButton, '目录').first,
      _selector,
      find.byTooltip('更多'),
    ]) {
      final rect = tester.getRect(finder);
      expect(rect.width, greaterThanOrEqualTo(44));
      expect(rect.height, greaterThanOrEqualTo(44));
      expect(rect.left, greaterThanOrEqualTo(toolbarRect.left));
      expect(rect.right, lessThanOrEqualTo(toolbarRect.right));
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('图片旋转按当前角度宽高互换，并上报当前图可旋转状态', (tester) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    final rotation = ImageRotationState();
    final targets = <ReaderImageRotationTarget>[];
    var zoom = 1.0;
    late StateSetter rebuild;
    const chapter = ChapterText(
      title: '旋转',
      content: '',
      fromCache: true,
      blocks: [
        ContentBlock(type: ContentBlock.typeImage, src: 'one.png', alt: '第一张'),
      ],
    );
    await _pumpReader(
      tester,
      StatefulBuilder(
        builder: (context, setState) {
          rebuild = setState;
          return ReaderImageFlow(
            chapter: chapter,
            settings: ReaderSettings.moduDefaults,
            paper: ReaderPaper.white,
            controller: scroll,
            initialFraction: 0,
            zoom: zoom,
            brightness: 1,
            imageLoader: (_) => _PendingImage()..complete(),
            rotationState: rotation,
            onRotationTargetChanged: targets.add,
            onPositionChanged: (_) {},
            onZoomChanged: (value) => rebuild(() => zoom = value),
          );
        },
      ),
    );
    await tester.pumpAndSettle();
    final page = targets.last.page;
    expect(page, 1, reason: '单图章节的当前图即为第 1 张');
    expect(targets.last.enabled, isTrue, reason: '已加载的图片可旋转');
    expect(targets.last.quarterTurns, 0);
    const blockIndex = 0;
    final before = tester.getSize(_block(blockIndex));
    expect(
      before.width / before.height,
      closeTo(3 / 4, 0.02),
      reason: '0° 按解码尺寸 (3,4) 适配',
    );

    rotation.rotateImageClockwise(page);
    rebuild(() {});
    await tester.pumpAndSettle();
    expect(targets.last.quarterTurns, 1);
    final rotated = tester.getSize(_block(blockIndex));
    expect(
      rotated.width / rotated.height,
      closeTo(4 / 3, 0.02),
      reason: '90° 宽高互换后重新 fit，不裁切',
    );
    expect(rotated.width, closeTo(before.width, 0.01), reason: '旋转沿用列内宽度');

    rotation.rotateImageClockwise(page);
    rebuild(() {});
    await tester.pumpAndSettle();
    expect(targets.last.quarterTurns, 2);
    final flipped = tester.getSize(_block(blockIndex));
    expect(flipped.width / flipped.height, closeTo(3 / 4, 0.02));
  });

  testWidgets('放大图片旋转时复位共享缩放与横向滚动', (tester) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    final rotation = ImageRotationState();
    final targets = <ReaderImageRotationTarget>[];
    final zooms = <double>[];
    var zoom = 2.0;
    late StateSetter rebuild;
    const chapter = ChapterText(
      title: '放大',
      content: '',
      fromCache: true,
      blocks: [
        ContentBlock(type: ContentBlock.typeImage, src: 'one.png', alt: '第一张'),
      ],
    );
    await _pumpReader(
      tester,
      StatefulBuilder(
        builder: (context, setState) {
          rebuild = setState;
          return ReaderImageFlow(
            chapter: chapter,
            settings: ReaderSettings.moduDefaults,
            paper: ReaderPaper.white,
            controller: scroll,
            initialFraction: 0,
            zoom: zoom,
            brightness: 1,
            imageLoader: (_) => _PendingImage()..complete(),
            rotationState: rotation,
            onRotationTargetChanged: targets.add,
            onPositionChanged: (_) {},
            onZoomChanged: (value) {
              zooms.add(value);
              rebuild(() => zoom = value);
            },
          );
        },
      ),
    );
    await tester.pumpAndSettle();
    final horizontal = find.byKey(const ValueKey('reader-image-horizontal-1'));
    expect(horizontal, findsOneWidget, reason: '放大超过列宽时该图横向滚动');
    expect(
      tester.widget<SingleChildScrollView>(horizontal).scrollDirection,
      Axis.horizontal,
    );

    rotation.rotateImageClockwise(targets.last.page);
    rebuild(() {});
    await tester.pumpAndSettle();
    expect(zooms, contains(1.0), reason: '旋转后共享缩放还原为 1.0');
    expect(zoom, 1.0);
    expect(
      find.byKey(const ValueKey('reader-image-horizontal-1')),
      findsNothing,
      reason: '缩放复位后横向滚动消失',
    );
  });

  testWidgets('加载中禁用旋转，加载成功后采用本章方向', (tester) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    final rotation = ImageRotationState(globalDefaultQuarterTurns: 1);
    final targets = <ReaderImageRotationTarget>[];
    final pending = _PendingImage();
    await _pumpReader(
      tester,
      ReaderImageFlow(
        chapter: const ChapterText(
          title: '待加载',
          content: '',
          fromCache: true,
          blocks: [
            ContentBlock(
              type: ContentBlock.typeImage,
              src: 'pending.png',
              alt: '待加载图',
            ),
          ],
        ),
        settings: ReaderSettings.moduDefaults,
        paper: ReaderPaper.white,
        controller: scroll,
        initialFraction: 0,
        zoom: 1,
        brightness: 1,
        imageLoader: (_) => pending,
        rotationState: rotation,
        onRotationTargetChanged: targets.add,
        onPositionChanged: (_) {},
        onZoomChanged: (_) {},
      ),
    );
    await tester.pumpAndSettle();
    expect(targets.last.page, 1);
    expect(targets.last.enabled, isFalse, reason: '加载中禁用旋转');
    expect(find.text('图片加载中…'), findsOneWidget);

    pending.complete();
    await tester.pumpAndSettle();
    expect(targets.last.enabled, isTrue, reason: '加载成功后恢复旋转');
    expect(targets.last.quarterTurns, 1, reason: '加载成功后采用本章方向');
    final size = tester.getSize(_block(0));
    expect(
      size.width / size.height,
      closeTo(4 / 3, 0.02),
      reason: '90° 宽高互换',
    );
  });
}
