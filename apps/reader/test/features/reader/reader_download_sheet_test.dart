import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/data/reader_content_repository.dart';
import 'package:legado_cross/features/reader/data/reader_models.dart';
import 'package:legado_cross/features/reader/data/reader_settings.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/features/reader/presentation/reader_download_sheet.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:legado_cross/services/reader_download/reader_download_bridge.dart';
import 'package:legado_cross/services/reader_download/reader_download_manager.dart';
import 'package:legado_cross/services/reader_download/reader_download_models.dart';
import 'package:legado_cross/services/reader_download/reader_download_store.dart';
import 'package:material_ui/material_ui.dart';

// 整本下载面板（U-46）：展示书名 / 状态 / 章节行 / 图片行 / 当前未完成口径的
// 失败项 / 原因行 / 下载范围分段，按钮按状态启用与改名；通过真实
// ReaderDownloadManager 或构造进度的替身驱动，离线、不触网。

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
const ValueKey<String> _imagesKey = ValueKey<String>('reader-download-images');
const ValueKey<String> _onlyTextKey = ValueKey<String>(
  'reader-download-only-text',
);
const ValueKey<String> _unpinnedKey = ValueKey<String>(
  'reader-download-unpinned',
);
const ValueKey<String> _reasonKey = ValueKey<String>('reader-download-reason');
const ValueKey<String> _scopeKey = ValueKey<String>('reader-download-scope');
const ValueKey<String> _scopeHintKey = ValueKey<String>(
  'reader-download-scope-hint',
);
const ValueKey<String> _progressKey = ValueKey<String>(
  'reader-download-progress',
);
const ValueKey<String> _startKey = ValueKey<String>('reader-download-start');
const ValueKey<String> _pauseKey = ValueKey<String>('reader-download-pause');
const ValueKey<String> _resumeKey = ValueKey<String>('reader-download-resume');
const ValueKey<String> _cancelKey = ValueKey<String>('reader-download-cancel');
const ValueKey<String> _retryFailedKey = ValueKey<String>(
  'reader-download-retry-failed',
);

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
  Future<List<ChapterInfo>> loadTocFor(ContentBookRef ref, {String origin = 'user'}) async {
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

/// 固定进度替身：直接返回构造的 [ReaderDownloadProgress]，用于覆盖各状态的
/// 图片行 / 失败口径 / 原因行（不跑真实下载循环）。
class _SnapshotManager extends ReaderDownloadManager {
  _SnapshotManager(this._snapshot)
    : super(
        content: _SheetContent(),
        store: ReaderDownloadStore(storage: InMemoryReaderStorage()),
        bridge: ReaderDownloadBridge(platform: TargetPlatform.linux),
      );

  final ReaderDownloadProgress _snapshot;

  @override
  ReaderDownloadProgress? progressFor(String bookId) => _snapshot;
}

ReaderDownloadProgress _progress({
  required ReaderDownloadStatus status,
  int total = 0,
  int done = 0,
  int errorCount = 0,
  int imagesTotal = 0,
  int imagesDone = 0,
  int imagesFailed = 0,
  int imagesUnpinned = 0,
}) {
  return ReaderDownloadProgress(
    bookId: _book.id,
    total: total,
    done: done,
    errorCount: errorCount,
    imagesTotal: imagesTotal,
    imagesDone: imagesDone,
    imagesFailed: imagesFailed,
    imagesUnpinned: imagesUnpinned,
    status: status,
    updatedAt: DateTime(2025, 1, 1),
  );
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
  ReaderSettings? settings,
  ValueChanged<bool>? onDownloadIncludeImagesChanged,
  // 不确定进度条（迁移态 total 未知）持续动画，pumpAndSettle 永不收敛：
  // 这类用例传 false，固定推进若干帧。
  bool settle = true,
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
            child: ReaderDownloadSheet(
              manager: manager,
              book: book,
              settings: settings,
              onDownloadIncludeImagesChanged: onDownloadIncludeImagesChanged,
            ),
          ),
        ),
      ),
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
  }
}

bool _enabled(WidgetTester tester, Key key) =>
    tester.widget<ButtonStyleButton>(find.byKey(key)).onPressed != null;

double? _progressValue(WidgetTester tester) =>
    tester.widget<LinearProgressIndicator>(
      find.byKey(_progressKey),
    ).value;

String _text(WidgetTester tester, Key key) =>
    tester.widget<Text>(find.byKey(key)).data ?? '';

Color? _color(WidgetTester tester, Key key) =>
    tester.widget<Text>(find.byKey(key)).style?.color;

void main() {
  testWidgets('未开始：显示书名、读取目录提示与范围分段，仅「开始」可用', (tester) async {
    final manager = _makeManager(_SheetContent());
    await _pumpSheet(tester, manager);

    expect(find.text('整本下载'), findsOneWidget);
    expect(find.text(_book.title), findsOneWidget);
    expect(_text(tester, _statusKey), '未开始');
    expect(_text(tester, _cachedKey), '章节：开始后读取目录');
    expect(find.byKey(const ValueKey<String>('reader-download-migrated')), findsNothing);
    expect(find.byKey(_errorsKey), findsNothing, reason: '无失败时不显示失败汇总');
    expect(find.byKey(_imagesKey), findsNothing, reason: '未扫描到图片时不显示图片行');
    expect(find.byKey(_onlyTextKey), findsNothing);
    expect(_text(tester, _reasonKey), '按当前下载范围保存到本机，可离线阅读');
    expect(_progressValue(tester), 0);
    expect(_enabled(tester, _startKey), isTrue);
    expect(find.text('开始'), findsOneWidget);
    expect(_enabled(tester, _pauseKey), isFalse);
    expect(_enabled(tester, _resumeKey), isFalse);
    expect(_enabled(tester, _cancelKey), isFalse);
    // 空闲时范围可切换，默认「正文+图片」。
    final scope = tester.widget<SegmentedButton<bool>>(find.byKey(_scopeKey));
    expect(scope.selected, <bool>{true});
    expect(scope.onSelectionChanged, isNotNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('点击开始进入下载中：暂停/取消可用，完成后显示 4/4 与 100%', (tester) async {
    final gate = Completer<void>();
    final content = _SheetContent(gate: gate);
    final manager = _makeManager(content);
    await _pumpSheet(tester, manager);

    await tester.tap(find.byKey(_startKey));
    await tester.pump();
    expect(_text(tester, _statusKey), '下载中');
    expect(find.byKey(const ValueKey<String>('reader-download-current')), findsOneWidget);
    expect(find.text('正在缓存第 1 章'), findsOneWidget);
    expect(_enabled(tester, _startKey), isFalse);
    expect(_enabled(tester, _pauseKey), isTrue);
    expect(_enabled(tester, _resumeKey), isFalse);
    expect(_enabled(tester, _cancelKey), isTrue);
    expect(content.loaded, <int>[0]);
    // 运行中范围锁定并提示下次生效。
    expect(
      tester.widget<SegmentedButton<bool>>(find.byKey(_scopeKey)).onSelectionChanged,
      isNull,
    );
    expect(_text(tester, _scopeHintKey), '当前任务进行中，切换将在下次开始生效');

    gate.complete();
    await tester.pumpAndSettle();
    expect(_text(tester, _statusKey), '下载完成');
    expect(_text(tester, _cachedKey), '已缓存 4/4 章');
    expect(find.byKey(_errorsKey), findsNothing);
    expect(_text(tester, _reasonKey), '正文与图片均可离线阅读');
    expect(
      tester.widget<Text>(find.byKey(const ValueKey<String>('reader-download-percent'))).data,
      '100%',
    );
    expect(_progressValue(tester), 1);
    expect(_enabled(tester, _startKey), isTrue);
    expect(find.text('重新下载'), findsOneWidget);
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
    expect(_text(tester, _statusKey), '已暂停');
    expect(_enabled(tester, _startKey), isFalse);
    expect(_enabled(tester, _pauseKey), isFalse);
    expect(_enabled(tester, _resumeKey), isTrue);
    expect(_enabled(tester, _cancelKey), isTrue);
    // 暂停同样锁定范围。
    expect(
      tester.widget<SegmentedButton<bool>>(find.byKey(_scopeKey)).onSelectionChanged,
      isNull,
    );

    // 在飞章节完成后才真正停下：已缓存保留为 1 章，状态仍是暂停。
    gate.complete();
    await tester.pumpAndSettle();
    expect(_text(tester, _statusKey), '已暂停');
    expect(_text(tester, _cachedKey), '已缓存 1/4 章');
    expect(find.byKey(_errorsKey), findsNothing, reason: '暂停中的未缓存章节不算失败');
    expect(_text(tester, _reasonKey), '已暂停，已缓存内容保留');
    expect(content.loaded, <int>[0]);

    await tester.tap(find.byKey(_resumeKey));
    await tester.pumpAndSettle();
    expect(_text(tester, _statusKey), '下载完成');
    expect(_text(tester, _cachedKey), '已缓存 4/4 章');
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
    expect(_text(tester, _statusKey), '已取消');
    expect(_enabled(tester, _startKey), isTrue);
    expect(find.text('继续下载'), findsOneWidget);
    expect(_enabled(tester, _pauseKey), isFalse);
    expect(_enabled(tester, _resumeKey), isFalse);
    expect(_enabled(tester, _cancelKey), isFalse);
    expect(_text(tester, _reasonKey), '已缓存内容保留，可继续下载');

    gate.complete();
    await tester.pumpAndSettle();
    expect(_text(tester, _statusKey), '已取消');
    expect(_text(tester, _cachedKey), '已缓存 1/4 章');
    expect(content.loaded, <int>[0]);

    await tester.tap(find.byKey(_startKey));
    await tester.pumpAndSettle();
    expect(_text(tester, _statusKey), '下载完成');
    expect(_text(tester, _cachedKey), '已缓存 4/4 章');
    expect(content.loaded, <int>[0, 1, 2, 3]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('恢复出的暂停态显示缓存进度，累计 errorCount 不再展示，继续补齐后终态为下载完成', (tester) async {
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

    expect(_text(tester, _statusKey), '已暂停');
    expect(_text(tester, _cachedKey), '已缓存 2/4 章');
    expect(find.byKey(_errorsKey), findsNothing, reason: '累计 errorCount 不再展示');
    expect(find.textContaining('失败章节'), findsNothing);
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
    // errorCount 是累计失败次数，只增不减，不作为终态依据也不展示。
    expect(_text(tester, _statusKey), '下载完成');
    expect(_text(tester, _cachedKey), '已缓存 4/4 章');
    expect(find.byKey(_errorsKey), findsNothing);
    expect(content.loaded, <int>[2, 3]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('单章失败：显示部分完成与当前未缓存口径的失败项、原因行', (tester) async {
    final content = _SheetContent(failing: const <int>{1});
    final manager = _makeManager(content);
    await _pumpSheet(tester, manager);

    await tester.tap(find.byKey(_startKey));
    await tester.pumpAndSettle();
    expect(_text(tester, _statusKey), '部分完成');
    expect(_text(tester, _cachedKey), '已缓存 3/4 章 · 失败 1');
    expect(_text(tester, _errorsKey), '失败项 1：章节 1 · 图片 0');
    expect(_text(tester, _reasonKey), '还有 1 章未缓存。已缓存内容保留，可补齐');
    expect(find.byKey(_imagesKey), findsNothing, reason: '未扫描到图片不显示图片行');
    expect(
      tester.widget<Text>(find.byKey(const ValueKey<String>('reader-download-percent'))).data,
      '75%',
    );
    expect(_progressValue(tester), 0.75);
    expect(_enabled(tester, _startKey), isTrue);
    expect(find.text('补齐未完成项'), findsOneWidget);
    expect(find.byKey(_retryFailedKey), findsOneWidget, reason: '部分完成时提供重试失败项（复用 start 重扫）');
    expect(find.text('重试失败项'), findsOneWidget);
    expect(_enabled(tester, _cancelKey), isFalse);
    expect(content.loaded, <int>[0, 1, 2, 3]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('目录加载失败进入下载失败态：继续/取消可用，开始/暂停不可用，继续可重试', (tester) async {
    final content = _SheetContent(tocFails: true);
    final manager = _makeManager(content);
    await _pumpSheet(tester, manager);

    await tester.tap(find.byKey(_startKey));
    await tester.pumpAndSettle();
    expect(_text(tester, _statusKey), '下载失败');
    expect(_text(tester, _cachedKey), '章节：开始后读取目录');
    expect(_text(tester, _reasonKey), '目录加载失败，请检查网络或书源后重试。已缓存内容保留');
    expect(find.text('重试'), findsOneWidget);
    expect(_enabled(tester, _startKey), isFalse);
    expect(_enabled(tester, _pauseKey), isFalse);
    expect(_enabled(tester, _resumeKey), isTrue);
    expect(_enabled(tester, _cancelKey), isTrue);
    expect(content.loaded, isEmpty);

    // 书源恢复后点「重试」（继续）：重新加载目录并补齐全部章节。
    content.tocFails = false;
    await tester.tap(find.byKey(_resumeKey));
    await tester.pumpAndSettle();
    expect(_text(tester, _statusKey), '下载完成');
    expect(_text(tester, _cachedKey), '已缓存 4/4 章');
    expect(content.loaded, <int>[0, 1, 2, 3]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('运行中：图片行显示已离线 / 失败 / 未固定，失败汇总按当前未完成口径', (tester) async {
    final manager = _SnapshotManager(
      _progress(
        status: ReaderDownloadStatus.running,
        total: 120,
        done: 48,
        errorCount: 9,
        imagesTotal: 1380,
        imagesDone: 512,
        imagesFailed: 4,
        imagesUnpinned: 2,
      ),
    );
    addTearDown(manager.dispose);
    await _pumpSheet(tester, manager);

    expect(_text(tester, _statusKey), '下载中');
    expect(_text(tester, _cachedKey), '已缓存 48/120 章', reason: '运行中的未缓存章节不算失败');
    expect(
      _text(tester, _imagesKey),
      '图片：已离线 512/1380 · 失败 4 · 未固定 2',
    );
    expect(_text(tester, _errorsKey), '失败项 4：章节 0 · 图片 4');
    expect(
      _text(tester, _unpinnedKey),
      '未固定 2 张：固定保留图片配额已满（不计入失败项）',
    );
    expect(_text(tester, _reasonKey), '可随时暂停或取消；已缓存内容保留');
    expect(find.textContaining('失败章节'), findsNothing, reason: '累计 errorCount 不再展示');
    expect(find.textContaining('失败项 9'), findsNothing);
    expect(
      tester.widget<SegmentedButton<bool>>(find.byKey(_scopeKey)).onSelectionChanged,
      isNull,
    );
    expect(_text(tester, _scopeHintKey), '当前任务进行中，切换将在下次开始生效');
    expect(tester.takeException(), isNull);
  });

  testWidgets('部分完成：可组合原因行（未缓存章节 / 图片失败 / 未固定）与失败项拆分', (tester) async {
    final manager = _SnapshotManager(
      _progress(
        status: ReaderDownloadStatus.completedWithErrors,
        total: 120,
        done: 118,
        errorCount: 30,
        imagesTotal: 1380,
        imagesDone: 1152,
        imagesFailed: 4,
        imagesUnpinned: 228,
      ),
    );
    addTearDown(manager.dispose);
    await _pumpSheet(tester, manager);

    expect(_text(tester, _statusKey), '部分完成');
    expect(_text(tester, _cachedKey), '已缓存 118/120 章 · 失败 2');
    expect(
      _text(tester, _imagesKey),
      '图片：已离线 1152/1380 · 失败 4 · 未固定 228',
    );
    expect(_text(tester, _errorsKey), '失败项 6：章节 2 · 图片 4');
    expect(
      _text(tester, _unpinnedKey),
      '未固定 228 张：固定保留图片配额已满（不计入失败项）',
    );
    expect(
      _text(tester, _reasonKey),
      '还有 2 章未缓存；图片失败 4 张；未固定 228 张图片（固定保留配额已满）。已缓存内容保留，可补齐',
    );
    expect(find.text('补齐未完成项'), findsOneWidget);
    expect(find.text('重试失败项'), findsOneWidget);
    expect(_enabled(tester, _cancelKey), isFalse);
    // 部分完成时范围可切换。
    expect(
      tester.widget<SegmentedButton<bool>>(find.byKey(_scopeKey)).onSelectionChanged,
      isNotNull,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('部分完成仅因配额满：失败项不显示未固定，单列配额提示与原因行', (tester) async {
    final manager = _SnapshotManager(
      _progress(
        status: ReaderDownloadStatus.completedWithErrors,
        total: 120,
        done: 120,
        errorCount: 228,
        imagesTotal: 1380,
        imagesDone: 1152,
        imagesFailed: 0,
        imagesUnpinned: 228,
      ),
    );
    addTearDown(manager.dispose);
    await _pumpSheet(tester, manager);

    expect(_text(tester, _statusKey), '部分完成');
    expect(_text(tester, _cachedKey), '已缓存 120/120 章');
    expect(_text(tester, _imagesKey), '图片：已离线 1152/1380 · 未固定 228');
    expect(find.byKey(_errorsKey), findsNothing, reason: '未固定不计入失败项');
    expect(
      _text(tester, _unpinnedKey),
      '未固定 228 张：固定保留图片配额已满（不计入失败项）',
    );
    expect(
      _text(tester, _reasonKey),
      '未固定 228 张图片（固定保留配额已满）。已缓存内容保留，可补齐',
    );
    // 「未固定」是配额注意项，不计失败项：提示行与仅因配额满的原因行都用
    // 普通提示色（与范围提示同一 muted 色），不用错误红。
    expect(_color(tester, _unpinnedKey), _color(tester, _scopeHintKey));
    expect(_color(tester, _reasonKey), _color(tester, _scopeHintKey));
    expect(tester.takeException(), isNull);
  });

  testWidgets('迁移态（total=0 且 done>0）：提示重扫补齐，不显示「尚未开始」的 0%', (tester) async {
    final manager = _SnapshotManager(
      _progress(
        status: ReaderDownloadStatus.paused,
        total: 0,
        done: 3,
      ),
    );
    addTearDown(manager.dispose);
    await _pumpSheet(tester, manager, settle: false);

    expect(_text(tester, _statusKey), '已暂停');
    expect(_text(tester, _cachedKey), '章节：已缓存 3 章（旧记录，目录总数待重扫）');
    expect(
      _text(tester, const ValueKey<String>('reader-download-migrated')),
      '已迁移旧下载记录，点「继续」重扫补齐目录与进度；已缓存章节不会重抓',
    );
    expect(
      _text(tester, const ValueKey<String>('reader-download-percent')),
      '待重扫',
      reason: '总章数未知时不显示 0%',
    );
    expect(_progressValue(tester), isNull, reason: '总章数未知用不确定进度条');
    expect(_enabled(tester, _resumeKey), isTrue, reason: '暂停态可继续重扫补齐');
    expect(find.text('继续'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('下载范围分段：切换「仅正文」写回回调并替换图片行为说明行', (tester) async {
    final changed = <bool>[];
    final manager = _SnapshotManager(
      _progress(
        status: ReaderDownloadStatus.completed,
        total: 4,
        done: 4,
        imagesTotal: 10,
        imagesDone: 10,
      ),
    );
    addTearDown(manager.dispose);
    await _pumpSheet(
      tester,
      manager,
      settings: const ReaderSettings(downloadIncludeImages: true),
      onDownloadIncludeImagesChanged: changed.add,
    );

    expect(_text(tester, _statusKey), '下载完成');
    expect(_text(tester, _imagesKey), '图片：已离线 10/10');
    expect(find.byKey(_onlyTextKey), findsNothing);
    expect(_text(tester, _reasonKey), '正文与图片均可离线阅读');
    expect(
      tester.widget<SegmentedButton<bool>>(find.byKey(_scopeKey)).selected,
      <bool>{true},
    );
    expect(
      _text(tester, _scopeHintKey),
      '与设置「整本下载包含图片」共用同一项并记忆；切换立即保存',
    );

    await tester.tap(find.text('仅正文'));
    await tester.pumpAndSettle();
    expect(changed, <bool>[false], reason: '切换应通过回调写回 ReaderSettings.downloadIncludeImages');
    expect(
      tester.widget<SegmentedButton<bool>>(find.byKey(_scopeKey)).selected,
      <bool>{false},
    );
    expect(find.byKey(_imagesKey), findsNothing, reason: '仅正文时隐藏图片行');
    expect(_text(tester, _onlyTextKey), '仅正文：不下载图片，离线阅读时图片按需加载');
    expect(_text(tester, _reasonKey), '正文已可离线阅读');
    expect(tester.takeException(), isNull);
  });

  testWidgets('仅正文设置：不显示图片行与图片失败，失败汇总只含章节', (tester) async {
    final manager = _SnapshotManager(
      _progress(
        status: ReaderDownloadStatus.completedWithErrors,
        total: 4,
        done: 3,
        imagesTotal: 10,
        imagesDone: 5,
        imagesFailed: 3,
        imagesUnpinned: 2,
      ),
    );
    addTearDown(manager.dispose);
    await _pumpSheet(
      tester,
      manager,
      settings: const ReaderSettings(downloadIncludeImages: false),
    );

    expect(_text(tester, _statusKey), '部分完成');
    expect(_text(tester, _cachedKey), '已缓存 3/4 章 · 失败 1');
    expect(find.byKey(_imagesKey), findsNothing);
    expect(_text(tester, _onlyTextKey), '仅正文：不下载图片，离线阅读时图片按需加载');
    expect(_text(tester, _errorsKey), '失败项 1：章节 1 · 图片 0');
    expect(find.byKey(_unpinnedKey), findsNothing, reason: '仅正文模式不统计未固定');
    expect(_text(tester, _reasonKey), '还有 1 章未缓存。已缓存内容保留，可补齐');
    expect(tester.takeException(), isNull);
  });

  testWidgets('运行中范围禁用：点击「仅正文」不触发回调', (tester) async {
    final changed = <bool>[];
    final manager = _SnapshotManager(
      _progress(
        status: ReaderDownloadStatus.running,
        total: 4,
        done: 1,
        imagesTotal: 6,
        imagesDone: 2,
      ),
    );
    addTearDown(manager.dispose);
    await _pumpSheet(
      tester,
      manager,
      settings: const ReaderSettings(downloadIncludeImages: true),
      onDownloadIncludeImagesChanged: changed.add,
    );

    expect(
      tester.widget<SegmentedButton<bool>>(find.byKey(_scopeKey)).onSelectionChanged,
      isNull,
    );
    await tester.tap(find.text('仅正文'), warnIfMissed: false);
    await tester.pump();
    expect(changed, isEmpty);
    expect(
      tester.widget<SegmentedButton<bool>>(find.byKey(_scopeKey)).selected,
      <bool>{true},
    );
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
                showReaderDownloadSheet(
                  context,
                  manager: manager,
                  book: _book,
                  settings: const ReaderSettings(),
                  onDownloadIncludeImagesChanged: (_) {},
                ),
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
    expect(find.byKey(_scopeKey), findsOneWidget);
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
    expect(_text(tester, _statusKey), '未开始');
    expect(_enabled(tester, _startKey), isTrue);
  });
}
