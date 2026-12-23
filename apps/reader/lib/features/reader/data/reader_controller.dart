/// 阅读器状态控制器：书架、阅读进度、样式设置与内容仓库的统一入口。
///
/// 所有持久化写入都先更新内存状态并通知界面，再异步写存储；
/// 存储失败不抛出异常（由 [ReaderStorage] 实现兜底）。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show ChangeNotifier;

import '../../../core/legado_core.dart';
import 'demo_books.dart';
import 'reader_content_repository.dart';
import 'reader_models.dart';
import 'reader_settings.dart';
import 'reader_storage.dart';

/// 阅读器全局状态。
class ReaderController extends ChangeNotifier {
  ReaderController({
    required ReaderStorage storage,
    AppServices? services,
    this.progressSaveDebounce = const Duration(milliseconds: 250),
  }) : _storage = storage,
       content = ReaderContentRepository(storage: storage, services: services);

  final ReaderStorage _storage;

  /// 目录与正文仓库（界面直接用于加载章节）。
  final ReaderContentRepository content;

  /// 进度持久化的去抖间隔（频繁滚动时减少写盘次数）。
  final Duration progressSaveDebounce;

  static const String shelfKey = 'reader.shelf.v1';
  static const String progressKey = 'reader.progress.v1';
  static const String settingsKey = 'reader.settings.v1';
  static const String lastBookKey = 'reader.lastBook.v1';

  List<BookshelfBook> _books = <BookshelfBook>[];
  final Map<String, ReadingProgress> _progress = <String, ReadingProgress>{};
  ReaderSettings _settings = ReaderSettings.defaults;
  String? _lastBookId;
  String? _lastActiveBookId;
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

  ReadingProgress? progressFor(BookshelfBook book) {
    return _progress[book.id] ?? progressForId(book.id);
  }

  ReadingProgress? progressForId(String bookId) => _progress[bookId];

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

      _books = _decodeShelf(shelfRaw);
      _progress
        ..clear()
        ..addAll(_decodeProgress(progressRaw));
      _settings = ReaderSettings.fromJson(_decodeJson(settingsRaw));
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
    ]);
  }

  Future<void> _persistShelf() {
    return _storage.writeString(
      shelfKey,
      jsonEncode(<Map<String, dynamic>>[
        for (final book in _books) book.toJson(),
      ]),
    );
  }

  Future<void> _persistProgress() {
    return _storage.writeString(
      progressKey,
      jsonEncode(<String, dynamic>{
        for (final entry in _progress.entries) entry.key: entry.value.toJson(),
      }),
    );
  }

  Future<void> _persistSettings() {
    return _storage.writeString(settingsKey, jsonEncode(_settings.toJson()));
  }

  Future<void> _persistLastBook() {
    return _storage.writeString(lastBookKey, _lastBookId ?? '');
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
      final before = jsonEncode(<Map<String, dynamic>>[
        for (final book in _books) book.toJson(),
      ]);
      final after = jsonEncode(<Map<String, dynamic>>[
        for (final book in next) book.toJson(),
      ]);
      if (before == after) return;
      _books = next;
      notifyListeners();
    } catch (_) {
      // 读取失败保持当前书架。
    }
  }

  /// 加入一本书。已存在同 id 的书时不重复加入，返回 false。
  Future<bool> addBook(BookshelfBook book) async {
    if (_books.any((item) => item.id == book.id)) return false;
    _books.add(book);
    notifyListeners();
    await _persistShelf();
    return true;
  }

  /// 从书架移除一本书，同时清理其进度、上次阅读记录与本地缓存。
  Future<void> removeBook(String bookId) async {
    final before = _books.length;
    _books.removeWhere((book) => book.id == bookId);
    _progress.remove(bookId);
    if (_lastBookId == bookId) _lastBookId = null;
    if (_lastActiveBookId == bookId) _lastActiveBookId = null;
    _persistTimer?.cancel();
    _progressDirty = false;
    notifyListeners();
    await Future.wait<void>(<Future<void>>[
      _persistShelf(),
      _persistProgress(),
      _persistLastBook(),
      content.clearBookCache(bookId),
    ]);
    assert(before >= _books.length);
  }

  /// 更新「最近活动」的书（用于「继续阅读」卡片）。
  Future<void> markActive(String bookId) async {
    if (_lastActiveBookId == bookId && _lastBookId == bookId) return;
    _lastActiveBookId = bookId;
    _lastBookId = bookId;
    notifyListeners();
    await _persistLastBook();
  }

  // -------------------------------------------------------------------------
  // 阅读进度
  // -------------------------------------------------------------------------

  /// 保存阅读进度。
  ///
  /// [notify] 为 false 时不触发界面重建（用于页面销毁时的兜底保存）；
  /// [persist] 为 false 时只更新内存（预览用）；[immediate] 为 true 时
  /// 立即写盘，否则去抖后写盘。
  Future<void> saveProgress(
    ReadingProgress progress, {
    bool notify = true,
    bool persist = true,
    bool immediate = false,
  }) async {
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
