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

// 多角色朗读 C2：正文当前句高亮、角色着色 castTint、小进度行替换与自动翻页。
// 全程离线；开始朗读后立刻暂停，冻结当前句并取消静音跟读定时器。

const Size _phoneSize = Size(390, 844);
const Size _desktopSize = Size(1280, 800);

const ValueKey<String> _speechButtonKey = ValueKey('reader-speech-button');
const ValueKey<String> _playKey = ValueKey('speech-play-button');
const ValueKey<String> _pauseKey = ValueKey('speech-pause-button');
const ValueKey<String> _nextKey = ValueKey('speech-next-button');
const ValueKey<String> _stopKey = ValueKey('speech-stop-button');
const ValueKey<String> _smallTitleKey = ValueKey(
  'reader-small-progress-title',
);

const _source = BookSource(
  bookSourceUrl: 'https://reading.example',
  bookSourceName: '朗读正文源',
  searchUrl: '/search?q={{key}}',
  ruleSearch: BookListRule(bookList: 'books'),
);

const _chapters = <ChapterInfo>[
  ChapterInfo(title: '第一章 灯下', url: 'chapter/1'),
  ChapterInfo(title: '第二章 远行', url: 'chapter/2'),
];

const _book = BookshelfBook(
  id: 'speech-reading-shelf-id',
  title: '朗读正文',
  author: '林舟',
  origin: BookOrigin.network,
  sourceUrl: 'https://reading.example',
  sourceName: '朗读正文源',
  bookUrl: 'https://reading.example/book/1',
);

/// 两段：第一段旁白 + 张三对白，第二段旁白 + 李四对白，第三句纯旁白。
const String _shortContent =
    '张三说道：“你来了。”\n李四笑道：“走吧。”\n窗外起了风，檐下的铃铛轻轻响。';

/// 多页长章：每段「张三说道：」+ 对白，共 [count] 段。
String _longContent(int count) {
  final buffer = StringBuffer();
  for (var i = 0; i < count; i++) {
    if (i > 0) buffer.write('\n');
    buffer.write(
      '张三说道：“第${i + 1}句，灯影在窗棂上轻轻晃了一下，'
      '檐下的风铃也跟着响了起来，远处的船笛声一阵阵传来。”',
    );
  }
  return buffer.toString();
}

class _ReadingContent extends ReaderContentRepository {
  _ReadingContent(
    InMemoryReaderStorage storage,
    AppServices services,
    this.contents,
  ) : super(storage: storage, services: services);

  final List<String> contents;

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
      content: contents[index % contents.length],
      fromCache: true,
    );
  }
}

class _ReadingController extends ReaderController {
  _ReadingController(
    InMemoryReaderStorage storage,
    AppServices services,
    this._repository,
  ) : super(
        storage: storage,
        services: services,
        progressSaveDebounce: const Duration(milliseconds: 1),
      );

  final _ReadingContent _repository;

  @override
  ReaderContentRepository get content => _repository;
}

Future<ReaderController> _pumpReader(
  WidgetTester tester, {
  required Size size,
  String content = _shortContent,
  String? secondContent,
  bool castTint = false,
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

  final controller = _ReadingController(
    storage,
    services,
    _ReadingContent(storage, services, <String>[
      content,
      secondContent ?? content,
    ]),
  );
  addTearDown(controller.dispose);
  await controller.load();
  if (castTint) {
    await controller.updateSettings(
      controller.settings.copyWith(castTint: true),
    );
  }
  await tester.pumpWidget(
    MaterialApp(
      theme: buildModuTheme(),
      home: ReaderPage(book: _book, controller: controller),
    ),
  );
  await tester.pumpAndSettle();
  return controller;
}

/// 打开面板并开始朗读，探测结束后立即暂停（冻结在第 1 句并取消静音 timer）。
Future<void> _startAndPause(WidgetTester tester) async {
  await tester.tap(find.byKey(_speechButtonKey));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(_playKey));
  await tester.pump();
  for (var i = 0; i < 90; i++) {
    if (find.byKey(_pauseKey).evaluate().isNotEmpty) break;
    await tester.pump(const Duration(milliseconds: 50));
  }
  expect(find.byKey(_pauseKey), findsOneWidget, reason: '朗读应进入 playing');
  await tester.tap(find.byKey(_pauseKey));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 10));
}

/// 暂停状态点「下一句」，进入 playing 后立即暂停。
Future<void> _nextAndPause(WidgetTester tester) async {
  await tester.tap(find.byKey(_nextKey));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 5));
  if (find.byKey(_pauseKey).evaluate().isNotEmpty) {
    await tester.tap(find.byKey(_pauseKey));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 5));
  }
}

Future<void> _stopSpeech(WidgetTester tester) async {
  await tester.tap(find.byKey(_stopKey));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 10));
}

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
}

/// 收集当前树中所有 Text.rich 的 span 样式（不含根 Text.style）。
Iterable<TextSpan> _richSpans(WidgetTester tester) sync* {
  final texts = tester.widgetList<Text>(find.byType(Text));
  for (final text in texts) {
    final span = text.textSpan;
    if (span == null) continue;
    yield* _flatten(span);
  }
}

Iterable<TextSpan> _flatten(InlineSpan span) sync* {
  if (span is TextSpan) {
    yield span;
    final children = span.children;
    if (children != null) {
      for (final child in children) {
        yield* _flatten(child);
      }
    }
  }
}

bool _hasBackgroundSpan(WidgetTester tester) {
  return _richSpans(
    tester,
  ).any((span) => span.style?.backgroundColor != null && (span.text ?? '').isNotEmpty);
}

bool _hasForegroundSpan(WidgetTester tester, String fragment) {
  return _richSpans(tester).any(
    (span) =>
        span.style?.color != null &&
        (span.text ?? '').contains(fragment),
  );
}

String? _highlightedText(WidgetTester tester) {
  for (final span in _richSpans(tester)) {
    if (span.style?.backgroundColor != null && (span.text ?? '').isNotEmpty) {
      return span.text;
    }
  }
  return null;
}

String? _pagedLabel(WidgetTester tester) {
  final pattern = RegExp(r'^第 (\d+)/(\d+) 页 · 第 (\d+)/(\d+) 章$');
  for (final text in tester.widgetList<Text>(
    find.descendant(
      of: find.byType(ReaderPage),
      matching: find.byType(Text),
    ),
  )) {
    final value = text.data ?? '';
    if (pattern.hasMatch(value)) return value;
  }
  return null;
}

int _currentPage(WidgetTester tester) {
  final label = _pagedLabel(tester) ?? '';
  final match = RegExp(r'^第 (\d+)/').firstMatch(label);
  expect(match, isNotNull, reason: '应能读到分页底栏页码，实际：$label');
  return int.parse(match!.group(1)!);
}

void main() {
  testWidgets('分页：朗读时小进度行显示角色名与节选，当前句高亮，停止后恢复', (tester) async {
    await _pumpReader(tester, size: _phoneSize);
    final initialTitle = tester
        .widget<Text>(find.byKey(_smallTitleKey))
        .data;
    expect(initialTitle, _chapters[0].title, reason: '未朗读时小进度行显示章节名');
    expect(_hasBackgroundSpan(tester), isFalse, reason: '未朗读时正文无高亮 span');

    await _startAndPause(tester);
    // 第 1 句是旁白，推进到第 2 句对白（张三）。
    await _nextAndPause(tester);

    final title = tester.widget<Text>(find.byKey(_smallTitleKey)).data ?? '';
    expect(title, contains('张三'), reason: '小进度行应显示角色名');
    expect(title, contains('·'), reason: '角色名与节选之间用 · 分隔');
    expect(title, contains('你来了'), reason: '小进度行应显示当前句节选');
    expect(find.byKey(_smallTitleKey), findsOneWidget);

    expect(_hasBackgroundSpan(tester), isTrue, reason: '当前句应出现带 backgroundColor 的高亮 span');
    final highlighted = _highlightedText(tester) ?? '';
    expect(highlighted, contains('你来了'), reason: '高亮 span 应覆盖当前句');

    // 暂停保留高亮；继续后的当前句仍是这一句。
    expect(find.byKey(ValueKey<String>('speech-resume-button')), findsOneWidget);

    await _stopSpeech(tester);
    expect(
      tester.widget<Text>(find.byKey(_smallTitleKey)).data,
      _chapters[0].title,
      reason: '停止后小进度行恢复章节名',
    );
    expect(_hasBackgroundSpan(tester), isFalse, reason: '停止后清除高亮');

    await _unmount(tester);
  });

  testWidgets('分页：castTint 开启时对白 span 带角色色，关闭时无角色色', (tester) async {
    await _pumpReader(tester, size: _phoneSize, castTint: true);
    await _startAndPause(tester);
    await _nextAndPause(tester); // 第 2 句：张三的对白

    expect(
      _hasForegroundSpan(tester, '你来了'),
      isTrue,
      reason: '开启角色着色后对白 span 应带 color',
    );
    final tinted = _richSpans(tester).firstWhere(
      (span) =>
          span.style?.color != null &&
          (span.text ?? '').contains('你来了'),
    );
    // 张三在名册第 0 位：浅色主题取调色板首色 #8F4229。
    expect(tinted.style!.color, const Color(0xFF8F4229));

    await _unmount(tester);
  });

  testWidgets('分页：castTint 关闭时正文 span 无角色色', (tester) async {
    await _pumpReader(tester, size: _phoneSize);
    await _startAndPause(tester);
    await _nextAndPause(tester);

    expect(
      _richSpans(tester).any((span) => span.style?.color != null),
      isFalse,
      reason: '关闭角色着色时不应给 span 设置 color',
    );
    expect(_hasBackgroundSpan(tester), isTrue, reason: '高亮仍应生效');

    await _unmount(tester);
  });

  testWidgets('分页：当前句推进跨页时自动跳到对应页', (tester) async {
    await _pumpReader(
      tester,
      size: _phoneSize,
      content: _longContent(12),
    );
    expect(_currentPage(tester), 1);
    await _startAndPause(tester);

    var flipped = false;
    for (var step = 0; step < 60; step++) {
      await _nextAndPause(tester);
      final page = _currentPage(tester);
      if (page > 1) {
        flipped = true;
        break;
      }
    }
    expect(flipped, isTrue, reason: '当前句推进到后页句子后应自动翻页');
    expect(_hasBackgroundSpan(tester), isTrue, reason: '翻页后新页应渲染当前句高亮');

    await _unmount(tester);
  });

  testWidgets('滚动：当前句高亮 span 生效且保留原段落样式', (tester) async {
    await _pumpReader(
      tester,
      size: _desktopSize,
      content: _longContent(12),
    );
    await _startAndPause(tester);
    expect(_hasBackgroundSpan(tester), isTrue, reason: '滚动模式当前句应出现高亮 span');
    // 高亮 span 只带 backgroundColor，不改字号/字重/行高（首段首字放大的 span 除外）。
    final highlighted = _richSpans(tester)
        .where(
          (span) =>
              span.style?.backgroundColor != null &&
              (span.text ?? '').isNotEmpty,
        )
        .toList();
    expect(highlighted, isNotEmpty);
    final plain = highlighted
        .where(
          (span) =>
              span.style!.fontSize == null &&
              span.style!.fontWeight == null &&
              span.style!.height == null,
        )
        .toList();
    expect(plain, isNotEmpty, reason: '普通高亮 span 不应携带字号/字重/行高');

    await _unmount(tester);
  });

  testWidgets('分页：castTint 开启但未点朗读时对白已带角色色', (tester) async {
    await _pumpReader(tester, size: _phoneSize, castTint: true);

    expect(_hasBackgroundSpan(tester), isFalse, reason: '未朗读时没有当前句高亮');
    expect(
      _hasForegroundSpan(tester, '你来了'),
      isTrue,
      reason: '未朗读也应对当前章对白着色（页面展示段）',
    );
    final tinted = _richSpans(tester).firstWhere(
      (span) =>
          span.style?.color != null && (span.text ?? '').contains('你来了'),
    );
    // 名册为空时页面分析把「张三」推断为第 0 位角色，颜色与朗读中一致。
    expect(tinted.style!.color, const Color(0xFF8F4229));

    await _unmount(tester);
  });

  testWidgets('分页：切到纯旁白新章后不沿用旧章角色色', (tester) async {
    await _pumpReader(
      tester,
      size: _phoneSize,
      castTint: true,
      secondContent: '窗外起了风，檐下的铃铛轻轻响。',
    );
    expect(
      _hasForegroundSpan(tester, '你来了'),
      isTrue,
      reason: '第一章未朗读时对白已着色',
    );

    await tester.tap(find.text('下一章'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('你来了'),
      findsNothing,
      reason: '应已切到第二章',
    );
    expect(
      _richSpans(tester).any((span) => span.style?.color != null),
      isFalse,
      reason: '新章纯旁白不应带旧章角色色或旧偏移着色',
    );

    await _unmount(tester);
  });

  testWidgets('面板：本章没有对白时给出提示且禁用改派下拉', (tester) async {
    await _pumpReader(
      tester,
      size: _phoneSize,
      content: '窗外起了风，檐下的铃铛轻轻响。',
    );
    await _startAndPause(tester);

    expect(
      find.byKey(const ValueKey<String>('speech-current-no-dialogue')),
      findsOneWidget,
      reason: '整章无对白时应提示「本章没有检测到对白」',
    );
    final dropdown = tester.widget<DropdownButton<String>>(
      find.byKey(const ValueKey<String>('speech-assign-dropdown')),
    );
    expect(dropdown.onChanged, isNull, reason: '无对白时禁用「改派这句」下拉');

    await _unmount(tester);
  });
}
