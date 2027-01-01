/// 书籍/章节离线下载服务（纯服务层，不依赖界面）。
///
/// 下载流程：章节加载器取正文 → 遍历图片块中的 http(s) 图片地址 →
/// 图片下载器取字节 → [ReaderImageCache] 落盘。整本下载按章节串行执行，
/// 单张图片失败会重试一次，仍失败则把该章标记为 [BookDownloadStatus.failed]，
/// 但不阻塞后续图片与后续章节。
///
/// 已下载章节索引按书籍 id 持久化到 `book_downloads.json`（书 id → 章节索引
/// 列表），重新创建管理器后可恢复“已下载”状态。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../../../core/parser/content_blocks.dart';
import 'reader_image_cache.dart';
import 'reader_models.dart';

/// 章节下载状态。
enum BookDownloadStatus { none, queued, downloading, done, failed }

/// 单章下载状态快照。
class ChapterDownloadState {
  const ChapterDownloadState({
    this.status = BookDownloadStatus.none,
    this.completedImages = 0,
    this.totalImages = 0,
    this.error,
  });

  final BookDownloadStatus status;

  /// 已成功下载并落盘的图片数。
  final int completedImages;

  /// 本章需要下载的 http(s) 图片总数。
  final int totalImages;

  /// 失败或取消原因（成功时为 null）。
  final String? error;

  bool get isDone => status == BookDownloadStatus.done;

  /// 图片下载进度 0..1；没有图片时完成视为 1，否则按已完成图片数计算。
  double get fraction {
    if (totalImages <= 0) return isDone ? 1 : 0;
    return (completedImages / totalImages).clamp(0.0, 1.0).toDouble();
  }

  @override
  String toString() =>
      'ChapterDownloadState(status: $status, completedImages: $completedImages, '
      'totalImages: $totalImages, error: $error)';
}

/// 进度变化事件：某本书某章节的状态或图片进度发生变化时发出。
class BookDownloadProgress {
  const BookDownloadProgress({
    required this.bookId,
    required this.chapterIndex,
    required this.status,
    required this.completedImages,
    required this.totalImages,
    this.error,
  });

  final String bookId;
  final int chapterIndex;
  final BookDownloadStatus status;
  final int completedImages;
  final int totalImages;
  final String? error;

  double get fraction {
    if (totalImages <= 0) {
      return status == BookDownloadStatus.done ? 1 : 0;
    }
    return (completedImages / totalImages).clamp(0.0, 1.0).toDouble();
  }

  @override
  String toString() =>
      'BookDownloadProgress(bookId: $bookId, chapterIndex: $chapterIndex, '
      'status: $status, completedImages: $completedImages, '
      'totalImages: $totalImages, error: $error)';
}

/// 章节加载器：按书籍与章节序号返回章节正文（含图文块）。
typedef ChapterLoader = Future<ChapterText> Function(
  BookshelfBook book,
  int index,
);

/// 图片下载器：返回图片字节，失败时返回 null 或抛出异常。
typedef ReaderImageFetcher = Future<List<int>?> Function(
  Uri url, {
  String? referer,
});

/// 目录加载器：整本下载时按目录顺序遍历全部章节。
typedef ChapterTocLoader = Future<List<ChapterInfo>> Function(
  BookshelfBook book,
);

/// 书籍/章节下载管理器。
///
/// 通过构造注入章节加载器、图片下载器、图片缓存与持久化目录，便于测试与
/// 后续接入界面。所有下载任务进入同一个串行队列，同一时间只下载一个章节的
/// 一张图片。
class BookDownloadManager {
  BookDownloadManager({
    required this.loader,
    required this.imageFetcher,
    required this.imageCache,
    this.tocLoader,
    Directory? rootDir,
  }) : _rootDir = rootDir {
    // 注入 rootDir 时同步读取持久化文件，保证同步的 isChapterDownloaded /
    // stateOf 在重载后立即可用。
    if (rootDir != null) {
      _loadFromDiskSync();
    }
  }

  final ChapterLoader loader;
  final ReaderImageFetcher imageFetcher;
  final ReaderImageCache imageCache;

  /// 整本下载时用于获取目录；未注入时调用 [downloadBook] 必须显式传入 `toc`。
  final ChapterTocLoader? tocLoader;

  final Directory? _rootDir;

  /// 持久化文件名（位于 [rootDir] 下）。
  static const String storeFileName = 'book_downloads.json';

  final Map<String, Set<int>> _downloaded = <String, Set<int>>{};
  final Map<String, Map<int, ChapterDownloadState>> _states =
      <String, Map<int, ChapterDownloadState>>{};

  final ValueNotifier<BookDownloadProgress?> _progress =
      ValueNotifier<BookDownloadProgress?>(null);

  final List<_DownloadTask> _queue = <_DownloadTask>[];
  bool _draining = false;
  int _generation = 0;
  bool _loaded = false;
  Future<void> _writeTail = Future<void>.value();

  /// 最近一次进度变化（ValueListenable，可直接 addListener 监听）。
  ValueListenable<BookDownloadProgress?> get progress => _progress;

  /// 用 `path_provider` 的应用支持目录创建默认管理器；插件不可用时退回仅内存
  /// 持久化（仍可下载，只是重启后不保留已下载标记）。
  static Future<BookDownloadManager> createDefault({
    required ChapterLoader loader,
    required ReaderImageFetcher imageFetcher,
    required ReaderImageCache imageCache,
    ChapterTocLoader? tocLoader,
  }) async {
    Directory? rootDir;
    try {
      final support = await getApplicationSupportDirectory();
      rootDir = Directory(
        '${support.path}${Platform.pathSeparator}book_download',
      );
    } catch (_) {
      rootDir = null;
    }
    return BookDownloadManager(
      loader: loader,
      imageFetcher: imageFetcher,
      imageCache: imageCache,
      tocLoader: tocLoader,
      rootDir: rootDir,
    );
  }

  /// 下载单章：已下载则跳过；否则入队串行执行。
  Future<void> downloadChapter(BookshelfBook book, int index) {
    if (index < 0) return Future<void>.value();
    return _enqueue((generation) => _downloadChapter(book, index, generation));
  }

  /// 下载整本：按目录顺序把所有章节加入串行队列。
  ///
  /// [toc] 为空时使用构造注入的 [tocLoader]；两者都没有会抛出 [StateError]。
  Future<void> downloadBook(BookshelfBook book, {List<ChapterInfo>? toc}) {
    return _enqueue((generation) async {
      final chapters = toc ?? await _resolveToc(book);
      if (generation != _generation) return;
      final total = chapters.length;
      for (var i = 0; i < total; i++) {
        if (isChapterDownloaded(book.id, i)) {
          _setState(
            book.id,
            i,
            const ChapterDownloadState(status: BookDownloadStatus.done),
            emit: false,
          );
        } else {
          _setState(
            book.id,
            i,
            const ChapterDownloadState(status: BookDownloadStatus.queued),
            emit: false,
          );
        }
      }
      if (total > 0) {
        _emit(book.id, 0, _stateAt(book.id, 0));
      }
      for (var i = 0; i < total; i++) {
        if (generation != _generation) break;
        if (isChapterDownloaded(book.id, i)) continue;
        await _downloadChapter(book, i, generation, setQueued: false);
        if (generation != _generation) break;
      }
      // 取消或中断后，尚未开始的 queued 章节回退为 none。
      for (var i = 0; i < total; i++) {
        final state = _states[book.id]?[i];
        if (state != null && state.status == BookDownloadStatus.queued) {
          _setState(
            book.id,
            i,
            const ChapterDownloadState(status: BookDownloadStatus.none),
          );
        }
      }
    });
  }

  /// 取消当前下载：停止正在进行的章节与后续队列；取消后的章节不视为已下载。
  ///
  /// 取消后再次调用 [downloadChapter] / [downloadBook] 会开始新的下载代次。
  void cancel() {
    _generation++;
    final pending = List<_DownloadTask>.of(_queue);
    _queue.clear();
    for (final task in pending) {
      if (!task.completer.isCompleted) {
        task.completer.complete();
      }
    }
  }

  /// 删除某本书的全部下载记录（不删除已落盘的图片缓存文件）。
  Future<void> removeBook(String bookId) async {
    await _ensureLoaded();
    final removedDownloaded = _downloaded.remove(bookId) != null;
    final removedStates = _states.remove(bookId) != null;
    if (removedDownloaded || removedStates) {
      await _save();
    }
  }

  /// 查询某本书某章节的下载状态；未知且未下载时返回 null。
  ChapterDownloadState? stateOf(String bookId, int index) {
    final state = _states[bookId]?[index];
    if (state != null) return state;
    if (isChapterDownloaded(bookId, index)) {
      return const ChapterDownloadState(status: BookDownloadStatus.done);
    }
    return null;
  }

  /// 该章节是否已成功下载（持久化恢复后也返回 true）。
  bool isChapterDownloaded(String bookId, int index) {
    final set = _downloaded[bookId];
    if (set == null) return false;
    return set.contains(index);
  }

  /// 已下载章节数量。
  Future<int> downloadedChapterCount(String bookId) async {
    await _ensureLoaded();
    return _downloaded[bookId]?.length ?? 0;
  }

  /// 释放进度监听器资源；调用后管理器不再可用。
  void dispose() {
    _progress.dispose();
  }

  // -------------------------------------------------------------------------
  // 队列
  // -------------------------------------------------------------------------

  Future<void> _enqueue(Future<void> Function(int generation) action) {
    final completer = Completer<void>();
    _queue.add(_DownloadTask(_generation, action, completer));
    _drain();
    return completer.future;
  }

  void _drain() {
    if (_draining) return;
    _draining = true;
    unawaited(_runQueue());
  }

  Future<void> _runQueue() async {
    try {
      while (_queue.isNotEmpty) {
        final task = _queue.removeAt(0);
        if (task.generation != _generation) {
          if (!task.completer.isCompleted) task.completer.complete();
          continue;
        }
        try {
          await task.action(task.generation);
          if (!task.completer.isCompleted) task.completer.complete();
        } catch (error, stackTrace) {
          if (!task.completer.isCompleted) {
            task.completer.completeError(error, stackTrace);
          }
        }
      }
    } finally {
      _draining = false;
      if (_queue.isNotEmpty) _drain();
    }
  }

  // -------------------------------------------------------------------------
  // 单章下载
  // -------------------------------------------------------------------------

  Future<void> _downloadChapter(
    BookshelfBook book,
    int index,
    int generation, {
    bool setQueued = true,
  }) async {
    if (index < 0) return;
    if (isChapterDownloaded(book.id, index)) {
      final existing = _states[book.id]?[index];
      _setState(
        book.id,
        index,
        ChapterDownloadState(
          status: BookDownloadStatus.done,
          completedImages: existing?.completedImages ?? 0,
          totalImages: existing?.totalImages ?? 0,
        ),
      );
      return;
    }
    if (generation != _generation) return;
    if (setQueued) {
      _setState(
        book.id,
        index,
        const ChapterDownloadState(status: BookDownloadStatus.queued),
      );
    }
    _setState(
      book.id,
      index,
      const ChapterDownloadState(status: BookDownloadStatus.downloading),
    );

    final ChapterText chapter;
    try {
      chapter = await loader(book, index);
    } catch (error) {
      if (generation != _generation) {
        _setState(
          book.id,
          index,
          const ChapterDownloadState(
            status: BookDownloadStatus.none,
            error: '已取消',
          ),
        );
        return;
      }
      _setState(
        book.id,
        index,
        ChapterDownloadState(
          status: BookDownloadStatus.failed,
          error: _describeError(error),
        ),
      );
      return;
    }
    if (generation != _generation) {
      _setState(
        book.id,
        index,
        const ChapterDownloadState(
          status: BookDownloadStatus.none,
          error: '已取消',
        ),
      );
      return;
    }

    final images = _imageEntriesOf(chapter);
    final totalImages = images.length;
    _setState(
      book.id,
      index,
      ChapterDownloadState(
        status: BookDownloadStatus.downloading,
        totalImages: totalImages,
      ),
    );
    if (totalImages == 0) {
      _markDownloaded(book.id, index);
      _setState(
        book.id,
        index,
        const ChapterDownloadState(status: BookDownloadStatus.done),
      );
      await _save();
      return;
    }

    var completed = 0;
    String? firstError;
    for (final image in images) {
      if (generation != _generation) {
        _setState(
          book.id,
          index,
          ChapterDownloadState(
            status: BookDownloadStatus.none,
            completedImages: completed,
            totalImages: totalImages,
            error: '已取消',
          ),
        );
        return;
      }
      final outcome = await _fetchAndCache(image, generation);
      if (outcome.cancelled || generation != _generation) {
        _setState(
          book.id,
          index,
          ChapterDownloadState(
            status: BookDownloadStatus.none,
            completedImages: completed,
            totalImages: totalImages,
            error: '已取消',
          ),
        );
        return;
      }
      if (outcome.ok) {
        completed++;
        _setState(
          book.id,
          index,
          ChapterDownloadState(
            status: firstError == null
                ? BookDownloadStatus.downloading
                : BookDownloadStatus.failed,
            completedImages: completed,
            totalImages: totalImages,
            error: firstError,
          ),
        );
      } else {
        firstError ??= outcome.error ?? '图片下载失败';
        _setState(
          book.id,
          index,
          ChapterDownloadState(
            status: BookDownloadStatus.failed,
            completedImages: completed,
            totalImages: totalImages,
            error: firstError,
          ),
        );
      }
    }

    if (firstError != null) {
      // 失败章节不写入已下载索引；后续章节不受影响。
      _setState(
        book.id,
        index,
        ChapterDownloadState(
          status: BookDownloadStatus.failed,
          completedImages: completed,
          totalImages: totalImages,
          error: firstError,
        ),
      );
      return;
    }
    if (generation != _generation) {
      _setState(
        book.id,
        index,
        ChapterDownloadState(
          status: BookDownloadStatus.none,
          completedImages: completed,
          totalImages: totalImages,
          error: '已取消',
        ),
      );
      return;
    }
    _markDownloaded(book.id, index);
    _setState(
      book.id,
      index,
      ChapterDownloadState(
        status: BookDownloadStatus.done,
        completedImages: completed,
        totalImages: totalImages,
      ),
    );
    await _save();
  }

  /// 单张图片：下载 + 落盘，失败重试一次。
  Future<_ImageOutcome> _fetchAndCache(
    _DownloadImage image,
    int generation,
  ) async {
    Object? lastError;
    for (var attempt = 0; attempt < 2; attempt++) {
      if (generation != _generation) return const _ImageOutcome.cancelled();
      try {
        final bytes = await imageFetcher(image.uri, referer: image.referer);
        if (generation != _generation) return const _ImageOutcome.cancelled();
        if (bytes == null || bytes.isEmpty) {
          lastError = '图片内容为空';
          continue;
        }
        await imageCache.put(image.uri, bytes);
        if (generation != _generation) return const _ImageOutcome.cancelled();
        return const _ImageOutcome.success();
      } catch (error) {
        if (generation != _generation) return const _ImageOutcome.cancelled();
        lastError = error;
      }
    }
    return _ImageOutcome.failure(_describeError(lastError));
  }

  /// 提取章节中可下载的 http(s) 图片地址与 Referer。
  List<_DownloadImage> _imageEntriesOf(ChapterText chapter) {
    final entries = <_DownloadImage>[];
    for (final block in chapter.blocks) {
      if (block.type != ContentBlock.typeImage) continue;
      final src = block.src.trim();
      if (src.isEmpty) continue;
      final uri = Uri.tryParse(src);
      if (uri == null) continue;
      final scheme = uri.scheme.toLowerCase();
      if (scheme != 'http' && scheme != 'https') continue;
      final referer = block.referer.trim();
      entries.add(_DownloadImage(uri, referer.isEmpty ? null : referer));
    }
    return entries;
  }

  Future<List<ChapterInfo>> _resolveToc(BookshelfBook book) async {
    final loader = tocLoader;
    if (loader == null) {
      throw StateError(
        'BookDownloadManager.downloadBook 需要注入 tocLoader 或显式传入 toc。',
      );
    }
    return loader(book);
  }

  // -------------------------------------------------------------------------
  // 状态与持久化
  // -------------------------------------------------------------------------

  void _markDownloaded(String bookId, int index) {
    _downloaded.putIfAbsent(bookId, () => <int>{}).add(index);
  }

  ChapterDownloadState _stateAt(String bookId, int index) {
    return _states[bookId]?[index] ??
        const ChapterDownloadState(status: BookDownloadStatus.none);
  }

  void _setState(
    String bookId,
    int index,
    ChapterDownloadState state, {
    bool emit = true,
  }) {
    _states.putIfAbsent(bookId, () => <int, ChapterDownloadState>{})[index] =
        state;
    if (emit) _emit(bookId, index, state);
  }

  void _emit(String bookId, int index, ChapterDownloadState state) {
    // 没有监听者时也更新最新值，便于后订阅方读取。
    _progress.value = BookDownloadProgress(
      bookId: bookId,
      chapterIndex: index,
      status: state.status,
      completedImages: state.completedImages,
      totalImages: state.totalImages,
      error: state.error,
    );
  }

  String _describeError(Object? error) {
    if (error == null) return '未知错误';
    final text = error
        .toString()
        .replaceFirst(RegExp(r'^Exception:\s*'), '')
        .trim();
    return text.isEmpty ? '未知错误' : text;
  }

  File _storeFile(Directory dir) {
    return File('${dir.path}${Platform.pathSeparator}$storeFileName');
  }

  void _loadFromDiskSync() {
    _loaded = true;
    final dir = _rootDir;
    if (dir == null) return;
    try {
      final file = _storeFile(dir);
      if (!file.existsSync()) return;
      _applyDecoded(jsonDecode(file.readAsStringSync()));
    } catch (_) {
      // 持久化文件损坏或不可读：按无下载记录处理。
    }
  }

  Future<void> _ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    final dir = _rootDir;
    if (dir == null) return;
    try {
      final file = _storeFile(dir);
      if (!await file.exists()) return;
      _applyDecoded(jsonDecode(await file.readAsString()));
    } catch (_) {
      // 读取失败按无下载记录处理。
    }
  }

  void _applyDecoded(Object? decoded) {
    final root = jsonMap(decoded);
    if (root == null) return;
    final books = jsonMap(root['books']) ?? root;
    for (final entry in books.entries) {
      final bookId = entry.key.toString().trim();
      if (bookId.isEmpty) continue;
      final indices = <int>{};
      for (final item in jsonList(entry.value)) {
        final index = jsonInt(item, fallback: -1);
        if (index >= 0) indices.add(index);
      }
      if (indices.isNotEmpty) {
        _downloaded.putIfAbsent(bookId, () => <int>{}).addAll(indices);
      }
    }
  }

  Future<void> _save() {
    final dir = _rootDir;
    if (dir == null) return Future<void>.value();
    final payload = <String, List<int>>{
      for (final entry in _downloaded.entries)
        if (entry.value.isNotEmpty) entry.key: (entry.value.toList()..sort()),
    };
    final text = jsonEncode(payload);
    _writeTail = _writeTail.then((_) async {
      try {
        await dir.create(recursive: true);
        final target = _storeFile(dir);
        final temp = File('${target.path}.tmp');
        await temp.writeAsString(text, flush: true);
        await temp.rename(target.path);
      } catch (_) {
        // 持久化失败不阻塞下载流程，内存状态仍保留。
      }
    });
    return _writeTail;
  }
}

/// 队列中的单个下载任务。
class _DownloadTask {
  _DownloadTask(this.generation, this.action, this.completer);

  final int generation;
  final Future<void> Function(int generation) action;
  final Completer<void> completer;
}

/// 一张待下载图片。
class _DownloadImage {
  const _DownloadImage(this.uri, this.referer);

  final Uri uri;
  final String? referer;
}

/// 单图下载结果。
class _ImageOutcome {
  const _ImageOutcome._({this.ok = false, this.cancelled = false, this.error});

  const _ImageOutcome.success() : this._(ok: true);

  const _ImageOutcome.cancelled() : this._(cancelled: true);

  const _ImageOutcome.failure(String error) : this._(error: error);

  final bool ok;
  final bool cancelled;
  final String? error;
}
