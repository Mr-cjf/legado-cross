/// 整本下载管理器：按目录逐章抓取并写入章节缓存，支持开始 / 暂停 / 继续 /
/// 取消、进度通知与持久化恢复，并与章节预加载互斥。
///
/// 纯逻辑层（[ChangeNotifier]）：不依赖 Widget，也不直接发起网络请求——章节
/// 抓取与缓存写入都交给注入的 [ReaderContentRepository]，这里只负责调度。
/// 因此单章抓取无法被中止：暂停 / 取消只在当前章抓取完成后停止后续章节。
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show ChangeNotifier;

import '../../features/reader/data/reader_content_repository.dart';
import '../../features/reader/data/reader_models.dart';
import 'reader_download_bridge.dart';
import 'reader_download_models.dart';
import 'reader_download_store.dart';

/// 单本书的下载任务运行时状态（仅内存；重启后由持久化状态恢复）。
class _DownloadJob {
  _DownloadJob(this.ref);

  /// 书籍 id（与书架条目、章节缓存主键一致）。
  String get bookId => ref.id;

  /// 内容目标（目录与正文缓存、书源信息的身份快照）。
  ContentBookRef ref;

  /// 已加载的目录；继续下载时复用，避免重复请求目录。
  List<ChapterInfo>? toc;

  /// 当前运行中的下载循环：同一本书同一时间只有一个（逐章串行）。
  Future<void>? loop;
}

/// 整本下载管理器。
///
/// - 同一本书的下载循环按章节串行（一次只抓一章），不同书之间互不阻塞；
/// - 每章抓取前用 [ReaderContentRepository.cachedChapterIndexes] 检查缓存，
///   已缓存章节直接跳过（不抓取、不重复写缓存）；
/// - 单章失败只递增 [ReaderDownloadProgress.errorCount] 并继续后续章节；
/// - 开始后 [isDownloading] 为 true，阅读器据此跳过该书的后台预加载，
///   避免与下载重复抓取。
class ReaderDownloadManager extends ChangeNotifier {
  ReaderDownloadManager({
    required this._content,
    required this._store,
    ReaderDownloadBridge? bridge,
    DateTime Function()? clock,
  }) : _bridge = bridge ?? ReaderDownloadBridge(),
       _clock = clock ?? DateTime.now;

  final ReaderContentRepository _content;
  final ReaderDownloadStore _store;
  final ReaderDownloadBridge _bridge;
  final DateTime Function() _clock;

  /// 每本书的最新进度（内存真源，与持久化保持同步）。
  final Map<String, ReaderDownloadProgress> _progress =
      <String, ReaderDownloadProgress>{};

  /// 每本书的运行时任务（目录、在途循环）。
  final Map<String, _DownloadJob> _jobs = <String, _DownloadJob>{};

  /// 已在原生侧启动前台通知（仅 Android）的书籍 id。
  final Set<String> _foregroundBooks = <String>{};

  /// 最近一次被开始 / 继续 / 恢复的书籍 id：无参 [pause] / [resume] /
  /// [cancel] 作用于它。
  String? _currentBookId;

  bool _disposed = false;

  // -------------------------------------------------------------------------
  // 只读状态
  // -------------------------------------------------------------------------

  /// 指定书的下载进度；从未开始过（也没有持久化记录）时为 null。
  ReaderDownloadProgress? progressFor(String bookId) => _progress[bookId];

  /// 全部已知的下载进度（只读快照，按书籍 id）。
  Map<String, ReaderDownloadProgress> get progress =>
      Map<String, ReaderDownloadProgress>.unmodifiable(_progress);

  /// 这本书是否正在下载；供
  /// [ReaderContentRepository.isDownloadingBook] 与预加载互斥使用。
  ///
  /// 只有 running 算「正在下载」：暂停 / 完成 / 取消 / 失败都不再占用抓取，
  /// 预加载可以正常补齐后续章节（继续下载时会自动跳过已缓存章节）。
  bool isDownloading(String bookId) =>
      _progress[bookId]?.status == ReaderDownloadStatus.running;

  /// 是否有任意一本书正在下载。
  bool get hasRunningDownload =>
      _progress.values.any((value) => value.status.isActive);

  // -------------------------------------------------------------------------
  // 开始 / 暂停 / 继续 / 取消
  // -------------------------------------------------------------------------

  /// 开始整本下载：目录全部章节逐章缓存，已缓存章节自动跳过。
  ///
  /// - 同一本书同一时间只跑一个下载循环，重复调用复用同一个 Future；
  /// - 取消 / 完成 / 失败后再次开始视为重新开始（错误计数清零，从第一章起
  ///   跳过已缓存章节，并重新加载目录，避免沿用已过期或已清理的旧目录）；
  ///   暂停中开始等价于继续（复用已加载的目录）；
  /// - 返回的 Future 在本次循环结束（全部章节尝试完毕、暂停或取消）时完成，
  ///   不向外抛出异常（失败记入状态与 [ReaderDownloadProgress.errorCount]）。
  Future<void> start(BookshelfBook book) async {
    final ref = ContentBookRef.fromShelfBook(book);
    _currentBookId = book.id;
    final job = _jobs[book.id] ?? _DownloadJob(ref);
    job.ref = ref;
    _jobs[book.id] = job;

    final current = _progress[book.id];
    final ReaderDownloadProgress base;
    if (current == null) {
      base = ReaderDownloadProgress(bookId: book.id, updatedAt: _clock());
      // 新任务：目录尚未加载。
      job.toc = null;
    } else if (current.status == ReaderDownloadStatus.paused) {
      // 暂停中再次开始：等价于继续，保留已累计的错误计数与已加载的目录。
      base = current;
    } else {
      // 重新开始：错误计数清零，进度以实际缓存为准重新统计；旧目录可能已过期
      // 或随缓存清理失效，丢弃后由下载循环重新 loadTocFor。
      base = current.copyWith(errorCount: 0);
      job.toc = null;
    }
    // running 必须写盘：进程被杀后由 [restore] 读回并降级为 paused，
    // 才能让用户看到「上次未跑完」的任务而不是从未开始。
    await _applyAndPersist(
      base.copyWith(
        status: ReaderDownloadStatus.running,
        currentIndex: -1,
        updatedAt: _clock(),
      ),
    );
    await _ensureLoop(job);
  }

  /// 暂停：当前章抓取完成后不再继续后续章节（在飞请求无法中止）。
  ///
  /// [bookId] 省略时作用于最近一次开始 / 继续的书。状态立即变为 paused。
  Future<void> pause([String? bookId]) async {
    final id = bookId ?? _currentBookId;
    if (id == null) return;
    final current = _progress[id];
    if (current == null || current.status != ReaderDownloadStatus.running) {
      return;
    }
    await _applyAndPersist(
      current.copyWith(
        status: ReaderDownloadStatus.paused,
        updatedAt: _clock(),
      ),
    );
    await _stopForeground(id);
  }

  /// 继续：从第一个未缓存章节继续（已缓存章节自动跳过）。
  ///
  /// [bookId] 省略时作用于最近一次开始 / 继续的书。只对 paused / failed
  /// 生效；已完成、已取消或从无记录时不做任何事。
  Future<void> resume([String? bookId]) async {
    final id = bookId ?? _currentBookId;
    if (id == null) return;
    final job = _jobs[id];
    final current = _progress[id];
    if (job == null || current == null) return;
    if (current.status != ReaderDownloadStatus.paused &&
        current.status != ReaderDownloadStatus.failed) {
      return;
    }
    _currentBookId = id;
    await _applyAndPersist(
      current.copyWith(
        status: ReaderDownloadStatus.running,
        currentIndex: -1,
        updatedAt: _clock(),
      ),
    );
    await _ensureLoop(job);
  }

  /// 取消：停止调度并把状态置为 cancelled；已缓存章节保留（不清理缓存）。
  ///
  /// [bookId] 省略时作用于最近一次开始 / 继续的书。
  /// 终态（完成 / 完成但有失败章节 / 已取消 / 失败）不会被改写为 cancelled：
  /// 终态结果已经确定，不能被一次迟到的取消覆盖。
  Future<void> cancel([String? bookId]) async {
    final id = bookId ?? _currentBookId;
    if (id == null) return;
    final current = _progress[id];
    if (current == null || current.status.isTerminal) return;
    await _applyAndPersist(
      current.copyWith(
        status: ReaderDownloadStatus.cancelled,
        currentIndex: -1,
        updatedAt: _clock(),
      ),
    );
    await _stopForeground(id);
  }

  // -------------------------------------------------------------------------
  // 启动恢复
  // -------------------------------------------------------------------------

  /// 启动恢复：读取每本书的持久化下载状态。
  ///
  /// 上次进程退出时仍在进行的任务降级为暂停（不自动继续联网），并把暂停态
  /// 写回存储；已有运行中任务的书以内存状态为准，不被磁盘内容覆盖。
  Future<void> restore(Iterable<BookshelfBook> books) async {
    for (final book in books) {
      final ref = ContentBookRef.fromShelfBook(book);
      final job = _jobs[book.id] ?? _DownloadJob(ref);
      job.ref = ref;
      _jobs[book.id] = job;
      if (_progress.containsKey(book.id)) continue;
      // 读取失败只跳过这本书，不影响其它书的恢复，也不写入任何假状态。
      final ReaderDownloadProgress? stored;
      try {
        stored = await _store.load(book.id);
      } catch (_) {
        continue;
      }
      if (stored == null) continue;
      final restored = stored.normalizedForRestore();
      _apply(restored);
      if (restored != stored) {
        try {
          await _store.save(restored);
        } catch (_) {
          // 写回失败只影响下次恢复的降级时机，内存状态已生效。
        }
      }
      // idle（未开始 / 无法识别的持久化状态）没有可继续的任务，不设为当前任务。
      if (!restored.status.isTerminal &&
          restored.status != ReaderDownloadStatus.idle) {
        _currentBookId ??= book.id;
      }
    }
  }

  // -------------------------------------------------------------------------
  // 下载循环
  // -------------------------------------------------------------------------

  /// 保证某本书有且只有一个运行中的下载循环。
  ///
  /// 循环退出时若状态仍是 running（暂停后立刻恢复 / 重新开始，正好落在旧循环
  /// 退出到 whenComplete 之间的窗口里，此时 [resume] / [start] 只能看到即将
  /// 结束的旧循环），这里接续一个新循环，避免进入「状态 running 但没有循环」
  /// 的死状态——那种情况下不会有其它事件再启动下载。
  Future<void> _ensureLoop(_DownloadJob job) {
    final running = job.loop;
    if (running != null) return running;
    late final Future<void> loop;
    loop = _runLoop(job).whenComplete(() async {
      if (identical(job.loop, loop)) job.loop = null;
      if (_disposed) return;
      if (_progress[job.bookId]?.status != ReaderDownloadStatus.running) return;
      // 等待新循环：复用旧循环的调用方会一并等待接续后的循环。
      await _ensureLoop(job);
    });
    job.loop = loop;
    return loop;
  }

  Future<void> _runLoop(_DownloadJob job) async {
    final bookId = job.bookId;
    final ref = job.ref;
    try {
      var toc = job.toc;
      if (toc == null) {
        toc = await _content.loadTocFor(ref);
        job.toc = toc;
      }
      if (ref.isDemo) {
        // 演示书籍正文内置，全部章节天然可离线阅读：直接记为完成。
        await _applyAndPersist(
          _progressOf(bookId).copyWith(
            status: ReaderDownloadStatus.completed,
            total: toc.length,
            done: toc.length,
            currentIndex: -1,
            updatedAt: _clock(),
          ),
        );
        await _stopForeground(bookId);
        return;
      }
      if (_shouldStop(bookId)) {
        await _stopForeground(bookId);
        return;
      }
      await _applyAndPersist(
        _progressOf(bookId).copyWith(total: toc.length, updatedAt: _clock()),
      );
      await _startForeground(job, toc.length);

      // 目录范围内最近一次读到的已缓存章节集合，循环结束时用它判定终态。
      var cachedNow = <int>{};
      for (var index = 0; index < toc.length; index++) {
        if (_shouldStop(bookId)) break;
        final cached = await _content.cachedChapterIndexes(bookId);
        cachedNow = cached;
        if (cached.contains(index)) {
          // 已缓存章节直接跳过，不重复抓取。
          await _applyAndPersist(
            _progressOf(bookId).copyWith(
              done: _doneCount(cached, toc.length),
              updatedAt: _clock(),
            ),
          );
          continue;
        }
        await _applyAndPersist(
          _progressOf(bookId).copyWith(
            currentIndex: index,
            done: _doneCount(cached, toc.length),
            updatedAt: _clock(),
          ),
        );
        var failed = false;
        try {
          final chapter = await _content.loadChapterFor(ref, index);
          if (chapter.content.isEmpty && !chapter.hasBlocks) failed = true;
        } catch (_) {
          // 单章失败不中断整本下载：记录后继续后续章节。
          failed = true;
        }
        final after = await _content.cachedChapterIndexes(bookId);
        cachedNow = after;
        if (!after.contains(index)) failed = true;
        final errors = _progressOf(bookId).errorCount + (failed ? 1 : 0);
        await _applyAndPersist(
          _progressOf(bookId).copyWith(
            done: _doneCount(after, toc.length),
            errorCount: errors,
            updatedAt: _clock(),
          ),
        );
        await _updateForeground(job, toc.length);
      }

      if (_shouldStop(bookId)) {
        await _stopForeground(bookId);
        return;
      }
      final finished = _progressOf(bookId);
      // 终态按「目录章节是否全部已缓存」判定：失败章节补齐后应记为
      // completed（errorCount 是累计失败次数，只增不减，不能作为终态依据），
      // 仍有未缓存章节且累计过失败才记为 completedWithErrors。
      final allCached =
          toc.isNotEmpty && _doneCount(cachedNow, toc.length) == toc.length;
      final status =
          allCached || finished.errorCount == 0
              ? ReaderDownloadStatus.completed
              : ReaderDownloadStatus.completedWithErrors;
      await _applyAndPersist(
        finished.copyWith(
          status: status,
          currentIndex: -1,
          updatedAt: _clock(),
        ),
      );
      await _stopForeground(bookId);
    } catch (_) {
      // 目录加载失败等无法继续的错误：整任务失败，已缓存章节保留。
      // 任务级失败不计入 errorCount（它统计的是失败章节数）。
      if (!_shouldStop(bookId)) {
        await _applyAndPersist(
          _progressOf(bookId).copyWith(
            status: ReaderDownloadStatus.failed,
            currentIndex: -1,
            updatedAt: _clock(),
          ),
        );
      }
      await _stopForeground(bookId);
    }
  }

  /// 是否应停止当前循环：已释放，或状态已不是 running（暂停 / 取消）。
  bool _shouldStop(String bookId) {
    if (_disposed) return true;
    return _progress[bookId]?.status != ReaderDownloadStatus.running;
  }

  /// 目录范围内已缓存的章节数（进度 done 的取值）。
  int _doneCount(Set<int> cached, int total) {
    var count = 0;
    for (final index in cached) {
      if (index >= 0 && index < total) count += 1;
    }
    return count;
  }

  // -------------------------------------------------------------------------
  // 进度与持久化
  // -------------------------------------------------------------------------

  ReaderDownloadProgress _progressOf(String bookId) =>
      _progress[bookId] ??
      ReaderDownloadProgress(bookId: bookId, updatedAt: _clock());

  /// 更新内存进度并通知界面（[dispose] 后不再通知）。
  void _apply(ReaderDownloadProgress next) {
    _progress[next.bookId] = next;
    if (!_disposed) notifyListeners();
  }

  Future<void> _applyAndPersist(ReaderDownloadProgress next) async {
    _apply(next);
    try {
      await _store.save(next);
    } catch (_) {
      // 持久化失败不改变内存状态，也不打断下载循环：状态仍以内存为真源。
    }
  }

  // -------------------------------------------------------------------------
  // 平台前台服务通知（仅 Android 生效）
  // -------------------------------------------------------------------------

  String _notificationTitle(_DownloadJob job) {
    final title = job.ref.title.trim();
    return title.isEmpty ? '整本下载' : title;
  }

  Future<void> _startForeground(_DownloadJob job, int total) async {
    final bookId = job.bookId;
    if (!_bridge.isSupported || _foregroundBooks.contains(bookId)) return;
    _foregroundBooks.add(bookId);
    try {
      await _bridge.startForeground(
        bookId: bookId,
        title: _notificationTitle(job),
        total: total,
      );
    } catch (_) {
      // 平台通知失败不影响下载：撤销登记，后续章节可再次尝试。
      _foregroundBooks.remove(bookId);
    }
  }

  Future<void> _updateForeground(_DownloadJob job, int total) async {
    final bookId = job.bookId;
    if (!_foregroundBooks.contains(bookId)) return;
    try {
      await _bridge.updateProgress(
        bookId: bookId,
        title: _notificationTitle(job),
        total: total,
        done: _progressOf(bookId).done,
      );
    } catch (_) {
      // 通知进度更新失败不影响下载调度。
    }
  }

  Future<void> _stopForeground(String bookId) async {
    if (!_foregroundBooks.remove(bookId)) return;
    try {
      await _bridge.stop(bookId: bookId);
    } catch (_) {
      // 通知停止失败不影响下载状态。
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
