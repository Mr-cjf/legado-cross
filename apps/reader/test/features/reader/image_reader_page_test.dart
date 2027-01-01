import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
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
import 'package:legado_cross/features/reader/data/reader_image_cache.dart';
import 'package:legado_cross/features/reader/data/reader_image_offline_store.dart';
import 'package:legado_cross/features/reader/data/reader_image_service.dart';
import 'package:legado_cross/features/reader/data/reader_image_uri.dart';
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

/// 单章目录：图文滚到底会自动进入下一章，不验证翻章的用例用单章目录隔离该行为。
const _singleChapterToc = [
  ChapterInfo(title: '海边', url: 'https://pictures.example/book/first'),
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

/// 3×4 RGBA PNG，供磁盘缓存测试真实解码。
final List<int> _testPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAMAAAAECAYAAABLLYUHAAAAFUlEQVR4nGNUD3D5zwAFTAxIADcHAFU9AcJzP6XvAAAAAElFTkSuQmCC',
);

/// 记录图片请求的假网络层：返回固定 PNG 字节并捕获 Referer。
class _StubImageHttpOverrides extends HttpOverrides {
  _StubImageHttpOverrides(this.bytes);

  final List<int> bytes;
  final List<Uri> requested = <Uri>[];
  final List<String?> referers = <String?>[];
  int clients = 0;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    clients++;
    return _StubHttpClient(this);
  }
}

class _StubHttpClient implements HttpClient {
  _StubHttpClient(this._overrides);

  final _StubImageHttpOverrides _overrides;

  @override
  bool autoUncompress = true;

  @override
  Duration? connectionTimeout;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    _overrides.requested.add(url);
    return _StubHttpClientRequest(_overrides, url);
  }

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubHttpClientRequest implements HttpClientRequest {
  _StubHttpClientRequest(this._overrides, this.uri);

  final _StubImageHttpOverrides _overrides;

  @override
  final Uri uri;

  final _StubHttpHeaders _headers = _StubHttpHeaders();

  @override
  HttpHeaders get headers => _headers;

  @override
  Future<HttpClientResponse> close() async {
    _overrides.referers.add(
      _headers.values[HttpHeaders.refererHeader] as String?,
    );
    return _StubHttpClientResponse(_overrides.bytes);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubHttpHeaders implements HttpHeaders {
  final Map<String, Object> values = <String, Object>{};

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    values[name.toLowerCase()] = value;
  }

  @override
  void removeAll(String name) {
    values.remove(name.toLowerCase());
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubHttpClientResponse extends Stream<List<int>>
    implements HttpClientResponse {
  _StubHttpClientResponse(this.bytes);

  final List<int> bytes;

  @override
  int get statusCode => 200;

  @override
  int get contentLength => bytes.length;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) =>
      Stream<List<int>>.fromIterable(
        bytes.isEmpty ? const <List<int>>[] : <List<int>>[bytes],
      ).listen(
        onData,
        onError: onError,
        onDone: onDone,
        cancelOnError: cancelOnError,
      );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 等待真实文件 I/O 与图片解码完成（widget 测试默认在 fake async 下运行）。
Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() done, {
  int attempts = 50,
}) async {
  for (var i = 0; i < attempts; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
    if (done()) return;
  }
  await tester.pumpAndSettle();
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

/// 顶栏标题文本：标题同时是目录入口，章节信息不再有第二处展示。
String _headerTitle(WidgetTester tester) {
  return tester
      .widget<Text>(
        find.descendant(
          of: find.byKey(const ValueKey('reader-image-title-toc')),
          matching: find.byType(Text),
        ),
      )
      .data!;
}

/// 顶栏标题即目录入口（点击打开目录面板）。
Finder get _titleToc => find.byKey(const ValueKey('reader-image-title-toc'));

/// 顶栏 / 底栏的显隐过渡：隐藏时 chrome 必须不可交互。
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

ScrollController _imageScroll(WidgetTester tester) => tester
    .widget<SingleChildScrollView>(
      find.byKey(const ValueKey('reader-image-scroll')),
    )
    .controller!;

/// 可滚动的长图文章节：文字块撑开高度，不引入图片加载干扰滚动测试。
ChapterText _longImageChapter(String title) => ChapterText(
  title: title,
  content: '',
  fromCache: true,
  blocks: [
    for (var i = 0; i < 40; i++)
      ContentBlock(
        type: ContentBlock.typeText,
        text: '$title 第 $i 段文字，用于撑开可滚动高度。',
      ),
  ],
);

void main() {
  testWidgets('图文流按块顺序排版、串行加载，单图失败后可重试', (tester) async {
    final semantics = tester.ensureSemantics();
    final controller = _controller(
      _FixtureRepository(toc: _singleChapterToc),
    );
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

    // 亮度竖条不再常驻画面左侧；「画面」面板集中旋转、缩放与亮度。
    expect(
      find.byKey(const ValueKey('reader-image-brightness')),
      findsNothing,
      reason: '亮度条不应再常驻遮挡画面',
    );
    await tester.tap(find.byTooltip('画面'));
    await tester.pumpAndSettle();
    final slider = tester.widget<Slider>(
      find.byKey(const ValueKey('reader-image-brightness')),
    );
    expect((slider.min, slider.max), (0.4, 1.0));
    for (final turns in const <int>[0, 1, 2, 3]) {
      expect(
        find.byKey(ValueKey('reader-image-panel-angle-$turns')),
        findsOneWidget,
        reason: '画面面板应提供旋转四档',
      );
    }
    expect(
      find.byKey(const ValueKey('reader-image-panel-angle-reset')),
      findsOneWidget,
      reason: '画面面板应提供旋转重置',
    );
    expect(
      find.byKey(const ValueKey('reader-image-panel-zoom-label')),
      findsOneWidget,
      reason: '画面面板应提供缩放百分比',
    );
    await tester.tap(find.byTooltip('关闭画面面板'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('reader-image-brightness')),
      findsNothing,
    );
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

    expect(tester.getSize(_titleToc).height, greaterThanOrEqualTo(44));
    expect(_headerTitle(tester), _toc[0].title, reason: '顶栏标题即当前章节');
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
    // 目录入口合并到顶栏标题点击：顶栏不再单独放「目录」按钮与章节下拉。
    await tester.tap(_titleToc);
    await tester.pumpAndSettle();
    final toc = find.byType(ReaderTocPanel);
    expect(tester.getSize(toc).height, closeTo(844 * 0.82, 1));
    expect(tester.widget<ReaderTocPanel>(toc).bookmarks, {0});
    expect(find.byKey(ValueKey<String>(_toc[1].url)), findsOneWidget);
    await tester.tap(find.descendant(of: toc, matching: find.text('归航')));
    await tester.pumpAndSettle();
    expect(toc, findsNothing);
    final readerFocus = tester
        .widget<Focus>(
          find.byWidgetPredicate(
            (widget) =>
                widget is Focus && widget.focusNode?.debugLabel == '阅读正文',
          ),
        )
        .focusNode!;
    expect(
      readerFocus.hasPrimaryFocus,
      isTrue,
      reason: '目录关闭后焦点应回到阅读正文',
    );
    expect(find.textContaining(_nextChapter.content), findsOneWidget);
    expect(_headerTitle(tester), _toc[1].title, reason: '顶栏标题跟随当前章节');

    // 「设置」入口移到更多菜单的「界面与设置」。
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('界面与设置'));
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
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('界面与设置'));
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
    int selectedChapter() => _headerTitle(tester) == _toc[0].title ? 0 : 1;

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
    expect(_headerTitle(tester), _toc[0].title);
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
    expect(_headerTitle(tester), _toc[0].title);
    expect(_imageScroll(tester).position.pixels, closeTo(scrolled, 1));

    // 同章重复指令（编号递增）：即使章节相同也重新加载并回到章首。
    await _pumpReader(tester, build(0, 1));
    await tester.pumpAndSettle();
    expect(requested.length, loadsAfterOpen + 1);
    expect(requested.last, 0);
    expect(_headerTitle(tester), _toc[0].title);
    expect(_imageScroll(tester).position.pixels, closeTo(0, 1));
    expect(find.textContaining('旅行从这里开始。'), findsOneWidget);

    // 编号与章节同时变化：切到指令章。
    await _pumpReader(tester, build(1, 2));
    await tester.pumpAndSettle();
    expect(requested.last, 1);
    expect(_headerTitle(tester), _toc[1].title);

    // 回到首章。
    await _pumpReader(tester, build(0, 3));
    await tester.pumpAndSettle();
    expect(requested.last, 0);
    expect(_headerTitle(tester), _toc[0].title);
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
    expect(_headerTitle(tester), _toc[0].title);

    // 同书换源同时带来递增的章节指令：不得套用过期的 initialChapterIndex，仍停在第 0 章。
    await _pumpReader(tester, build(switched, 1, 1));
    await tester.pumpAndSettle();
    expect(_headerTitle(tester), _toc[0].title);
    expect(find.textContaining('旅行从这里开始。'), findsOneWidget);
    expect(find.text('本章暂无图文内容'), findsNothing);

    // 之后的普通重建仍保持第 0 章。
    await _pumpReader(tester, build(switched, 1, 1));
    await tester.pumpAndSettle();
    expect(_headerTitle(tester), _toc[0].title);
  });

  testWidgets('图文页头常驻单行工具栏，手机宽度下标题单行省略，更多菜单保留全部操作与元信息', (tester) async {
    final requested = <int>[];
    final controller = _controller(
      _FixtureRepository(
        toc: _singleChapterToc,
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
    final titleRect = tester.getRect(_titleToc);
    final moreRect = tester.getRect(find.byTooltip('更多'));
    for (final rect in [backRect, titleRect, moreRect]) {
      // 44 逻辑像素触区；Row 分配宽度存在浮点取整（如 43.99999999999999）。
      expect(rect.height, greaterThanOrEqualTo(43.9));
      expect(
        rect.center.dy,
        closeTo(titleRect.center.dy, 1.0),
        reason: '返回 / 标题 / 更多应处于同一行',
      );
      expect(rect.left, greaterThanOrEqualTo(toolbarRect.left));
      expect(rect.right, lessThanOrEqualTo(toolbarRect.right));
    }
    expect(backRect.width, greaterThanOrEqualTo(43.9));
    expect(moreRect.width, greaterThanOrEqualTo(43.9));
    expect(moreRect.left, greaterThanOrEqualTo(titleRect.right));

    // 顶栏去重：不再有章节下拉与单独的「目录」按钮，标题独占中间并即目录入口。
    expect(
      find.byKey(const ValueKey('reader-image-chapter-selector')),
      findsNothing,
      reason: '顶栏不应再有章节下拉',
    );
    expect(find.byType(DropdownButton<int>), findsNothing);
    expect(find.widgetWithText(TextButton, '目录'), findsNothing);
    expect(
      find.descendant(of: toolbar, matching: find.byType(TextButton)),
      findsOneWidget,
      reason: '顶栏只保留「返回」一个文字按钮',
    );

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

    // 更多菜单：换源/下载与书名、章节路径、来源元信息可见可操作；刷新已移到顶栏独立按钮。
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
    expect(find.text('刷新'), findsNothing, reason: '更多菜单不再保留「刷新」项');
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
    await tester.tap(find.byTooltip('刷新'));
    await tester.pumpAndSettle();
    expect(
      requested.length,
      loadsBeforeRefresh + 1,
      reason: '顶栏刷新按钮应重新加载当前章',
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
    final controller = _controller(
      _FixtureRepository(toc: _singleChapterToc),
    );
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
    final titleRect = tester.getRect(_titleToc);
    expect(titleRect.height, greaterThanOrEqualTo(44));
    expect(titleRect.right, lessThanOrEqualTo(toolbarRect.right));
    for (final finder in [
      find.widgetWithText(TextButton, '返回'),
      _titleToc,
      find.byTooltip('更多'),
    ]) {
      final rect = tester.getRect(finder);
      expect(rect.height, greaterThanOrEqualTo(44));
      expect(
        rect.center.dy,
        closeTo(titleRect.center.dy, 1.0),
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

  testWidgets('320 宽长章标题下图文单行工具栏不溢出，标题与更多仍保持 44 触区', (tester) async {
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
      lessThanOrEqualTo(tester.getRect(find.byTooltip('更多')).left),
    );
    for (final finder in [
      find.widgetWithText(TextButton, '返回'),
      _titleToc,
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

  testWidgets('图文底栏固定两行：主工具行 + 进度行，dock 行已移除', (tester) async {
    final controller = _controller(_FixtureRepository());
    await _pumpReader(
      tester,
      ReaderPage(
        book: _book,
        controller: controller,
        imageLoader: (_) => _PendingImage()..complete(),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // 行 1：主工具（旋转控件 + 缩小 / 放大 / 适应窗口 / 书签 / 画面入口）。
    final zoomOut = find.byTooltip('缩小');
    final zoomIn = find.byTooltip('放大');
    final fit = find.byTooltip('适合窗口');
    final bookmark = find.byTooltip('本卷书签');
    final adjust = find.byTooltip('画面');
    final toolRowY = tester.getRect(zoomIn).center.dy;
    for (final finder in [zoomOut, zoomIn, fit, bookmark, adjust]) {
      final rect = tester.getRect(finder);
      expect(rect.width, greaterThanOrEqualTo(43.9));
      expect(rect.height, greaterThanOrEqualTo(43.9));
      expect(
        rect.center.dy,
        closeTo(toolRowY, 1.5),
        reason: '旋转 / 缩放 / 书签 / 画面应同处主工具行',
      );
      expect(rect.right, lessThanOrEqualTo(390));
    }
    expect(
      find.byKey(const ValueKey('image-rotation-main')),
      findsOneWidget,
      reason: '主工具行保留旋转控件',
    );

    // 行 2：进度行（上一章 + 进度条 / 页码 + 下一章），去掉重复的章节标题。
    final slider = find.byKey(const ValueKey('reader-image-progress'));
    final label = find.byKey(const ValueKey('reader-image-progress-label'));
    final prev = find.widgetWithText(TextButton, '上一章');
    final next = find.widgetWithText(TextButton, '下一章');
    final labelRect = tester.getRect(label);
    expect(
      labelRect.top,
      greaterThanOrEqualTo(tester.getRect(zoomIn).bottom - 0.5),
      reason: '进度行应在主工具行之下',
    );
    expect(
      tester.getRect(slider).center.dy,
      closeTo(labelRect.center.dy, 2.0),
      reason: '进度条与页码同处进度行',
    );
    expect(
      tester.getRect(prev).center.dy,
      closeTo(labelRect.center.dy, 2.0),
      reason: '上一章在进度行',
    );
    expect(
      tester.getRect(next).center.dy,
      closeTo(labelRect.center.dy, 2.0),
      reason: '下一章在进度行',
    );
    final labelText = tester.widget<Text>(label).data!;
    expect(
      labelText,
      matches(RegExp(r'^\d+/\d+ \d+\.\d+%$')),
      reason: '页码只留「3/12 25.0%」这类进度，不重复章节标题',
    );
    expect(labelText, isNot(contains(_toc[0].title)));

    // dock 行已移除：目录 / 朗读 / 界面 / 设置不再出现在底栏。
    expect(find.widgetWithText(TextButton, '朗读'), findsNothing);
    expect(find.widgetWithText(TextButton, '界面'), findsNothing);
    expect(find.widgetWithText(TextButton, '设置'), findsNothing);
    expect(find.widgetWithText(TextButton, '目录'), findsNothing);
    final dockRect = tester.getRect(
      find.byKey(const ValueKey('reader-bottom-dock')),
    );
    expect(
      dockRect.height,
      lessThan(130),
      reason: '底栏只占主工具行 + 进度行两行',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('图文沉浸：点画面中央隐藏顶栏与底栏并让出整屏，再点恢复', (tester) async {
    final controller = _controller(_FixtureRepository());
    await _pumpReader(
      tester,
      ReaderPage(
        book: _book,
        controller: controller,
        imageLoader: (_) => _PendingImage()..complete(),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    const topKey = ValueKey('reader-top-chrome');
    const bottomKey = ValueKey('reader-bottom-dock');
    final scroll = find.byKey(const ValueKey('reader-image-scroll'));
    final shown = tester.getRect(scroll);
    expect(
      shown.top,
      greaterThanOrEqualTo(
        tester.getRect(find.byKey(const ValueKey('reader-image-toolbar'))).bottom,
      ),
      reason: '默认显示 chrome：阅读区让出顶栏',
    );
    expect(_ignoringIn(tester, topKey), isFalse);
    expect(_ignoringIn(tester, bottomKey), isFalse);

    // 点画面中央：chrome 隐藏，顶/底栏不再占位，图片区铺满整屏。
    await tester.tapAt(shown.center);
    await tester.pumpAndSettle();
    final hidden = tester.getRect(scroll);
    expect(
      hidden.height,
      greaterThan(shown.height),
      reason: '隐藏 chrome 后阅读区扩大',
    );
    expect(hidden.top, closeTo(0, 1), reason: '隐藏后图片区从屏幕顶端铺开');
    expect(hidden.bottom, closeTo(844, 1), reason: '隐藏后图片区铺到屏幕底端');
    expect(_ignoringIn(tester, topKey), isTrue, reason: '隐藏后顶栏不可交互');
    expect(_ignoringIn(tester, bottomKey), isTrue, reason: '隐藏后底栏不可交互');

    // 再点中央恢复：顶栏与底栏重新占位，阅读位置不丢。
    await tester.tapAt(tester.getCenter(scroll));
    await tester.pumpAndSettle();
    final restored = tester.getRect(scroll);
    expect(restored.height, closeTo(shown.height, 1));
    expect(_ignoringIn(tester, topKey), isFalse);
    expect(_ignoringIn(tester, bottomKey), isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('画面面板可从更多菜单打开并包含亮度、缩放与旋转', (tester) async {
    final controller = _controller(_FixtureRepository());
    await _pumpReader(
      tester,
      ReaderPage(
        book: _book,
        controller: controller,
        imageLoader: (_) => _PendingImage()..complete(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    expect(find.text('画面'), findsOneWidget, reason: '更多菜单应保留画面入口');
    expect(find.text('界面与设置'), findsOneWidget, reason: '界面 / 设置入口移到更多菜单');
    await tester.tap(find.text('画面'));
    await tester.pumpAndSettle();

    final panel = find.byKey(const ValueKey('reader-image-adjust-panel'));
    expect(panel, findsOneWidget);
    // 亮度：Slider 保留原 key，范围与常驻竖条一致。
    final slider = tester.widget<Slider>(
      find.byKey(const ValueKey('reader-image-brightness')),
    );
    expect((slider.min, slider.max), (0.4, 1.0));
    // 缩放：− / + / 百分比 / 复位。
    final zoomOut = find.byKey(const ValueKey('reader-image-panel-zoom-out'));
    final zoomIn = find.byKey(const ValueKey('reader-image-panel-zoom-in'));
    final zoomReset = find.byKey(
      const ValueKey('reader-image-panel-zoom-reset'),
    );
    final zoomLabel = find.byKey(
      const ValueKey('reader-image-panel-zoom-label'),
    );
    for (final finder in [zoomOut, zoomIn, zoomReset]) {
      expect(tester.getSize(finder).height, greaterThanOrEqualTo(43.9));
    }
    expect(tester.widget<Text>(zoomLabel).data, '100%');
    await tester.tap(zoomIn);
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(zoomLabel).data, '125%');
    await tester.tap(zoomReset);
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(zoomLabel).data, '100%');

    // 旋转：四档 + 重置。
    for (final turns in const <int>[0, 1, 2, 3]) {
      expect(
        find.byKey(ValueKey('reader-image-panel-angle-$turns')),
        findsOneWidget,
      );
    }
    final reset = find.byKey(const ValueKey('reader-image-panel-angle-reset'));
    expect(reset, findsOneWidget);
    final angleOne = find.byKey(const ValueKey('reader-image-panel-angle-1'));
    expect(
      tester.widget<TextButton>(angleOne).onPressed,
      isNotNull,
      reason: '图片就绪后旋转档位可点',
    );
    await tester.tap(angleOne);
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextButton>(angleOne).onPressed,
      isNull,
      reason: '切到 90° 后该档成为当前档',
    );
    await tester.tap(reset);
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextButton>(
        find.byKey(const ValueKey('reader-image-panel-angle-0')),
      ).onPressed,
      isNull,
      reason: '重置回到 0°',
    );

    await tester.tap(find.byTooltip('关闭画面面板'));
    await tester.pumpAndSettle();
    expect(panel, findsNothing);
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

  testWidgets('磁盘缓存命中时直接读本地文件，不创建网络客户端', (tester) async {
    final temp = Directory.systemTemp.createTempSync('legado_reader_cache_');
    addTearDown(() {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });
    final cache = ReaderImageCache(
      rootDir: Directory('${temp.path}${Platform.pathSeparator}cache'),
    );
    const src = 'https://pics.example/cached.png';
    final uri = Uri.parse(src);
    await tester.runAsync(() => cache.put(uri, _testPng));
    final overrides = _CountingHttpOverrides();
    final previousOverrides = HttpOverrides.current;
    HttpOverrides.global = overrides;
    addTearDown(() => HttpOverrides.global = previousOverrides);
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await _pumpReader(
      tester,
      Scaffold(
        body: ReaderImageFlow(
          chapter: const ChapterText(
            title: '缓存',
            content: '',
            fromCache: true,
            blocks: [
              ContentBlock(type: ContentBlock.typeImage, src: src, alt: '缓存图'),
            ],
          ),
          settings: ReaderSettings.moduDefaults,
          paper: ReaderPaper.white,
          controller: scroll,
          initialFraction: 0,
          zoom: 1,
          brightness: 1,
          imageCache: cache,
          onPositionChanged: (_) {},
          onZoomChanged: (_) {},
        ),
      ),
    );
    await _pumpUntil(tester, () => find.byType(RawImage).evaluate().isNotEmpty);
    expect(find.byType(RawImage), findsOneWidget);
    expect(overrides.clients, 0, reason: '缓存命中不得创建网络客户端');
  });

  testWidgets('缓存未命中时下载并写盘，下次进入直接命中缓存', (tester) async {
    final temp = Directory.systemTemp.createTempSync('legado_reader_cache_');
    addTearDown(() {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });
    final root = Directory('${temp.path}${Platform.pathSeparator}cache');
    final cache = ReaderImageCache(rootDir: root);
    const src = 'https://pics.example/miss.png';
    final uri = Uri.parse(src);
    const chapter = ChapterText(
      title: '下载',
      content: '',
      fromCache: true,
      blocks: [
        ContentBlock(
          type: ContentBlock.typeImage,
          src: src,
          referer: 'https://pics.example/',
          alt: '下载图',
        ),
      ],
    );
    final overrides = _StubImageHttpOverrides(_testPng);
    final previousOverrides = HttpOverrides.current;
    HttpOverrides.global = overrides;
    addTearDown(() => HttpOverrides.global = previousOverrides);

    Future<void> pumpFlow(ReaderImageCache cache) async {
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await _pumpReader(
        tester,
        Scaffold(
          body: ReaderImageFlow(
            chapter: chapter,
            settings: ReaderSettings.moduDefaults,
            paper: ReaderPaper.white,
            controller: scroll,
            initialFraction: 0,
            zoom: 1,
            brightness: 1,
            imageCache: cache,
            onPositionChanged: (_) {},
            onZoomChanged: (_) {},
          ),
        ),
      );
    }

    await pumpFlow(cache);
    await _pumpUntil(tester, () => find.byType(RawImage).evaluate().isNotEmpty);
    expect(find.byType(RawImage), findsOneWidget);
    expect(overrides.clients, 1, reason: '未命中时创建一次网络客户端');
    expect(overrides.requested, [uri]);
    expect(overrides.referers, ['https://pics.example/']);
    final stored = await tester.runAsync(() => cache.lookup(uri));
    expect(stored, isNotNull, reason: '下载后应写入磁盘缓存');
    expect(
      await tester.runAsync(() => stored!.readAsBytes()),
      _testPng,
      reason: '缓存文件内容应与下载字节一致',
    );

    // 重新进入：新缓存实例 + 清空内存图片缓存，必须直接命中磁盘。
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    final counting = _CountingHttpOverrides();
    HttpOverrides.global = counting;
    addTearDown(() => HttpOverrides.global = previousOverrides);
    await pumpFlow(ReaderImageCache(rootDir: root));
    await _pumpUntil(tester, () => find.byType(RawImage).evaluate().isNotEmpty);
    expect(find.byType(RawImage), findsOneWidget);
    expect(counting.clients, 0, reason: '第二次进入应命中磁盘缓存');
  });

  testWidgets('滚动接近底部触发一次 onReachedEnd，滚离底部后可再次触发', (tester) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    var reached = 0;
    final chapter = ChapterText(
      title: '长章',
      content: '',
      fromCache: true,
      blocks: [
        for (var i = 0; i < 40; i++)
          ContentBlock(
            type: ContentBlock.typeText,
            text: '第 $i 段文字，用于撑开可滚动高度。',
          ),
      ],
    );
    await _pumpReader(
      tester,
      Scaffold(
        body: ReaderImageFlow(
          chapter: chapter,
          settings: ReaderSettings.moduDefaults,
          paper: ReaderPaper.white,
          controller: scroll,
          initialFraction: 0,
          zoom: 1,
          brightness: 1,
          onReachedEnd: () => reached++,
          onPositionChanged: (_) {},
          onZoomChanged: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(scroll.position.maxScrollExtent, greaterThan(200));

    scroll.jumpTo(scroll.position.maxScrollExtent - 40);
    await tester.pumpAndSettle();
    expect(reached, 1, reason: '距底部 40 像素（<=80）时触发一次');

    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(reached, 1, reason: '仍在底部时不重复触发');

    scroll.jumpTo(0);
    await tester.pumpAndSettle();
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(reached, 2, reason: '滚离底部后再次到达底部重新触发');
  });

  testWidgets('ImageReaderPage 透传磁盘缓存与滚到底回调', (tester) async {
    final temp = Directory.systemTemp.createTempSync('legado_reader_cache_');
    addTearDown(() {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });
    final cache = ReaderImageCache(
      rootDir: Directory('${temp.path}${Platform.pathSeparator}cache'),
    );
    const src = 'https://pics.example/page.png';
    await tester.runAsync(() => cache.put(Uri.parse(src), _testPng));
    final overrides = _CountingHttpOverrides();
    final previousOverrides = HttpOverrides.current;
    HttpOverrides.global = overrides;
    addTearDown(() => HttpOverrides.global = previousOverrides);
    var reached = 0;
    final controller = _controller(
      _FixtureRepository(
        onToc: () async => const [
          ChapterInfo(title: '长章', url: 'https://pictures.example/book/long'),
        ],
        onChapter: (_) async => ChapterText(
          title: '长章',
          content: '',
          fromCache: true,
          blocks: [
            const ContentBlock(
              type: ContentBlock.typeImage,
              src: src,
              alt: '缓存图',
            ),
            for (var i = 0; i < 40; i++)
              ContentBlock(
                type: ContentBlock.typeText,
                text: '第 $i 段文字，用于撑开可滚动高度。',
              ),
          ],
        ),
      ),
    );
    await _pumpReader(
      tester,
      ImageReaderPage(
        book: _book,
        controller: controller,
        imageCache: cache,
        onReachedEnd: () => reached++,
      ),
    );
    await _pumpUntil(tester, () => find.byType(RawImage).evaluate().isNotEmpty);
    expect(find.byType(RawImage), findsOneWidget);
    expect(overrides.clients, 0, reason: 'ImageReaderPage 透传的磁盘缓存应命中');
    final scroll = _imageScroll(tester);
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(reached, 1, reason: 'ImageReaderPage 透传的 onReachedEnd 应触发');
  });

  testWidgets('大屏下列宽封顶 720，图块底色与纸张背景一致', (tester) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await _pumpReader(
      tester,
      Scaffold(
        body: ReaderImageFlow(
          chapter: const ChapterText(
            title: '列宽',
            content: '',
            fromCache: true,
            blocks: [
              ContentBlock(
                type: ContentBlock.typeImage,
                src: 'one.png',
                alt: '一图',
              ),
            ],
          ),
          settings: ReaderSettings.moduDefaults,
          paper: ReaderPaper.white,
          controller: scroll,
          initialFraction: 0,
          zoom: 1,
          brightness: 1,
          imageLoader: (_) => _PendingImage()..complete(),
          onPositionChanged: (_) {},
          onZoomChanged: (_) {},
        ),
      ),
      size: const Size(1000, 900),
    );
    await tester.pumpAndSettle();
    expect(tester.getSize(_block(0)).width, 720);
    final tile = tester.widget<ColoredBox>(_block(0));
    expect(tile.color, ReaderPaper.white.background);
  });

  testWidgets('图文滚到底自动进入下一章并回到顶部，末章不再触发', (tester) async {
    final loads = <int>[];
    final controller = _controller(
      _FixtureRepository(
        toc: const [
          ChapterInfo(title: '长章一', url: 'https://pictures.example/book/first'),
          ChapterInfo(
            title: '长章二',
            url: 'https://pictures.example/book/second',
          ),
        ],
        onChapter: (index) async {
          loads.add(index);
          return _longImageChapter('长章${index + 1}');
        },
      ),
    );
    await _pumpReader(tester, ReaderPage(book: _book, controller: controller));
    await tester.pumpAndSettle();
    final scroll = _imageScroll(tester);
    expect(scroll.position.maxScrollExtent, greaterThan(200));
    expect(loads, [0], reason: '进入时只加载第一章');

    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(loads, [0, 1], reason: '滚到底自动加载下一章');
    expect(find.text('正在加载下一章…'), findsOneWidget);
    expect(_headerTitle(tester), '长章二');
    expect(scroll.position.pixels, 0, reason: '切章后回到顶部');
    expect(scroll.position.maxScrollExtent, greaterThan(200));

    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(loads, [0, 1], reason: '最后一章滚到底不再触发自动翻章');
    expect(_headerTitle(tester), '长章二');
  });

  testWidgets('图文下一章加载期间不重复触发自动翻章', (tester) async {
    final loads = <int>[];
    final pendingNext = Completer<ChapterText>();
    final controller = _controller(
      _FixtureRepository(
        toc: const [
          ChapterInfo(title: '长章一', url: 'https://pictures.example/book/first'),
          ChapterInfo(
            title: '长章二',
            url: 'https://pictures.example/book/second',
          ),
        ],
        onChapter: (index) {
          loads.add(index);
          if (index == 0) return Future.value(_longImageChapter('长章一'));
          return pendingNext.future;
        },
      ),
    );
    await _pumpReader(tester, ReaderPage(book: _book, controller: controller));
    await tester.pumpAndSettle();
    final scroll = _imageScroll(tester);
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pump();
    await tester.pump();
    expect(loads, [0, 1], reason: '到底后只请求一次下一章');
    expect(find.text('加载数据中...'), findsOneWidget, reason: '切章期间显示加载占位');

    // 加载挂起期间继续推进帧，仍不得产生第二次请求。
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(ReaderImageFlow), findsNothing, reason: '加载期间旧图文流已卸载');
    expect(loads, [0, 1], reason: '加载中不重复触发自动翻章');

    pendingNext.complete(_longImageChapter('长章二'));
    await tester.pumpAndSettle();
    expect(_headerTitle(tester), '长章二');
    expect(loads, [0, 1]);
  });

  testWidgets('图文更多菜单：未注入 onDownload 时隐藏下载入口', (tester) async {
    // 旧内置下载器已删除：下载统一由外壳通过 onDownload 打开整本下载面板，
    // 未注入回调时菜单不得展示无法工作的下载项。
    final controller = _controller(_FixtureRepository());
    await _pumpReader(
      tester,
      ReaderPage(
        book: _book,
        controller: controller,
        imageLoader: (_) => _PendingImage()..complete(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    expect(find.text('下载'), findsNothing, reason: '无外壳下载回调时隐藏「下载」');
    expect(
      find.text('下载整本'),
      findsNothing,
      reason: '无外壳下载回调时隐藏「下载整本」',
    );
    expect(find.text('书籍详情'), findsOneWidget, reason: '其他菜单项不受影响');
    expect(tester.takeException(), isNull);
  });

  testWidgets('ReaderPage 与 ImageReaderPage 都把磁盘缓存透传给图文流', (tester) async {
    final cache = _MemoryImageCache();
    final controller = _controller(_FixtureRepository());
    await _pumpReader(
      tester,
      ReaderPage(
        book: _book,
        controller: controller,
        imageLoader: (_) => _PendingImage()..complete(),
        imageCache: cache,
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester.widget<ReaderImageFlow>(find.byType(ReaderImageFlow)).imageCache,
      same(cache),
      reason: 'ReaderPage 应把注入的磁盘缓存传给图文流',
    );

    final defaultController = _controller(_FixtureRepository());
    await _pumpReader(
      tester,
      ReaderPage(
        book: _book,
        controller: defaultController,
        imageLoader: (_) => _PendingImage()..complete(),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester.widget<ReaderImageFlow>(find.byType(ReaderImageFlow)).imageCache,
      isNotNull,
      reason: '未注入时阅读页应自建磁盘缓存并透传给图文流',
    );

    final pageController = _controller(_FixtureRepository());
    await _pumpReader(
      tester,
      ImageReaderPage(
        book: _book,
        controller: pageController,
        imageLoader: (_) => _PendingImage()..complete(),
        imageCache: cache,
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester.widget<ReaderImageFlow>(find.byType(ReaderImageFlow)).imageCache,
      same(cache),
      reason: 'ImageReaderPage 的磁盘缓存应经阅读页透传到图文流',
    );
  });

  testWidgets('离线固定层命中合法图时直接渲染，不调用 ensure', (tester) async {
    final temp = Directory.systemTemp.createTempSync('legado_reader_pinned_');
    addTearDown(() {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });
    final offline = ReaderImageOfflineStore(
      rootDir: Directory('${temp.path}${Platform.pathSeparator}pinned'),
    );
    final cache = ReaderImageCache(
      rootDir: Directory('${temp.path}${Platform.pathSeparator}cache'),
    );
    const src = 'https://pics.example/pinned.png';
    final uri = Uri.parse(src);
    final bookHash = bookHashOf('image-book');
    expect(
      await tester.runAsync(() => offline.pin(bookHash, uri, _testPng)),
      isTrue,
      reason: '夹具应能写入离线固定层',
    );
    var fetchCalls = 0;
    final service = ReaderImageService(
      evictableCache: cache,
      offlineStore: offline,
      fetcher: (uri, headers) async {
        fetchCalls++;
        return ImageFetchResponse.ok(_testPng);
      },
      sleep: (_) async {},
    );
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await _pumpReader(
      tester,
      Scaffold(
        body: ReaderImageFlow(
          chapter: const ChapterText(
            title: '固定层',
            content: '',
            fromCache: true,
            blocks: [
              ContentBlock(type: ContentBlock.typeImage, src: src, alt: '固定图'),
            ],
          ),
          settings: ReaderSettings.moduDefaults,
          paper: ReaderPaper.white,
          controller: scroll,
          initialFraction: 0,
          zoom: 1,
          brightness: 1,
          imageService: service,
          bookId: 'image-book',
          onPositionChanged: (_) {},
          onZoomChanged: (_) {},
        ),
      ),
    );
    await _pumpUntil(
      tester,
      () => find.byType(RawImage).evaluate().isNotEmpty,
      attempts: 100,
    );
    expect(find.byType(RawImage), findsOneWidget);
    expect(fetchCalls, 0, reason: '离线固定层命中合法图时不应调用 ensure/网络');
    expect(
      await tester.runAsync(() => cache.lookup(uri)),
      isNull,
      reason: '离线固定层命中合法图时不应写可淘汰层',
    );
  });

  testWidgets('离线固定层命中损坏或空文件时回退 ensure 取图并覆盖修复 pin', (tester) async {
    final temp = Directory.systemTemp.createTempSync('legado_reader_pinned_');
    addTearDown(() {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });
    final offline = ReaderImageOfflineStore(
      rootDir: Directory('${temp.path}${Platform.pathSeparator}pinned'),
    );
    final cache = ReaderImageCache(
      rootDir: Directory('${temp.path}${Platform.pathSeparator}cache'),
    );
    final bookHash = bookHashOf('image-book');
    var fetchCalls = 0;
    final service = ReaderImageService(
      evictableCache: cache,
      offlineStore: offline,
      fetcher: (uri, headers) async {
        fetchCalls++;
        return ImageFetchResponse.ok(_testPng);
      },
      sleep: (_) async {},
    );

    Future<Uint8List?> pinnedBytes(Uri uri) async {
      final file = await offline.lookup(bookHash, uri);
      return file?.readAsBytes();
    }

    Future<void> pumpFlow(String src, Key key) async {
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await _pumpReader(
        tester,
        Scaffold(
          body: ReaderImageFlow(
            key: key,
            chapter: ChapterText(
              title: '坏固定层',
              content: '',
              fromCache: true,
              blocks: [
                ContentBlock(
                  type: ContentBlock.typeImage,
                  src: src,
                  alt: '坏固定图',
                ),
              ],
            ),
            settings: ReaderSettings.moduDefaults,
            paper: ReaderPaper.white,
            controller: scroll,
            initialFraction: 0,
            zoom: 1,
            brightness: 1,
            imageService: service,
            bookId: 'image-book',
            onPositionChanged: (_) {},
            onZoomChanged: (_) {},
          ),
        ),
      );
    }

    // 损坏文件：固定层里存的是 HTML 错误页（magic bytes 不合法）。
    const corruptedSrc = 'https://pics.example/corrupted.png';
    final corruptedUri = Uri.parse(corruptedSrc);
    expect(
      await tester.runAsync(
        () => offline.pin(
          bookHash,
          corruptedUri,
          utf8.encode('<html>404</html>'),
        ),
      ),
      isTrue,
    );
    await pumpFlow(corruptedSrc, const ValueKey('flow-corrupted'));
    await _pumpUntil(
      tester,
      () => find.byType(RawImage).evaluate().isNotEmpty,
      attempts: 100,
    );
    expect(find.byType(RawImage), findsOneWidget, reason: '坏 pin 应回退 ensure 并成功渲染');
    expect(find.text('图片加载失败'), findsNothing);
    expect(fetchCalls, 1, reason: '坏 pin 视作未命中，回退 ensure 取图');
    expect(
      await tester.runAsync(() => pinnedBytes(corruptedUri)),
      _testPng,
      reason: 'ensure 成功后应覆盖修复坏 pin',
    );

    // 空文件：同样视作未命中并修复。
    const emptySrc = 'https://pics.example/empty.png';
    final emptyUri = Uri.parse(emptySrc);
    expect(
      await tester.runAsync(() => offline.pin(bookHash, emptyUri, _testPng)),
      isTrue,
    );
    await tester.runAsync(() async {
      final file = await offline.lookup(bookHash, emptyUri);
      await file!.writeAsBytes(const <int>[]);
    });
    await pumpFlow(emptySrc, const ValueKey('flow-empty'));
    await _pumpUntil(
      tester,
      () => find.byType(RawImage).evaluate().isNotEmpty,
      attempts: 100,
    );
    expect(find.byType(RawImage), findsOneWidget, reason: '空 pin 应回退 ensure 并成功渲染');
    expect(fetchCalls, 2, reason: '空文件视作未命中，回退 ensure 取图');
    expect(
      await tester.runAsync(() => pinnedBytes(emptyUri)),
      _testPng,
      reason: 'ensure 成功后应覆盖修复空 pin',
    );

    // 修复后的 pin 再次进入阅读页时直接命中，不再触发取图。
    await pumpFlow(corruptedSrc, const ValueKey('flow-repaired'));
    await _pumpUntil(
      tester,
      () => find.byType(RawImage).evaluate().isNotEmpty,
      attempts: 100,
    );
    expect(find.byType(RawImage), findsOneWidget);
    expect(fetchCalls, 2, reason: '修复后的合法 pin 应直接命中，不再调用 ensure');
  });

  testWidgets('重试时负缓存绕过只对本次取图生效一次', (tester) async {
    final temp = Directory.systemTemp.createTempSync('legado_reader_retry_');
    addTearDown(() {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });
    final offline = ReaderImageOfflineStore(
      rootDir: Directory('${temp.path}${Platform.pathSeparator}pinned'),
    );
    final cache = ReaderImageCache(
      rootDir: Directory('${temp.path}${Platform.pathSeparator}cache'),
    );
    var fetchCalls = 0;
    final service = ReaderImageService(
      evictableCache: cache,
      offlineStore: offline,
      fetcher: (uri, headers) async {
        fetchCalls++;
        return ImageFetchResponse.http(404, 'Not Found');
      },
      sleep: (_) async {},
    );
    const src = 'https://pics.example/missing.png';
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await _pumpReader(
      tester,
      Scaffold(
        body: ReaderImageFlow(
          chapter: const ChapterText(
            title: '重试',
            content: '',
            fromCache: true,
            blocks: [
              ContentBlock(type: ContentBlock.typeImage, src: src, alt: '缺图'),
            ],
          ),
          settings: ReaderSettings.moduDefaults,
          paper: ReaderPaper.white,
          controller: scroll,
          initialFraction: 0,
          zoom: 1,
          brightness: 1,
          imageService: service,
          bookId: 'image-book',
          onPositionChanged: (_) {},
          onZoomChanged: (_) {},
        ),
      ),
    );
    await _pumpUntil(
      tester,
      () => find.text('图片加载失败').evaluate().isNotEmpty,
      attempts: 100,
    );
    expect(find.text('图片加载失败'), findsOneWidget);
    expect(fetchCalls, 1, reason: '首次取图 404 记入负缓存');
    expect(service.negativeCacheLength, 1);

    // 重试：负缓存绕过只生效一次，恰好再发起一次网络请求（仍 404）。
    await tester.tap(find.text('重试'));
    await tester.pump();
    await _pumpUntil(tester, () => fetchCalls == 2, attempts: 100);
    expect(fetchCalls, 2, reason: '重试绕过负缓存一次，再发起一次请求');
    await _pumpUntil(
      tester,
      () => find.text('图片加载失败').evaluate().isNotEmpty,
      attempts: 100,
    );
    expect(find.text('图片加载失败'), findsOneWidget);
    expect(service.negativeCacheLength, 1);

    // 第二次重试同样只放行一次；失败后不重复取图，负缓存继续拦截。
    await tester.tap(find.text('重试'));
    await tester.pump();
    await _pumpUntil(tester, () => fetchCalls == 3, attempts: 100);
    expect(fetchCalls, 3);
    await _pumpUntil(
      tester,
      () => find.text('图片加载失败').evaluate().isNotEmpty,
      attempts: 100,
    );
    await tester.pump(const Duration(seconds: 1));
    expect(fetchCalls, 3, reason: '负缓存绕过只对一次取图生效，失败后继续被负缓存拦截');
  });

  testWidgets('ReaderPage 注入 imageService 时复用其可淘汰缓存', (tester) async {
    final temp = Directory.systemTemp.createTempSync('legado_reader_cache_reuse_');
    addTearDown(() {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });
    final cache = ReaderImageCache(
      rootDir: Directory('${temp.path}${Platform.pathSeparator}cache'),
    );
    final service = ReaderImageService(
      evictableCache: cache,
      offlineStore: ReaderImageOfflineStore(
        rootDir: Directory('${temp.path}${Platform.pathSeparator}pinned'),
      ),
    );
    final controller = _controller(_FixtureRepository());
    await _pumpReader(
      tester,
      ReaderPage(
        book: _book,
        controller: controller,
        imageLoader: (_) => _PendingImage()..complete(),
        imageService: service,
      ),
    );
    await tester.pumpAndSettle();
    final flow = tester.widget<ReaderImageFlow>(find.byType(ReaderImageFlow));
    expect(flow.imageService, same(service));
    expect(
      flow.imageCache,
      same(service.evictableCache),
      reason: 'ReaderPage 应复用统一图片服务的可淘汰缓存，而不是自建第二份',
    );
  });

  testWidgets('ReaderPage 的书源地址取 bookSourceUrl 而非来源键 sourceKey', (tester) async {
    final repository = _FixtureRepository(
      source: const BookSource(
        bookSourceUrl: 'https://book.example',
        bookSourceName: '海图书房',
        bookSourceType: bookSourceTypeImage,
        header: '{"Cookie": "token=1"}',
      ),
    );
    final controller = _controller(repository);
    await _pumpReader(
      tester,
      ReaderPage(
        book: _book.copyWith(sourceUrl: 'internal-source-key'),
        controller: controller,
        imageLoader: (_) => _PendingImage()..complete(),
      ),
    );
    await tester.pumpAndSettle();
    final flow = tester.widget<ReaderImageFlow>(find.byType(ReaderImageFlow));
    expect(flow.sourceUrl, 'https://book.example');
    expect(flow.sourceHost, 'book.example');
    expect(flow.sourceHeaders?['Cookie'], 'token=1');
  });
}

/// 内存图片缓存：不触碰磁盘，供下载流程测试在 fake async 下即时完成。
class _MemoryImageCache extends ReaderImageCache {
  final Map<String, List<int>> stored = <String, List<int>>{};

  @override
  Future<File> put(Uri url, List<int> bytes) async {
    stored[url.toString()] = List<int>.of(bytes);
    return File('memory-cache${url.path}');
  }

  @override
  Future<File?> lookup(Uri url) async => stored.containsKey(url.toString())
      ? File('memory-cache${url.path}')
      : null;
}
