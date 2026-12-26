/// 离线图文链路回归：禁止用预造缓存或覆盖 `loadChapter` 绕过真实解析与缓存。
///
/// 链路：类型 2 书源 + `ruleToc`/`ruleContent` → 真实 `DefaultRuleEngine`
/// 与 `SourceParser.content` → `ReaderContentRepository` 写缓存 →
/// `ReaderPage`/`ReaderImageFlow` 按块顺序显示文字与图片 →
/// 新实例在断网 fake transport 下从缓存回读同一图文顺序。
library;

import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/legado_core.dart';
import 'package:legado_cross/features/reader/data/reader_controller.dart';
import 'package:legado_cross/features/reader/data/reader_models.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/features/reader/presentation/image_reader_page.dart';
import 'package:legado_cross/features/reader/presentation/reader_page.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/parser/parser_test_support.dart';

const String _sourceUrl = 'https://pics.test';
const String _bookUrl = 'https://pics.test/book/1';
const String _tocUrl = 'https://pics.test/book/1/toc';
const String _chapterUrl = 'https://pics.test/c/1';

const String _textOne = '潮声从礁石后传来';
const String _textTwo = '灯塔在雾里亮起';
const String _textThree = '船队缓缓归航';

const List<String> _expectedTypes = <String>[
  'text',
  'image',
  'text',
  'image',
  'text',
];

/// 目录页：真实 `ruleToc`（`li.chapter` + `a@text` + `a@href`）可解析。
const String _tocHtml = '''
<html><body><ul class="chapters">
<li class="chapter"><a href="/c/1">第 1 话 海边</a></li>
</ul></body></html>
''';

/// 章节页：真实 `ruleContent.content`（`id.comic@html`）取到的正文 HTML，
/// 段落文字与相对路径图片交替排列。
const String _chapterHtml =
    '''
<html><body><div id="comic">
<p>$_textOne。</p>
<img src="art/p1.png" alt="海图一">
<p>$_textTwo。</p>
<img src="art/p2.png" alt="海图二">
<p>$_textThree。</p>
</div></body></html>
''';

BookSource _imageSource() => BookSource.fromJson(<String, dynamic>{
  'bookSourceUrl': _sourceUrl,
  'bookSourceName': '海图书房',
  'bookSourceType': 2,
  'ruleToc': <String, dynamic>{
    'chapterList': 'li.chapter@html',
    'chapterName': 'a@text',
    'chapterUrl': 'a@href',
  },
  'ruleContent': <String, dynamic>{'content': 'id.comic@html'},
});

BookshelfBook _imageBook() => BookshelfBook(
  id: BookshelfBook.networkId(_sourceUrl, _bookUrl),
  title: '海边画册',
  author: '林舟',
  origin: BookOrigin.network,
  sourceUrl: _sourceUrl,
  sourceName: '海图书房',
  bookUrl: _bookUrl,
  tocUrl: _tocUrl,
  addedAt: DateTime(2026, 12, 25),
);

AppServices _services(FakeSourceHttpClient http) {
  final services = createDefaultAppServices(
    repository: InMemoryBookSourceRepository(
      initialSources: <BookSource>[_imageSource()],
    ),
    innerHttpClient: http,
  );
  addTearDown(services.close);
  return services;
}

/// 第一段链路：静态 HTML 由离线 fake transport 返回。
FakeSourceHttpClient _onlineHttp() => FakeSourceHttpClient(<String, Object>{
  _tocUrl: _tocHtml,
  _chapterUrl: _chapterHtml,
});

/// 断网 fake：任何请求都会抛异常，并记录在 [FakeSourceHttpClient.requests]。
FakeSourceHttpClient _offlineHttp() => FakeSourceHttpClient(<String, Object>{
  _tocUrl: StateError('网络已断开'),
  _chapterUrl: StateError('网络已断开'),
});

ReaderController _controller(ReaderStorage storage, AppServices services) {
  final controller = ReaderController(
    storage: storage,
    services: services,
    progressSaveDebounce: const Duration(milliseconds: 1),
  );
  addTearDown(controller.dispose);
  return controller;
}

/// 同步可用的测试图片，避免依赖真实解码器，同时产出可见的 `RawImage`。
class _SyncImage extends ImageProvider<_SyncImage> {
  @override
  Future<_SyncImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<_SyncImage>(this);

  @override
  ImageStreamCompleter loadImage(_SyncImage key, ImageDecoderCallback decode) =>
      OneFrameImageStreamCompleter(SynchronousFuture<ImageInfo>(_frame()));

  static ImageInfo _frame() {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawPaint(ui.Paint()..color = const Color(0xff275044));
    final picture = recorder.endRecording();
    final image = picture.toImageSync(3, 4);
    picture.dispose();
    return ImageInfo(image: image);
  }
}

Future<void> _pumpReader(WidgetTester tester, ReaderPage reader) async {
  tester.view.physicalSize = const Size(390, 844);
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

/// 把图文流滚到卷末，确保后续图片都进入加载队列并完成。
Future<void> _scrollToEnd(WidgetTester tester) async {
  final scroll = tester
      .widget<SingleChildScrollView>(
        find.byKey(const ValueKey('reader-image-scroll')),
      )
      .controller!;
  scroll.jumpTo(scroll.position.maxScrollExtent);
  await tester.pumpAndSettle();
}

Future<void> _expectFlowMatchesBlocks(WidgetTester tester) async {
  expect(find.byType(ReaderImageFlow), findsOneWidget);
  await _scrollToEnd(tester);
  expect(find.byType(RawImage), findsNWidgets(2));
  expect(find.textContaining(_textOne), findsOneWidget);
  expect(find.textContaining(_textTwo), findsOneWidget);
  expect(find.textContaining(_textThree), findsOneWidget);

  for (var index = 1; index < _expectedTypes.length; index++) {
    final previous = tester.getTopLeft(_block(index - 1)).dy;
    final current = tester.getTopLeft(_block(index)).dy;
    expect(
      current,
      greaterThan(previous),
      reason: '块 $index 应在块 ${index - 1} 之后',
    );
  }
  expect(
    find.descendant(of: _block(0), matching: find.textContaining(_textOne)),
    findsOneWidget,
  );
  expect(
    find.descendant(of: _block(1), matching: find.byType(RawImage)),
    findsOneWidget,
  );
  expect(
    find.descendant(of: _block(2), matching: find.textContaining(_textTwo)),
    findsOneWidget,
  );
  expect(
    find.descendant(of: _block(3), matching: find.byType(RawImage)),
    findsOneWidget,
  );
  expect(
    find.descendant(of: _block(4), matching: find.textContaining(_textThree)),
    findsOneWidget,
  );
}

void _expectBlocks(ChapterText chapter) {
  expect(chapter.hasBlocks, isTrue, reason: '章节应产出有序图文块');
  expect(chapter.blocks.map((block) => block.type).toList(), _expectedTypes);
  expect(chapter.blocks[0].text, contains(_textOne));
  expect(chapter.blocks[1].src, endsWith('art/p1.png'));
  expect(chapter.blocks[2].text, contains(_textTwo));
  expect(chapter.blocks[3].src, endsWith('art/p2.png'));
  expect(chapter.blocks[4].text, contains(_textThree));
}

void main() {
  test('真实解析写缓存后，新实例可在断网 fake 下回读同一图文块顺序', () async {
    final storage = InMemoryReaderStorage();
    final online = _services(_onlineHttp());
    final book = _imageBook();
    final first = _controller(storage, online);
    await first.load();

    final firstToc = await first.content.loadToc(book);
    expect(firstToc.single.title, '第 1 话 海边');
    final fetched = await first.content.loadChapter(book, 0);
    expect(fetched.fromCache, isFalse);
    _expectBlocks(fetched);

    expect(await first.content.cachedChapterIndexes(book.id), <int>{0});
    expect(await first.content.cachedChapterCount(book), 1);

    final offlineHttp = _offlineHttp();
    final offline = _services(offlineHttp);
    final reloaded = _controller(storage, offline);
    await reloaded.load();

    final cachedToc = await reloaded.content.loadToc(book);
    expect(cachedToc.single.title, '第 1 话 海边');
    final cached = await reloaded.content.loadChapter(book, 0);
    expect(cached.fromCache, isTrue);
    expect(cached.title, '第 1 话 海边');
    _expectBlocks(cached);
    expect(offlineHttp.requests, isEmpty, reason: '缓存命中时不应发起任何网络请求');
  });

  testWidgets('类型 2 书源经真实解析进入 ReaderImageFlow，缓存后新实例断网回读', (tester) async {
    final storage = InMemoryReaderStorage();
    final book = _imageBook();

    final onlineHttp = _onlineHttp();
    final controller = _controller(storage, _services(onlineHttp));
    await controller.load();
    final requested = <String>[];
    await _pumpReader(
      tester,
      ReaderPage(
        book: book,
        controller: controller,
        imageLoader: (block) {
          requested.add(block.src);
          return _SyncImage();
        },
      ),
    );
    await tester.pumpAndSettle();

    await _expectFlowMatchesBlocks(tester);
    expect(requested, hasLength(2));
    expect(requested[0], endsWith('art/p1.png'));
    expect(requested[1], endsWith('art/p2.png'));
    expect(onlineHttp.requests, isNotEmpty, reason: '首轮应经 fake transport 真实抓取');

    final offlineHttp = _offlineHttp();
    final reloaded = _controller(storage, _services(offlineHttp));
    await reloaded.load();
    final cached = await reloaded.content.loadChapter(book, 0);
    expect(cached.fromCache, isTrue);
    _expectBlocks(cached);

    final offlineRequested = <String>[];
    await _pumpReader(
      tester,
      ReaderPage(
        book: book,
        controller: reloaded,
        imageLoader: (block) {
          offlineRequested.add(block.src);
          return _SyncImage();
        },
      ),
    );
    await tester.pumpAndSettle();

    await _expectFlowMatchesBlocks(tester);
    expect(offlineRequested, hasLength(2));
    expect(offlineRequested[0], endsWith('art/p1.png'));
    expect(offlineRequested[1], endsWith('art/p2.png'));
    expect(offlineHttp.requests, isEmpty, reason: '新实例应从缓存回读，不访问网络');
  });
}
