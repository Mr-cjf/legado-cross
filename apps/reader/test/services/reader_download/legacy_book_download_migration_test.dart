import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/services/reader_download/legacy_book_download_migration.dart';
import 'package:legado_cross/services/reader_download/reader_download_models.dart';
import 'package:legado_cross/services/reader_download/reader_download_store.dart';

/// 写入必定失败的存储：用于验证迁移写后校验失败时保留旧文件。
class _FailingWriteStorage implements ReaderStorage {
  final InMemoryReaderStorage _inner = InMemoryReaderStorage();

  @override
  Future<String?> readString(String key) => _inner.readString(key);

  @override
  Future<void> writeString(String key, String value) async {
    throw const FileSystemException('磁盘写入失败');
  }

  @override
  Future<void> remove(String key) => _inner.remove(key);
}

void main() {
  final now = DateTime.fromMillisecondsSinceEpoch(1700000000000);
  late Directory temp;
  late Directory supportDir;

  File legacyFile() => legacyBookDownloadFile(supportDir);

  void writeLegacy(String text) {
    final file = legacyFile();
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(text);
  }

  setUp(() {
    temp = Directory.systemTemp.createTempSync('legado_legacy_download_');
    supportDir = Directory('${temp.path}${Platform.pathSeparator}support');
  });

  tearDown(() {
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  test('旧文件路径：<应用支持目录>/book_download/book_downloads.json', () {
    final file = legacyBookDownloadFile(supportDir);
    expect(legacyBookDownloadDirName, 'book_download');
    expect(legacyBookDownloadFileName, 'book_downloads.json');
    expect(
      file.path,
      '${supportDir.path}${Platform.pathSeparator}book_download'
      '${Platform.pathSeparator}book_downloads.json',
    );
  });

  test('旧文件不存在：不写任何状态、不抛异常', () async {
    final storage = InMemoryReaderStorage();
    final store = ReaderDownloadStore(storage: storage);

    final result = await migrateLegacyBookDownloads(
      supportDir: supportDir,
      store: store,
      now: now,
    );

    expect(result.legacyFileFound, isFalse);
    expect(result.migrated, isEmpty);
    expect(result.skipped, isEmpty);
    expect(storage.snapshot, isEmpty);
  });

  test('新书迁移为 paused 状态：done=旧序号数、total=0、图片计数为 0，并删除旧文件', () async {
    writeLegacy(
      jsonEncode(<String, dynamic>{
        'book-a': <int>[0, 2, 2],
        'book-b': <int>[1],
      }),
    );
    final storage = InMemoryReaderStorage();
    final store = ReaderDownloadStore(storage: storage);

    final result = await migrateLegacyBookDownloads(
      supportDir: supportDir,
      store: store,
      now: now,
    );

    expect(result.legacyFileFound, isTrue);
    expect(result.migrated, <String>['book-a', 'book-b']);
    expect(result.skipped, isEmpty);
    expect(result.failed, isEmpty);
    expect(result.legacyFileRemoved, isTrue);
    expect(legacyFile().existsSync(), isFalse, reason: '迁移成功后应删除旧文件');

    final a = await store.load('book-a');
    expect(a, isNotNull);
    expect(a!.status, ReaderDownloadStatus.paused);
    expect(a.done, 2, reason: '重复序号去重后计数');
    expect(a.total, 0, reason: '旧数据没有目录总数，等待继续后重扫补齐');
    expect(a.currentIndex, -1);
    expect(a.errorCount, 0);
    expect(a.imagesTotal, 0);
    expect(a.imagesDone, 0);
    expect(a.imagesFailed, 0);
    expect(a.imagesUnpinned, 0);
    expect(a.updatedAt, now);

    final b = await store.load('book-b');
    expect(b, isNotNull);
    expect(b!.status, ReaderDownloadStatus.paused);
    expect(b.done, 1);
    expect(b.total, 0);
  });

  test('兼容 {"books": {...}} 外层包装，并忽略非法条目', () async {
    writeLegacy(
      jsonEncode(<String, dynamic>{
        'books': <String, dynamic>{
          'book-a': <dynamic>[0, 3],
          'book-invalid': <dynamic>['bad', -1],
          '': <dynamic>[0],
          'book-mixed': <dynamic>[1, 'bad', -2],
        },
      }),
    );
    final store = ReaderDownloadStore(storage: InMemoryReaderStorage());

    final result = await migrateLegacyBookDownloads(
      supportDir: supportDir,
      store: store,
      now: now,
    );

    expect(result.migrated, <String>['book-a', 'book-mixed']);
    expect(result.legacyFileRemoved, isTrue);
    expect((await store.load('book-a'))!.done, 2);
    expect((await store.load('book-mixed'))!.done, 1);
    expect(await store.load('book-invalid'), isNull);
    expect(await store.load('book-mixed'), isNotNull);
  });

  test('已有 v2 状态的书不覆盖', () async {
    final storage = InMemoryReaderStorage();
    final store = ReaderDownloadStore(storage: storage);
    final existing = ReaderDownloadProgress(
      bookId: 'book-a',
      total: 12,
      done: 7,
      currentIndex: 7,
      status: ReaderDownloadStatus.completed,
      updatedAt: now.subtract(const Duration(days: 1)),
    );
    await store.save(existing);
    writeLegacy(
      jsonEncode(<String, dynamic>{
        'book-a': <int>[0, 1, 2],
        'book-b': <int>[0],
      }),
    );

    final result = await migrateLegacyBookDownloads(
      supportDir: supportDir,
      store: store,
      now: now,
    );

    expect(result.migrated, <String>['book-b']);
    expect(result.skipped, <String>['book-a']);
    expect(await store.load('book-a'), existing, reason: '已有 v2 状态原样保留');
    final b = await store.load('book-b');
    expect(b!.status, ReaderDownloadStatus.paused);
    expect(b.done, 1);
    expect(result.legacyFileRemoved, isTrue);
  });

  test('坏 JSON 不崩溃：不写状态、保留旧文件', () async {
    final storage = InMemoryReaderStorage();
    final store = ReaderDownloadStore(storage: storage);

    writeLegacy('{坏掉的 JSON');
    var result = await migrateLegacyBookDownloads(
      supportDir: supportDir,
      store: store,
      now: now,
    );
    expect(result.legacyFileFound, isTrue);
    expect(result.migrated, isEmpty);
    expect(result.legacyFileRemoved, isFalse);
    expect(storage.snapshot, isEmpty);
    expect(legacyFile().existsSync(), isTrue, reason: '解析失败不删除旧文件');

    writeLegacy('[1, 2, 3]');
    result = await migrateLegacyBookDownloads(
      supportDir: supportDir,
      store: store,
      now: now,
    );
    expect(result.migrated, isEmpty);
    expect(result.legacyFileRemoved, isFalse);
    expect(storage.snapshot, isEmpty);
    expect(legacyFile().existsSync(), isTrue);
  });

  test('写入后校验失败：计入 failed 并保留旧文件', () async {
    writeLegacy(jsonEncode(<String, dynamic>{'book-a': <int>[0, 1]}));
    final storage = _FailingWriteStorage();
    final store = ReaderDownloadStore(storage: storage);

    final result = await migrateLegacyBookDownloads(
      supportDir: supportDir,
      store: store,
      now: now,
    );

    expect(result.migrated, isEmpty);
    expect(result.failed, <String>['book-a']);
    expect(result.legacyFileRemoved, isFalse);
    expect(legacyFile().existsSync(), isTrue, reason: '写入失败时旧数据不能丢');
    expect(await store.load('book-a'), isNull);
  });

  test('再次运行是幂等的：无旧文件时无副作用', () async {
    writeLegacy(jsonEncode(<String, dynamic>{'book-a': <int>[0]}));
    final storage = InMemoryReaderStorage();
    final store = ReaderDownloadStore(storage: storage);

    final first = await migrateLegacyBookDownloads(
      supportDir: supportDir,
      store: store,
      now: now,
    );
    expect(first.migrated, <String>['book-a']);
    final snapshot = Map<String, String>.of(storage.snapshot);

    final second = await migrateLegacyBookDownloads(
      supportDir: supportDir,
      store: store,
      now: now.add(const Duration(hours: 1)),
    );
    expect(second.legacyFileFound, isFalse);
    expect(second.migrated, isEmpty);
    expect(storage.snapshot, snapshot, reason: '旧文件已删除后不再改动状态');
  });
}
