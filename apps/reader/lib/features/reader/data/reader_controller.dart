/// 阅读器状态控制器：书架、阅读进度、样式设置与内容仓库的统一入口。
///
/// 所有持久化写入都先更新内存状态并通知界面，再异步写存储；
/// 存储失败不抛出异常（由 [ReaderStorage] 实现兜底）。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show ChangeNotifier;

import '../../../core/legado_core.dart';
import '../../../core/platform/network_type_probe.dart';
import '../../../core/parser/offline_sample.dart';
import 'demo_books.dart';
import 'reader_content_repository.dart';
import 'reader_models.dart';
import 'reader_settings.dart';
import 'reader_storage.dart';

/// 加入书架的结果状态。
enum AddToShelfStatus {
  /// 新加入书架。
  added,

  /// 已在书架（按书架 id 或同来源 + 同书籍地址判定），不重复加入。
  alreadyPresent,

  /// 没有可加入的试读书（仅 [ReaderController.commitTrialToShelf] 使用）。
  notFound,
}

/// 加入书架的结果。
class AddToShelfResult {
  const AddToShelfResult({required this.status, this.book});

  final AddToShelfStatus status;

  /// 新加入的书，或已存在的书架条目。
  final BookshelfBook? book;

  bool get added => status == AddToShelfStatus.added;
  bool get alreadyPresent => status == AddToShelfStatus.alreadyPresent;
  bool get notFound => status == AddToShelfStatus.notFound;
}

/// 换源的结果状态。
enum SwitchSourceStatus {
  /// 书架条目已更换来源（保留书架 id）。
  switched,

  /// 试读书已更换来源（保留试读书 id）。
  trialSwitched,

  /// 目标来源与当前一致，未做变更。
  unchanged,

  /// 找不到指定 id 的书架书或试读书。
  notFound,

  /// 书架中已有另一条目属于目标来源的同一本书（同一书源 + 同书籍地址）。
  conflict,
}

/// 离线回放样本不允许作为书架条目或换源目标时抛出，[message] 可直接展示。
class OfflineReplayTargetException implements Exception {
  const OfflineReplayTargetException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 换源的结果。
class SwitchSourceResult {
  const SwitchSourceResult({
    required this.status,
    this.book,
    this.conflictBook,
  });

  final SwitchSourceStatus status;

  /// 变更后的书（unchanged 时为当前原样条目）。
  final BookshelfBook? book;

  /// 发生 conflict 时，书架中已存在的冲突条目。
  final BookshelfBook? conflictBook;

  bool get switched =>
      status == SwitchSourceStatus.switched ||
      status == SwitchSourceStatus.trialSwitched;
}

/// 阅读器全局状态。
class ReaderController extends ChangeNotifier {
  ReaderController({
    required ReaderStorage storage,
    AppServices? services,
    this.progressSaveDebounce = const Duration(milliseconds: 250),
    WifiOrUnknownProbe? isWifiOrUnknown,
  }) : _storage = storage,
       _isWifiOrUnknown =
           isWifiOrUnknown ?? const NetworkTypeProbe().isWifiOrUnknown,
       content = ReaderContentRepository(storage: storage, services: services);

  /// 角色名册等原始存储（多角色朗读与阅读页共用同一存储实例）。
  ReaderStorage get storage => _storage;

  final ReaderStorage _storage;

  /// 网络门控判定（仅 WiFi 预加载用）：返回 true 表示 WiFi 或无法判断（放行）。
  /// 可注入；默认 Android 走原生通道，其它平台直接放行。
  final WifiOrUnknownProbe _isWifiOrUnknown;

  /// 控制器侧网络判定超时：超时按未知处理（放行）。
  static const Duration networkProbeTimeout = Duration(seconds: 1);

  /// 目录与正文仓库（界面直接用于加载章节）。
  final ReaderContentRepository content;

  /// 进度持久化的去抖间隔（频繁滚动时减少写盘次数）。
  final Duration progressSaveDebounce;

  static const String shelfKey = 'reader.shelf.v1';
  static const String progressKey = 'reader.progress.v1';
  static const String settingsKey = 'reader.settings.v1';
  static const String lastBookKey = 'reader.lastBook.v1';
  static const String bookmarksKey = 'reader.bookmarks.v1';

  List<BookshelfBook> _books = <BookshelfBook>[];
  final Map<String, ReadingProgress> _progress = <String, ReadingProgress>{};
  final Map<String, List<int>> _bookmarks = <String, List<int>>{};
  ReaderSettings _settings = ReaderSettings.moduDefaults;
  String? _lastBookId;
  String? _lastActiveBookId;
  TrialSession? _trialSession;
  bool _loaded = false;
  String? _loadError;
  Future<void>? _loading;
  Timer? _persistTimer;
  bool _progressDirty = false;

  // -------------------------------------------------------------------------
  // 只读状态
  // -------------------------------------------------------------------------

  bool get isLoaded => _loaded;

  /// 加载持久化数据时出现的异常说明（正常为 null）。
  String? get loadError => _loadError;

  ReaderSettings get settings => _settings;

  /// 书架上的全部书籍。
  List<BookshelfBook> get books => List<BookshelfBook>.unmodifiable(_books);

  bool get hasBooks => _books.isNotEmpty;

  /// 最近加入的演示书籍是否已在书架中。
  bool get hasDemoBooks =>
      _books.any((book) => demoBooks.any((demo) => demo.id == book.id));

  /// 所有书籍都读完时为 true（用于空状态/提示）。
  bool get allFinished =>
      _books.isNotEmpty && _books.every((book) => progressFor(book)?.isFinished ?? false);

  /// 当前试读会话（没有试读时为 null）；仅内存，不写入书架与正式进度。
  TrialSession? get trialSession => _trialSession;

  /// 上次阅读的书籍（重开应用后继续阅读），找不到时回退到书架第一本。
  BookshelfBook? get lastReadBook {
    final id = _lastBookId;
    if (id != null) {
      final book = findBook(id);
      if (book != null) return book;
    }
    return _books.isEmpty ? null : _books.first;
  }

  /// 最近阅读（或被操作）的那本在读的书；没有未读完的书时返回书架第一本。
  BookshelfBook? get continueReadingBook {
    final active = _lastActiveBookId == null ? null : findBook(_lastActiveBookId!);
    if (active != null && !(progressFor(active)?.isFinished ?? false)) {
      return active;
    }
    final last = lastReadBook;
    if (last != null && !(progressFor(last)?.isFinished ?? false)) return last;
    for (final book in _books) {
      if (!(progressFor(book)?.isFinished ?? false)) return book;
    }
    return _books.isEmpty ? null : _books.first;
  }

  BookshelfBook? findBook(String id) {
    for (final book in _books) {
      if (book.id == id) return book;
    }
    return null;
  }

  /// 指定 id 是否已在书架。
  bool isInShelf(String bookId) => findBook(bookId) != null;

  /// 指定 id 是否是当前试读书（已在书架的书不算试读）。
  bool isTrialBook(String bookId) =>
      _trialSession?.bookId == bookId && findBook(bookId) == null;

  ReadingProgress? progressFor(BookshelfBook book) {
    return _progress[book.id] ?? progressForId(book.id);
  }

  /// 指定书的进度：书架进度优先，没有时回退当前试读会话的进度。
  ReadingProgress? progressForId(String bookId) {
    final stored = _progress[bookId];
    if (stored != null) return stored;
    final trial = _trialSession;
    if (trial != null && trial.bookId == bookId) return trial.progress;
    return null;
  }

  /// 指定书的书签章节（升序去重）；试读返回临时书签。
  List<int> bookmarksFor(String bookId) {
    final stored = _bookmarks[bookId];
    if (stored != null) return stored;
    final trial = _trialSession;
    if (trial != null && trial.bookId == bookId) {
      return List<int>.unmodifiable(trial.bookmarks);
    }
    return const <int>[];
  }

  /// 指定分组下的书籍，保持书架顺序。
  List<BookshelfBook> booksFor(ShelfFilter filter) {
    if (filter == ShelfFilter.all) return books;
    return List<BookshelfBook>.unmodifiable(
      _books.where((book) {
        final progress = progressFor(book);
        if (filter == ShelfFilter.reading) {
          return progress != null && progress.hasStarted && !progress.isFinished;
        }
        return progress != null && progress.isFinished;
      }),
    );
  }

  /// 分组下的书籍数量（用于筛选标签上的计数）。
  int countFor(ShelfFilter filter) => booksFor(filter).length;

  /// 本机可离线阅读的章节总数（演示书籍全部章节 + 网络书籍的已缓存章节）。
  Future<int> offlineChapterCount() async {
    var total = 0;
    for (final book in _books) {
      total += await content.cachedChapterCount(book);
    }
    return total;
  }

  // -------------------------------------------------------------------------
  // 阅读形态（书源类型分派）
  // -------------------------------------------------------------------------

  /// 按书源字段判定阅读形态：`bookSourceType == 2` 为图文流，其余为文字排版。
  SourceReadingKind readingKindOfSource(BookSource source) =>
      readingKindOf(source);

  /// 按书籍所属书源判定阅读形态（演示书、书源缺失时回退文字排版）。
  Future<SourceReadingKind> readingKindFor(BookshelfBook book) async {
    if (!book.isNetwork) return SourceReadingKind.text;
    return content.readingKindForRef(ContentBookRef.fromShelfBook(book));
  }

  /// 按书架书或试读书的 id 判定阅读形态（找不到时回退文字排版）。
  Future<SourceReadingKind> readingKindForId(String bookId) async {
    final shelf = findBook(bookId);
    if (shelf != null) return readingKindFor(shelf);
    final trial = _trialSession;
    if (trial != null && trial.bookId == bookId) {
      return readingKindFor(trial.book);
    }
    return SourceReadingKind.text;
  }

  // -------------------------------------------------------------------------
  // 后台预加载
  // -------------------------------------------------------------------------

  /// 整本下载运行标记（S3 接入点）：返回 true 时跳过该书的后台预加载，
  /// 由下载任务负责后续章节；未接入时保持 null。
  bool Function(String bookId)? downloadRunning;

  /// 读完当前章后后台预加载后续章节：读取 [ReaderSettings.preloadChapterCount]
  /// （默认 1，0 表示关闭），把实际抓取交给
  /// [ReaderContentRepository.prefetchAfter]。
  ///
  /// 图片预取：同时传入 [ReaderSettings.preloadImageCount]（默认 2，0=关闭），
  /// 仓库按「有效图片预取章数 = min(preloadImageCount, preloadChapterCount)」
  /// 封顶（两者默认下有效 1 章；章节预取调到 ≥2 时图片按 preloadImageCount 生效）。
  ///
  /// 仅 WiFi 预加载门控：`ReaderSettings.preloadWifiOnly` 为 true 且探测表明
  /// 明确处于非 WiFi 网络时，正文与图片预取一并跳过；WiFi、未知、探测失败或
  /// 超时一律放行（fail-open）。该门控只作用于预加载，不影响当前章加载与整本
  /// 下载。
  ///
  /// 不阻塞界面、不抛出；整本下载运行期间跳过。返回的 Future 在本次登记的
  /// 章节处理完时完成（阅读页以 unawaited 触发）。
  Future<void> prefetchAfter(BookshelfBook book, int chapterIndex) async {
    final count = _settings.preloadChapterCount;
    if (count <= 0) return;
    if (downloadRunning?.call(book.id) ?? false) return;
    if (_settings.preloadWifiOnly && !await _networkAllowsPrefetch()) return;
    // 等待网络判定期间设置或下载状态可能变化：放行前再确认一次。
    final latestCount = _settings.preloadChapterCount;
    if (latestCount <= 0) return;
    if (downloadRunning?.call(book.id) ?? false) return;
    // 预取任务执行期间若下载开始，仓库会在下一章前检查 isDownloadingBook 并
    // 让出；该钩子只在装配处接线一次（main.dart 启动装配与测试夹具），这里
    // 不再每次预取重写，避免覆盖装配方设置的钩子。
    await content.prefetchAfter(
      ContentBookRef.fromShelfBook(book),
      chapterIndex,
      count: latestCount,
      imageCount: _settings.preloadImageCount,
    );
  }

  /// 仅 WiFi 预加载门控的网络判定：探测抛异常或超时一律放行（fail-open）。
  Future<bool> _networkAllowsPrefetch() async {
    try {
      return await _isWifiOrUnknown().timeout(networkProbeTimeout);
    } catch (_) {
      return true;
    }
  }

  // -------------------------------------------------------------------------
  // 加载与持久化
  // -------------------------------------------------------------------------

  /// 从存储恢复书架、进度、样式与上次阅读记录。重复调用返回同一个 Future。
  Future<void> load() => _loading ??= _loadInternal();

  Future<void> _loadInternal() async {
    try {
      final shelfRaw = await _storage.readString(shelfKey);
      final progressRaw = await _storage.readString(progressKey);
      final settingsRaw = await _storage.readString(settingsKey);
      final lastRaw = await _storage.readString(lastBookKey);
      final bookmarksRaw = await _storage.readString(bookmarksKey);

      _books = _decodeShelf(shelfRaw);
      _progress
        ..clear()
        ..addAll(_decodeProgress(progressRaw));
      _bookmarks
        ..clear()
        ..addAll(_decodeBookmarks(bookmarksRaw));
      final decodedSettings = _decodeJson(settingsRaw);
      _settings = decodedSettings == null &&
              (settingsRaw == null || settingsRaw.trim().isEmpty)
          ? ReaderSettings.moduDefaults
          : ReaderSettings.fromJson(decodedSettings);
      final lastBookId = (lastRaw ?? '').trim();
      _lastBookId = lastBookId.isEmpty ? null : lastBookId;
      _lastActiveBookId = _lastBookId;
      _loadError = null;
    } catch (error) {
      _loadError = error.toString();
    } finally {
      _loaded = true;
      notifyListeners();
    }
  }

  static List<BookshelfBook> _decodeShelf(String? raw) {
    final decoded = _decodeJson(raw);
    if (decoded is! List) return <BookshelfBook>[];
    final seen = <String>{};
    final result = <BookshelfBook>[];
    for (final item in decoded) {
      final book = BookshelfBook.tryFromJson(item);
      if (book == null) continue;
      if (!seen.add(book.id)) continue;
      result.add(book);
    }
    return result;
  }

  static Map<String, ReadingProgress> _decodeProgress(String? raw) {
    final decoded = _decodeJson(raw);
    if (decoded is! Map) return <String, ReadingProgress>{};
    final result = <String, ReadingProgress>{};
    decoded.forEach((key, value) {
      final progress = ReadingProgress.tryFromJson(value);
      if (progress != null) result[progress.bookId] = progress;
    });
    return result;
  }

  static Map<String, List<int>> _decodeBookmarks(String? raw) {
    final decoded = _decodeJson(raw);
    if (decoded is! Map) return <String, List<int>>{};
    final result = <String, List<int>>{};
    decoded.forEach((key, value) {
      final id = key.toString().trim();
      if (id.isEmpty) return;
      final chapters = <int>[];
      for (final item in jsonList(value)) {
        if (item is int) {
          chapters.add(item);
        } else if (item is num) {
          chapters.add(item.round());
        } else if (item is String) {
          final parsed = int.tryParse(item.trim());
          if (parsed != null) chapters.add(parsed);
        }
      }
      final normalized = normalizeBookmarks(chapters);
      if (normalized.isNotEmpty) result[id] = normalized;
    });
    return result;
  }

  static Object? _decodeJson(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      return jsonDecode(raw);
    } catch (_) {
      return null;
    }
  }

  /// 立即持久化书架、进度、样式与上次阅读记录（例如应用退到后台时）。
  Future<void> flush() async {
    _persistTimer?.cancel();
    _persistTimer = null;
    if (_progressDirty) {
      _progressDirty = false;
      await _persistProgress();
    }
    await Future.wait<void>(<Future<void>>[
      _persistShelf(),
      _persistSettings(),
      _persistLastBook(),
      _persistBookmarks(),
    ]);
  }

  static String _encodeShelf(List<BookshelfBook> books) {
    return jsonEncode(<Map<String, dynamic>>[
      for (final book in books) book.toJson(),
    ]);
  }

  static String _encodeProgress(Map<String, ReadingProgress> progress) {
    return jsonEncode(<String, dynamic>{
      for (final entry in progress.entries) entry.key: entry.value.toJson(),
    });
  }

  static String _encodeBookmarks(Map<String, List<int>> bookmarks) {
    return jsonEncode(<String, dynamic>{
      for (final entry in bookmarks.entries)
        if (entry.value.isNotEmpty) entry.key: entry.value,
    });
  }

  Future<void> _persistShelf() {
    return _storage.writeString(shelfKey, _encodeShelf(_books));
  }

  Future<void> _persistProgress() {
    return _storage.writeString(progressKey, _encodeProgress(_progress));
  }

  Future<void> _persistBookmarks() {
    return _storage.writeString(bookmarksKey, _encodeBookmarks(_bookmarks));
  }

  Future<void> _persistSettings() {
    return _storage.writeString(settingsKey, jsonEncode(_settings.toJson()));
  }

  Future<void> _persistLastBook() {
    return _storage.writeString(lastBookKey, _lastBookId ?? '');
  }

  /// 写入单个键并返回本次是否成功落盘。
  ///
  /// [FileReaderStorage] 通过 [FileReaderStorage.tryWriteString] 获取本次写入
  /// 自己的结果，不依赖会被其它 key 并发写入改写的全局 isDegraded。
  Future<bool> _writeChecked(String key, String value) async {
    final storage = _storage;
    if (storage is FileReaderStorage) {
      return storage.tryWriteString(key, value);
    }
    await storage.writeString(key, value);
    return true;
  }

  /// 删除单个键并返回本次是否成功移除。
  Future<bool> _removeChecked(String key) async {
    final storage = _storage;
    if (storage is FileReaderStorage) {
      return storage.tryRemove(key);
    }
    await storage.remove(key);
    return true;
  }

  /// 顺序写入多个键；任一写入失败时把已尝试键（含失败键）恢复到写入前的值，
  /// 再把异常抛给调用方。
  ///
  /// 回滚自身失败时抛出包含原始异常与失败键的新异常，表明恢复不完整；
  /// 磁盘持续故障时不保证事务强原子。
  Future<void> _writeTransaction(Map<String, String> entries) async {
    final previous = <String, String?>{};
    final attempted = <String>[];
    try {
      for (final entry in entries.entries) {
        previous[entry.key] = await _storage.readString(entry.key);
        attempted.add(entry.key);
        final persisted = await _writeChecked(entry.key, entry.value);
        if (!persisted) {
          throw StateError('写入存储失败：${entry.key}');
        }
      }
    } catch (error, stackTrace) {
      final rollbackFailed = <String>[];
      for (final key in attempted.reversed) {
        final old = previous[key];
        try {
          final restored = old == null
              ? await _removeChecked(key)
              : await _writeChecked(key, old);
          if (!restored) rollbackFailed.add(key);
        } catch (_) {
          rollbackFailed.add(key);
        }
      }
      if (rollbackFailed.isNotEmpty) {
        throw StateError(
          '写入存储失败，且事务回滚不完整：$error；'
          '恢复失败的键：${rollbackFailed.join(', ')}',
        );
      }
      Error.throwWithStackTrace(error, stackTrace);
    }
  }

  // -------------------------------------------------------------------------
  // 书架操作
  // -------------------------------------------------------------------------

  /// 加入内置演示书籍（已存在的跳过）。
  Future<int> addDemoBooks({DateTime? now}) async {
    final added = <String>[];
    final timestamp = now ?? DateTime.now();
    for (final demo in demoBooks) {
      if (_books.any((book) => book.id == demo.id)) continue;
      _books.add(demo.toShelfBook(now: timestamp));
      added.add(demo.id);
    }
    if (added.isEmpty) return 0;
    notifyListeners();
    await _persistShelf();
    return added.length;
  }

  /// 重新读取本机书架（书源草案确认保存后刷新展示）。
  ///
  /// 仅当存储中的书架内容与内存不同才替换并通知；读取失败保持原状。
  Future<void> reloadShelf() async {
    try {
      final shelfRaw = await _storage.readString(shelfKey);
      final next = _decodeShelf(shelfRaw);
      final before = _encodeShelf(_books);
      final after = _encodeShelf(next);
      if (before == after) return;
      _books = next;
      notifyListeners();
    } catch (_) {
      // 读取失败保持当前书架。
    }
  }

  /// 查找与 [book] 视为同一本的书架条目：同 id，或同为网络书且同来源 + 同书籍地址。
  BookshelfBook? _findDuplicate(BookshelfBook book) {
    final sourceUrl = book.sourceUrl.trim();
    final bookUrl = book.bookUrl.trim();
    for (final item in _books) {
      if (item.id == book.id) return item;
      if (book.isNetwork &&
          item.isNetwork &&
          sourceUrl.isNotEmpty &&
          bookUrl.isNotEmpty &&
          item.sourceUrl.trim() == sourceUrl &&
          item.bookUrl.trim() == bookUrl) {
        return item;
      }
    }
    return null;
  }

  static ReadingProgress _progressForBookId(
    ReadingProgress progress,
    String bookId,
  ) {
    if (progress.bookId == bookId) return progress;
    return ReadingProgress(
      bookId: bookId,
      chapterIndex: progress.chapterIndex,
      charOffset: progress.charOffset,
      chapterLength: progress.chapterLength,
      chapterCount: progress.chapterCount,
      updatedAt: progress.updatedAt,
    );
  }

  /// 命中书架已有条目时：合并匹配的试读会话（进度取较新者、书签合并去重）
  /// 进 [target]，经 [_writeTransaction] 持久化后清除试读会话。
  ///
  /// - [promoteTrial] 为 false 或没有匹配的试读会话时不改动试读会话，直接返回已有条目。
  /// - 写入失败时恢复内存中的进度、书签与试读会话并重新抛出异常。
  Future<AddToShelfResult> _mergeAlreadyPresent({
    required BookshelfBook book,
    required BookshelfBook existing,
    required bool promoteTrial,
  }) async {
    final session = _trialSession;
    if (session == null || !promoteTrial) {
      return AddToShelfResult(
        status: AddToShelfStatus.alreadyPresent,
        book: existing,
      );
    }
    final sessionShelf = _findDuplicate(session.book);
    if (session.bookId != book.id && sessionShelf == null) {
      return AddToShelfResult(
        status: AddToShelfStatus.alreadyPresent,
        book: existing,
      );
    }
    final target = sessionShelf ?? existing;
    final existingProgress = _progress[target.id];
    final trialProgress = _progressForBookId(session.progress, target.id);
    final mergedProgress =
        existingProgress == null ||
            session.progress.updatedAt.isAfter(existingProgress.updatedAt)
        ? trialProgress
        : existingProgress;
    final mergedBookmarks = normalizeBookmarks(<int>[
      ...(_bookmarks[target.id] ?? const <int>[]),
      ...session.bookmarks,
    ]);

    final prevProgress = Map<String, ReadingProgress>.of(_progress);
    final prevBookmarks = Map<String, List<int>>.of(_bookmarks);
    final prevTrial = _trialSession;

    _progress[target.id] = mergedProgress;
    if (mergedBookmarks.isNotEmpty) _bookmarks[target.id] = mergedBookmarks;
    _trialSession = null;
    notifyListeners();

    try {
      await _writeTransaction(<String, String>{
        progressKey: _encodeProgress(_progress),
        bookmarksKey: _encodeBookmarks(_bookmarks),
      });
    } catch (_) {
      _progress
        ..clear()
        ..addAll(prevProgress);
      _bookmarks
        ..clear()
        ..addAll(prevBookmarks);
      _trialSession = prevTrial;
      notifyListeners();
      rethrow;
    }

    return AddToShelfResult(
      status: AddToShelfStatus.alreadyPresent,
      book: target,
    );
  }

  /// 原子地把书加入书架：书架条目、初始进度与书签一次性提交。
  ///
  /// - 已在书架（同 id 或同来源 + 同书籍地址）时返回 [AddToShelfStatus.alreadyPresent]，
  ///   不重复加入、不覆盖已有进度；匹配的试读会话会把进度（取较新者）与书签
  ///   （合并去重）并入已有条目后清除。
  /// - [initialProgress] 缺省时沿用同 id 试读会话的进度；[bookmarks] 与试读书签合并。
  /// - 写入失败时恢复全部内存状态并重新抛出异常，不留下半成功状态。
  Future<AddToShelfResult> commitAddToShelf({
    required BookshelfBook book,
    ReadingProgress? initialProgress,
    Iterable<int>? bookmarks,
    bool promoteTrial = true,
  }) async {
    var resolved = book;
    if (resolved.isNetwork) {
      final source = await _findSourceForTarget(resolved.sourceUrl);
      if (_isOfflineReplayTarget(
        source,
        bookUrl: resolved.bookUrl,
        tocUrl: resolved.tocUrl,
      )) {
        throw const OfflineReplayTargetException(
          '离线回放样本暂不支持加入书架，仍可阅读。',
        );
      }
      if (resolved.sourceName.trim().isEmpty && source != null) {
        final name = source.bookSourceName.trim();
        if (name.isNotEmpty) resolved = resolved.copyWith(sourceName: name);
      }
    }

    // 书源查询是异步的：恢复后统一去重，避免并发提交重复入架。
    final existingAfterAwait = _findDuplicate(resolved);
    if (existingAfterAwait != null) {
      return _mergeAlreadyPresent(
        book: resolved,
        existing: existingAfterAwait,
        promoteTrial: promoteTrial,
      );
    }

    final trial = promoteTrial && _trialSession?.bookId == resolved.id
        ? _trialSession
        : null;
    final progressSource = initialProgress ?? trial?.progress;
    final progress = progressSource == null
        ? null
        : _progressForBookId(progressSource, resolved.id);
    final mergedBookmarks = normalizeBookmarks(<int>[
      ...?bookmarks,
      ...?trial?.bookmarks,
    ]);

    final prevBooks = List<BookshelfBook>.of(_books);
    final prevProgress = Map<String, ReadingProgress>.of(_progress);
    final prevBookmarks = Map<String, List<int>>.of(_bookmarks);
    final prevTrial = _trialSession;
    final prevProgressDirty = _progressDirty;

    _books.add(resolved);
    if (progress != null) _progress[resolved.id] = progress;
    if (mergedBookmarks.isNotEmpty) _bookmarks[resolved.id] = mergedBookmarks;
    if (promoteTrial && prevTrial != null && prevTrial.bookId == resolved.id) {
      _trialSession = null;
    }
    _persistTimer?.cancel();
    _persistTimer = null;
    _progressDirty = false;
    notifyListeners();

    try {
      await _writeTransaction(<String, String>{
        shelfKey: _encodeShelf(_books),
        progressKey: _encodeProgress(_progress),
        bookmarksKey: _encodeBookmarks(_bookmarks),
      });
    } catch (_) {
      _books
        ..clear()
        ..addAll(prevBooks);
      _progress
        ..clear()
        ..addAll(prevProgress);
      _bookmarks
        ..clear()
        ..addAll(prevBookmarks);
      _trialSession = prevTrial;
      _progressDirty = prevProgressDirty;
      if (_progressDirty) _scheduleProgressPersist();
      notifyListeners();
      rethrow;
    }

    return AddToShelfResult(status: AddToShelfStatus.added, book: resolved);
  }

  /// 加入一本书。已存在同 id 的书时不重复加入，返回 false。
  Future<bool> addBook(BookshelfBook book) async {
    final result = await commitAddToShelf(book: book);
    return result.added;
  }

  /// 把当前试读会话转为正式书架条目（进度与临时书签一并转入）。
  Future<AddToShelfResult> commitTrialToShelf() async {
    final trial = _trialSession;
    if (trial == null) {
      return const AddToShelfResult(status: AddToShelfStatus.notFound);
    }
    final result = await commitAddToShelf(book: trial.book);
    if (result.status == AddToShelfStatus.alreadyPresent &&
        _trialSession?.bookId == trial.bookId) {
      _trialSession = null;
      notifyListeners();
    }
    return result;
  }

  /// 从书架移除一本书，同时清理其进度、书签、上次阅读记录与本地缓存。
  Future<void> removeBook(String bookId) async {
    final before = _books.length;
    _books.removeWhere((book) => book.id == bookId);
    _progress.remove(bookId);
    _bookmarks.remove(bookId);
    if (_trialSession?.bookId == bookId) _trialSession = null;
    if (_lastBookId == bookId) _lastBookId = null;
    if (_lastActiveBookId == bookId) _lastActiveBookId = null;
    _persistTimer?.cancel();
    _progressDirty = false;
    notifyListeners();
    await Future.wait<void>(<Future<void>>[
      _persistShelf(),
      _persistProgress(),
      _persistBookmarks(),
      _persistLastBook(),
      content.clearBookCache(bookId),
    ]);
    assert(before >= _books.length);
  }

  /// 更新「最近活动」的书（用于「继续阅读」卡片）。
  Future<void> markActive(String bookId) async {
    if (findBook(bookId) == null) return;
    if (_lastActiveBookId == bookId && _lastBookId == bookId) return;
    _lastActiveBookId = bookId;
    _lastBookId = bookId;
    notifyListeners();
    await _persistLastBook();
  }

  /// 更换书源：保留书架条目 id（及试读书 id），只更新来源字段与目录地址。
  ///
  /// - 书架条目更换后清理该 id 的目录/正文缓存，避免混用旧书源内容。
  /// - [tocUrl] 缺省时清空旧目录地址（不同书源规则生成的目录地址不通用）。
  /// - 目标来源与书架中另一条目是同一本书（同来源 + 同书籍地址）时返回
  ///   [SwitchSourceStatus.conflict]，不做变更。
  Future<SwitchSourceResult> switchSource(
    String bookId, {
    required String sourceUrl,
    String sourceName = '',
    String? bookUrl,
    String? tocUrl,
  }) async {
    final nextSourceUrl = sourceUrl.trim();
    if (nextSourceUrl.isEmpty) {
      throw ArgumentError.value(sourceUrl, 'sourceUrl', '书源地址不能为空');
    }
    final nextTocUrl = (tocUrl ?? '').trim();
    final explicitName = sourceName.trim();
    // 目标书源必须在变更前读取：既用于解析名称，也用于离线回放目标识别。
    final targetSource = await _findSourceForTarget(nextSourceUrl);
    final nextName = explicitName.isNotEmpty
        ? explicitName
        : (targetSource?.bookSourceName.trim() ?? '');

    final trial = _trialSession;
    if (trial != null && trial.bookId == bookId && findBook(bookId) == null) {
      final nextBookUrl = (bookUrl ?? trial.book.bookUrl).trim();
      final updated = trial.book.copyWith(
        origin: BookOrigin.network,
        sourceUrl: nextSourceUrl,
        sourceName: nextName,
        bookUrl: nextBookUrl,
        tocUrl: nextTocUrl,
      );
      if (_sameSourceFields(trial.book, updated)) {
        return SwitchSourceResult(
          status: SwitchSourceStatus.unchanged,
          book: trial.book,
        );
      }
      if (_isOfflineReplayTarget(
        targetSource,
        bookUrl: nextBookUrl,
        tocUrl: nextTocUrl,
      )) {
        throw const OfflineReplayTargetException(
          '离线回放样本暂不支持作为换源目标，请选择其它书源。',
        );
      }
      if (nextBookUrl.isNotEmpty) {
        for (final other in _books) {
          if (other.id == bookId) continue;
          if (other.isNetwork &&
              other.sourceUrl.trim() == nextSourceUrl &&
              other.bookUrl.trim() == nextBookUrl) {
            return SwitchSourceResult(
              status: SwitchSourceStatus.conflict,
              book: trial.book,
              conflictBook: other,
            );
          }
        }
      }
      _trialSession = trial.copyWith(book: updated);
      notifyListeners();
      await content.clearBookCache(bookId);
      return SwitchSourceResult(
        status: SwitchSourceStatus.trialSwitched,
        book: updated,
      );
    }

    final index = _books.indexWhere((item) => item.id == bookId);
    if (index < 0) {
      return const SwitchSourceResult(status: SwitchSourceStatus.notFound);
    }
    final current = _books[index];
    final nextBookUrl = (bookUrl ?? current.bookUrl).trim();
    final updated = current.copyWith(
      origin: BookOrigin.network,
      sourceUrl: nextSourceUrl,
      sourceName: nextName,
      bookUrl: nextBookUrl,
      tocUrl: nextTocUrl,
    );
    if (_sameSourceFields(current, updated)) {
      return SwitchSourceResult(
        status: SwitchSourceStatus.unchanged,
        book: current,
      );
    }
    if (_isOfflineReplayTarget(
      targetSource,
      bookUrl: nextBookUrl,
      tocUrl: nextTocUrl,
    )) {
      throw const OfflineReplayTargetException(
        '离线回放样本暂不支持作为换源目标，请选择其它书源。',
      );
    }
    if (nextBookUrl.isNotEmpty) {
      for (final other in _books) {
        if (other.id == bookId) continue;
        if (other.isNetwork &&
            other.sourceUrl.trim() == nextSourceUrl &&
            other.bookUrl.trim() == nextBookUrl) {
          return SwitchSourceResult(
            status: SwitchSourceStatus.conflict,
            book: current,
            conflictBook: other,
          );
        }
      }
    }

    _books[index] = updated;
    notifyListeners();
    try {
      await _writeTransaction(<String, String>{shelfKey: _encodeShelf(_books)});
    } catch (_) {
      _books[index] = current;
      notifyListeners();
      rethrow;
    }
    await content.clearBookCache(bookId);
    return SwitchSourceResult(
      status: SwitchSourceStatus.switched,
      book: updated,
    );
  }

  Future<BookSource?> _findSourceForTarget(String sourceUrl) =>
      content.findSource(sourceUrl);

  /// 仅同时满足「书源存在且为合法离线回放样本」与「地址落在回放路径内」
  /// 才判定为真实回放书；缺失书源、仅注释标记与演示书均保持原契约。
  static bool _isOfflineReplayTarget(
    BookSource? source, {
    required String bookUrl,
    String tocUrl = '',
  }) {
    if (source == null) return false;
    final sample = OfflineSample.tryParse(source);
    if (sample == null) return false;
    return sample.containsPath(bookUrl) || sample.containsPath(tocUrl);
  }

  static bool _sameSourceFields(BookshelfBook a, BookshelfBook b) {
    return a.origin == b.origin &&
        a.sourceUrl == b.sourceUrl &&
        a.sourceName == b.sourceName &&
        a.bookUrl == b.bookUrl &&
        a.tocUrl == b.tocUrl;
  }

  // -------------------------------------------------------------------------
  // 试读会话
  // -------------------------------------------------------------------------

  /// 开始或更新试读会话（仅内存，不加入书架）。
  ///
  /// - 已在书架的书返回 null（应在书架内阅读）。
  /// - 同一 id 已在试读时保留其进度与书签，只刷新书目信息；
  ///   显式给出 [chapterIndex] 时按给定值重置进度位置（偏移/长度缺省为 0）。
  TrialSession? startTrial(
    BookshelfBook book, {
    int? chapterIndex,
    int? charOffset,
    int? chapterCount,
    int? chapterLength,
    DateTime? now,
  }) {
    if (findBook(book.id) != null) return null;
    final existing = _trialSession?.bookId == book.id ? _trialSession : null;
    final timestamp = now ?? DateTime.now();
    final progress = chapterIndex != null
        ? ReadingProgress(
            bookId: book.id,
            chapterIndex: chapterIndex < 0 ? 0 : chapterIndex,
            charOffset: (charOffset ?? 0) < 0 ? 0 : (charOffset ?? 0),
            chapterLength: (chapterLength ?? 0) < 0 ? 0 : (chapterLength ?? 0),
            chapterCount: chapterCount ?? existing?.progress.chapterCount ?? 0,
            updatedAt: timestamp,
          )
        : ReadingProgress(
            bookId: book.id,
            chapterIndex: existing?.progress.chapterIndex ?? 0,
            charOffset: existing?.progress.charOffset ?? 0,
            chapterLength: existing?.progress.chapterLength ?? 0,
            chapterCount: chapterCount ?? existing?.progress.chapterCount ?? 0,
            updatedAt: timestamp,
          );
    final session = TrialSession(
      book: book,
      progress: progress,
      bookmarks: existing?.bookmarks ?? const <int>[],
    );
    _trialSession = session;
    notifyListeners();
    return session;
  }

  /// 放弃当前试读会话（进度与临时书签一并丢弃，不影响书架与存储）。
  void discardTrial() {
    if (_trialSession == null) return;
    _trialSession = null;
    notifyListeners();
  }

  /// 切换一本书的书签（章节序号）：试读书只改内存，书架书立即持久化。
  ///
  /// 返回切换后该章节是否处于已加书签状态；找不到对应书籍或序号为负时返回 false。
  Future<bool> toggleBookmark(String bookId, int chapterIndex) async {
    if (chapterIndex < 0) return false;
    if (findBook(bookId) == null) {
      final trial = _trialSession;
      if (trial == null || trial.bookId != bookId) return false;
      final next = <int>{...trial.bookmarks};
      final added = next.add(chapterIndex);
      if (!added) next.remove(chapterIndex);
      _trialSession = trial.copyWith(bookmarks: normalizeBookmarks(next));
      notifyListeners();
      return added;
    }
    final previous = _bookmarks[bookId];
    final next = <int>{...(_bookmarks[bookId] ?? const <int>[])};
    final added = next.add(chapterIndex);
    if (!added) next.remove(chapterIndex);
    final normalized = normalizeBookmarks(next);
    if (normalized.isEmpty) {
      _bookmarks.remove(bookId);
    } else {
      _bookmarks[bookId] = normalized;
    }
    notifyListeners();
    try {
      await _writeTransaction(<String, String>{
        bookmarksKey: _encodeBookmarks(_bookmarks),
      });
    } catch (_) {
      if (previous == null) {
        _bookmarks.remove(bookId);
      } else {
        _bookmarks[bookId] = previous;
      }
      notifyListeners();
      rethrow;
    }
    return added;
  }

  // -------------------------------------------------------------------------
  // 阅读进度
  // -------------------------------------------------------------------------

  /// 保存阅读进度。
  ///
  /// 试读书的进度只更新内存中的试读会话；书架书按 [persist]/[immediate] 落盘。
  /// [notify] 为 false 时不触发界面重建（用于页面销毁时的兜底保存）；
  /// [persist] 为 false 时只更新内存（预览用）；[immediate] 为 true 时
  /// 立即写盘，否则去抖后写盘。
  Future<void> saveProgress(
    ReadingProgress progress, {
    bool notify = true,
    bool persist = true,
    bool immediate = false,
  }) async {
    final trial = _trialSession;
    if (trial != null &&
        trial.bookId == progress.bookId &&
        findBook(progress.bookId) == null) {
      _trialSession = trial.copyWith(progress: progress);
      if (notify) notifyListeners();
      return;
    }
    if (findBook(progress.bookId) == null) {
      // 已移出书架且不属于当前有效试读的迟到保存：拒绝写入进度与上次阅读记录。
      return;
    }
    _progress[progress.bookId] = progress;
    _lastBookId = progress.bookId;
    _lastActiveBookId = progress.bookId;
    _progressDirty = true;
    if (notify) notifyListeners();
    if (!persist) return;
    if (immediate) {
      _persistTimer?.cancel();
      _persistTimer = null;
      _progressDirty = false;
      await Future.wait<void>(<Future<void>>[
        _persistProgress(),
        _persistLastBook(),
      ]);
      return;
    }
    _scheduleProgressPersist();
  }

  void _scheduleProgressPersist() {
    _persistTimer?.cancel();
    _persistTimer = Timer(progressSaveDebounce, () {
      _persistTimer = null;
      if (!_progressDirty) return;
      _progressDirty = false;
      unawaited(_persistProgress());
    });
  }

  // -------------------------------------------------------------------------
  // 样式设置
  // -------------------------------------------------------------------------

  /// 更新阅读样式设置：立即生效、立即持久化。
  Future<void> updateSettings(ReaderSettings next) async {
    if (next == _settings) return;
    _settings = next;
    notifyListeners();
    await _persistSettings();
  }

  // -------------------------------------------------------------------------
  // 生命周期
  // -------------------------------------------------------------------------

  @override
  void dispose() {
    _persistTimer?.cancel();
    _persistTimer = null;
    if (_progressDirty) {
      _progressDirty = false;
      unawaited(_persistProgress());
      unawaited(_persistLastBook());
    }
    super.dispose();
  }
}
