import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/data/reader_content_repository.dart';
import 'package:legado_cross/features/reader/data/reader_models.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/features/reader/presentation/reader_download_sheet.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:legado_cross/services/reader_download/reader_download_bridge.dart';
import 'package:legado_cross/services/reader_download/reader_download_manager.dart';
import 'package:legado_cross/services/reader_download/reader_download_models.dart';
import 'package:legado_cross/services/reader_download/reader_download_store.dart';
import 'package:material_ui/material_ui.dart';

// 整本下载面板：展示书名 / 状态 / 已缓存章节数 / 进度条 / 失败章节数，
// 按钮按状态启用；全部通过真实 ReaderDownloadManager 驱动，离线、不触网。

const _book = BookshelfBook(
  id: 'download-sheet-book',
  title: '雾港来信',
  author: '林舟',
  origin: BookOrigin.network,
  sourceUrl: 'https://text.test',
  sourceName: '松窗书房',
  bookUrl: 'https://text.test/book/1',
);

const ValueKey<String> _statusKey = ValueKey<String>('reader-download-status');
const ValueKey<String> _cachedKey = ValueKey<String>('reader-download-cached');
const ValueKey<String> _errorsKey = ValueKey<String>('reader-download-errors');
const ValueKey<String> _progressKey = ValueKey<String>(
  'reader-download-progress',
);
const ValueKey<String> _startKey = ValueKey<String>('reader-download-start');
const ValueKey<String> _pauseKey = ValueKey<String>('reader-download-pause');
const ValueKey<String> _resumeKey = ValueKey<String>('reader-download-resume');
const ValueKey<String> _cancelKey = ValueKey<String>('reader-download-cancel');

/// 可控的目录 / 章节替身：4 章，记录已抓取章节，可按章节失败或挂起。
class _SheetContent extends ReaderContentRepository {
  _SheetContent({
    Set<int> cached = const <int>{},
    this.failing = const <int>{},
    this.gate,
    this.tocFails = false,
  }) : _cached = <int>{...cached},
       super(storage: InMemoryReaderStorage());

  static const List<String> titles = <String>['第 1 章', '第 2 章', '第 3 章', '第 4 章'];

  final Set<int> _cached;
  final Set<int> failing;
  final Completer<void>? gate;
  bool tocFails;
  final List<int> loaded = <int>[];

  @override
  Future<List<ChapterInfo>> loadTocFor(ContentBookRef ref) async {
    if (tocFails) throw const ReaderLoadException('目录加载失败');
    return [
      for (var index = 0; index < titles.length; index++)
        ChapterInfo(title: titles[index], url: 'https://text.test/c/$index'),
    ];
  }

  @override
  Future<Set<int>> cachedChapterIndexes(String bookId) async =>
      Set<int>.of(_cached);

  @override
  Future<ChapterText> loadChapterFor(ContentBookRef ref, int index) async {
    loaded.add(index);
    final pending = gate;
    if (pending != null) await pending.future;
    if (failing.contains(index)) {
      throw const ReaderLoadException('抓取失败');
    }
    _cached.add(index);
    return ChapterText(
      title: titles[index],
      content: '正文：第 ${index + 1} 章',
      fromCache: false,
    );
  }
}

/// 管理器操作抛错的替身：面板的 fire-and-forget 调用必须吞掉异常。
class _ThrowingManager extends ReaderDownloadManager {
  _ThrowingManager(_SheetContent content)
    : super(
        content: content,
        store: ReaderDownloadStore(storage: InMemoryReaderStorage()),
        bridge: ReaderDownloadBridge(platform: TargetPlatform.linux),
      );

  @override
  Future<void> start(BookshelfBook book) async {
    throw StateError('管理器操作抛错');
  }
}

ReaderDownloadManager _makeManager(_SheetContent content) {
  final manager = ReaderDownloadManager(
    content: content,
    store: ReaderDownloadStore(storage: InMemoryReaderStorage()),
    bridge: ReaderDownloadBridge(platform: TargetPlatform.linux),
  );
  addTearDown(manager.dispose);
  return manager;
}

Future<void> _pumpSheet(
  WidgetTester tester,
  ReaderDownloadManager manager, {
  BookshelfBook book = _book,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 844);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildModuTheme(),
      home: Scaffold(
        body: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: ReaderDownloadSheet(manager: manager, book: book),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

bool _enabled(WidgetTester tester, Key key) =>
    tester.widget<ButtonStyleButton>(find.byKey(key)).onPressed != null;

double? _progressValue(WidgetTester tester) =>
    tester.widget<LinearProgressIndicator>(
      find.byKey(_progressKey),
    ).value;

void main() {
  testWidgets('未开始：显示书名与零进度，仅「开始」可用', (tester) async {
    final manager = _makeManager(_SheetContent());
    await _pumpSheet(tester, manager);

    expect(find.text('整本下载'), findsOneWidget);
    expect(find.text(_book.title), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(_statusKey)).data, '未开始');
    expect(tester.widget<Text>(find.byKey(_cachedKey)).data, '已缓存 0/0 章');
    expect(tester.widget<Text>(find.byKey(_errorsKey)).data, '失败章节：0');
    expect(_progressValue(tester), 0);
    expect(_enabled(tester, _startKey), isTrue);
    expect(_enabled(tester, _pauseKey), isFalse);
    expect(_enabled(tester, _resumeKey), isFalse);
    expect(_enabled(tester, _cancelKey), isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('点击开始进入下载中：暂停/取消可用，完成后显示 4/4 与 100%', (tester) async {
    final gate = Completer<void>();
    final content = _SheetContent(gate: gate);
    final manager = _makeManager(content);
    await _pumpSheet(tester, manager);

    await tester.tap(find.byKey(_startKey));
    await tester.pump();
    expect(tester.widget<Text>(find.byKey(_statusKey)).data, '下载中');
    expect(find.byKey(const ValueKey<String>('reader-download-current')), findsOneWidget);
    expect(find.text('正在缓存第 1 章'), findsOneWidget);
    expect(_enabled(tester, _startKey), isFalse);
    expect(_enabled(tester, _pauseKey), isTrue);
    expect(_enabled(tester, _resumeKey), isFalse);
    expect(_enabled(tester, _cancelKey), isTrue);
    expect(content.loaded, <int>[0]);

    gate.complete();
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(find.byKey(_statusKey)).data, '下载完成');
    expect(tester.widget<Text>(find.byKey(_cachedKey)).data, '已缓存 4/4 章');
    expect(tester.widget<Text>(find.byKey(_errorsKey)).data, '失败章节：0');
    expect(
      tester.widget<Text>(find.byKey(const ValueKey<String>('reader-download-percent'))).data,
      '100%',
    );
    expect(_progressValue(tester), 1);
    expect(_enabled(tester, _startKey), isTrue);
    expect(_enabled(tester, _pauseKey), isFalse);
    expect(_enabled(tester, _resumeKey), isFalse);
    expect(_enabled(tester, _cancelKey), isFalse);
    expect(content.loaded, <int>[0, 1, 2, 3]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('暂停后保留已缓存章节，点击继续补完剩余章节', (tester) async {
    final gate = Completer<void>();
    final content = _SheetContent(gate: gate);
    final manager = _makeManager(content);
    await _pumpSheet(tester, manager);

    await tester.tap(find.byKey(_startKey));
    await tester.pump();
    await tester.tap(find.byKey(_pauseKey));
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(find.byKey(_statusKey)).data, '已暂停');
    expect(_enabled(tester, _startKey), isFalse);
    expect(_enabled(tester, _pauseKey), isFalse);
    expect(_enabled(tester, _resumeKey), isTrue);
    expect(_enabled(tester, _cancelKey), isTrue);

    // 在飞章节完成后才真正停下：已缓存保留为 1 章，状态仍是暂停。
    gate.complete();
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(find.byKey(_statusKey)).data, '已暂停');
    expect(tester.widget<Text>(find.byKey(_cachedKey)).data, '已缓存 1/4 章');
    expect(content.loaded, <int>[0]);

    await tester.tap(find.byKey(_resumeKey));
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(find.byKey(_statusKey)).data, '下载完成');
    expect(tester.widget<Text>(find.byKey(_cachedKey)).data, '已缓存 4/4 章');
    expect(content.loaded, <int>[0, 1, 2, 3]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('取消立刻进入已取消，不清理已缓存章节，开始可重新下载', (tester) async {
    final gate = Completer<void>();
    final content = _SheetContent(gate: gate);
    final manager = _makeManager(content);
    await _pumpSheet(tester, manager);

    await tester.tap(find.byKey(_startKey));
    await tester.pump();
    await tester.tap(find.byKey(_cancelKey));
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(find.byKey(_statusKey)).data, '已取消');
    expect(_enabled(tester, _startKey), isTrue);
    expect(_enabled(tester, _pauseKey), isFalse);
    expect(_enabled(tester, _resumeKey), isFalse);
    expect(_enabled(tester, _cancelKey), isFalse);

    gate.complete();
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(find.byKey(_statusKey)).data, '已取消');
    expect(tester.widget<Text>(find.byKey(_cachedKey)).data, '已缓存 1/4 章');
    expect(content.loaded, <int>[0]);

    await tester.tap(find.byKey(_startKey));
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(find.byKey(_statusKey)).data, '下载完成');
    expect(tester.widget<Text>(find.byKey(_cachedKey)).data, '已缓存 4/4 章');
    expect(content.loaded, <int>[0, 1, 2, 3]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('恢复出的暂停态显示缓存进度与失败章节数，继续补齐后终态为下载完成', (tester) async {
    final content = _SheetContent(cached: const <int>{0, 1});
    final storage = InMemoryReaderStorage();
    final store = ReaderDownloadStore(storage: storage);
    await store.save(
      ReaderDownloadProgress(
        bookId: _book.id,
        total: 4,
        done: 2,
        errorCount: 1,
        status: ReaderDownloadStatus.paused,
        updatedAt: DateTime(2025, 1, 1),
      ),
    );
    final manager = ReaderDownloadManager(
      content: content,
      store: store,
      bridge: ReaderDownloadBridge(platform: TargetPlatform.linux),
    );
    addTearDown(manager.dispose);
    await manager.restore(<BookshelfBook>[_book]);
    await _pumpSheet(tester, manager);

    expect(tester.widget<Text>(find.byKey(_statusKey)).data, '已暂停');
    expect(tester.widget<Text>(find.byKey(_cachedKey)).data, '已缓存 2/4 章');
    expect(tester.widget<Text>(find.byKey(_errorsKey)).data, '失败章节：1');
    expect(
      tester.widget<Text>(find.byKey(const ValueKey<String>('reader-download-percent'))).data,
      '50%',
    );
    expect(_progressValue(tester), 0.5);
    expect(_enabled(tester, _startKey), isFalse);
    expect(_enabled(tester, _resumeKey), isTrue);
    expect(_enabled(tester, _cancelKey), isTrue);

    await tester.tap(find.byKey(_resumeKey));
    await tester.pumpAndSettle();
    // 终态按「目录章节是否全部已缓存」判定：失败章节补齐后是 completed，
    // errorCount 是累计失败次数，只增不减，不作为终态依据。
    expect(tester.widget<Text>(find.byKey(_statusKey)).data, '下载完成');
    expect(tester.widget<Text>(find.byKey(_cachedKey)).data, '已缓存 4/4 章');
    expect(tester.widget<Text>(find.byKey(_errorsKey)).data, '失败章节：1');
    expect(content.loaded, <int>[2, 3]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('单章失败：完成后显示失败章节数与部分缓存进度', (tester) async {
    final content = _SheetContent(failing: const <int>{1});
    final manager = _makeManager(content);
    await _pumpSheet(tester, manager);

    await tester.tap(find.byKey(_startKey));
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(find.byKey(_statusKey)).data, '下载完成（有失败章节）');
    expect(tester.widget<Text>(find.byKey(_cachedKey)).data, '已缓存 3/4 章');
    expect(tester.widget<Text>(find.byKey(_errorsKey)).data, '失败章节：1');
    expect(
      tester.widget<Text>(find.byKey(const ValueKey<String>('reader-download-percent'))).data,
      '75%',
    );
    expect(_progressValue(tester), 0.75);
    expect(_enabled(tester, _startKey), isTrue);
    expect(content.loaded, <int>[0, 1, 2, 3]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('目录加载失败进入下载失败态：继续/取消可用，开始/暂停不可用，继续可重试', (tester) async {
    final content = _SheetContent(tocFails: true);
    final manager = _makeManager(content);
    await _pumpSheet(tester, manager);

    await tester.tap(find.byKey(_startKey));
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(find.byKey(_statusKey)).data, '下载失败');
    expect(tester.widget<Text>(find.byKey(_cachedKey)).data, '已缓存 0/0 章');
    expect(_enabled(tester, _startKey), isFalse);
    expect(_enabled(tester, _pauseKey), isFalse);
    expect(_enabled(tester, _resumeKey), isTrue);
    expect(_enabled(tester, _cancelKey), isTrue);
    expect(content.loaded, isEmpty);

    // 书源恢复后点「继续」：重新加载目录并补齐全部章节。
    content.tocFails = false;
    await tester.tap(find.byKey(_resumeKey));
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(find.byKey(_statusKey)).data, '下载完成');
    expect(tester.widget<Text>(find.byKey(_cachedKey)).data, '已缓存 4/4 章');
    expect(content.loaded, <int>[0, 1, 2, 3]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('showReaderDownloadSheet 打开底部弹层并显示书名与状态', (tester) async {
    final manager = _makeManager(_SheetContent());
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildModuTheme(),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => unawaited(
                showReaderDownloadSheet(context, manager: manager, book: _book),
              ),
              child: const Text('打开下载面板'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开下载面板'));
    await tester.pumpAndSettle();

    expect(find.byType(ReaderDownloadSheet), findsOneWidget);
    expect(find.text('整本下载'), findsOneWidget);
    expect(find.text(_book.title), findsOneWidget);
    expect(find.byKey(_statusKey), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('管理器操作抛错时面板只记日志，不冒泡成框架错误', (tester) async {
    final manager = _ThrowingManager(_SheetContent());
    addTearDown(manager.dispose);
    await _pumpSheet(tester, manager);

    await tester.tap(find.byKey(_startKey));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    // 状态仍以管理器为真源：没有任何进度，显示未开始。
    expect(tester.widget<Text>(find.byKey(_statusKey)).data, '未开始');
    expect(_enabled(tester, _startKey), isTrue);
  });
}
