import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/data/reader_image_cache.dart';
import 'package:legado_cross/features/reader/data/reader_image_offline_store.dart';
import 'package:legado_cross/features/reader/data/reader_image_uri.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('legado_image_offline_');
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  Directory pinnedDir() =>
      Directory('${tempDir.path}${Platform.pathSeparator}pinned');

  ReaderImageOfflineStore store({int maxBytes = 1024 * 1024}) =>
      ReaderImageOfflineStore(rootDir: pinnedDir(), maxBytes: maxBytes);

  final bookA = bookHashOf('book-a');
  final bookB = bookHashOf('book-b');

  Uri url(String id) => Uri.parse('https://img.example.com/$id.jpg');

  List<int> bytesOf(int length, [int seed = 0]) =>
      List<int>.generate(length, (index) => (index + seed) % 256, growable: false);

  final jpeg = <int>[0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3];

  group('ReaderImageOfflineStore', () {
    test('默认上限为 1 GiB，且与 512 MiB 可淘汰层分离', () {
      expect(ReaderImageOfflineStore.defaultMaxBytes, 1024 * 1024 * 1024);
      expect(ReaderImageCache.defaultMaxBytes, 512 * 1024 * 1024);
      expect(ReaderImageOfflineStore.folderName, 'pinned');
    });

    test('目录结构 pinned/<bookHash>/<sha256(url)>.img', () async {
      final s = store();
      expect(await s.pin(bookA, url('1'), jpeg), isTrue);
      final fileName =
          '${sha256.convert(utf8.encode(url('1').toString())).toString()}.img';
      final expected = File(
        '${pinnedDir().path}${Platform.pathSeparator}$bookA${Platform.pathSeparator}$fileName',
      );
      expect(expected.existsSync(), isTrue);
      expect(expected.readAsBytesSync(), jpeg);

      final hit = await s.lookup(bookA, url('1'));
      expect(hit, isNotNull);
      expect(await hit!.readAsBytes(), jpeg);
      expect(await s.contains(bookA, url('1')), isTrue);
      expect(await s.contains(bookA, url('2')), isFalse);
      // 其它书作用域下不可见。
      expect(await s.lookup(bookB, url('1')), isNull);
    });

    test('按书隔离：clearBook 只清指定书', () async {
      final s = store();
      expect(await s.pin(bookA, url('1'), bytesOf(4, 1)), isTrue);
      expect(await s.pin(bookA, url('2'), bytesOf(5, 2)), isTrue);
      expect(await s.pin(bookB, url('1'), bytesOf(6, 3)), isTrue);
      expect(await s.bookBytes(bookA), 9);
      expect(await s.bookBytes(bookB), 6);
      expect(await s.downloadedBytes(), 15);

      await s.clearBook(bookA);
      expect(await s.lookup(bookA, url('1')), isNull);
      expect(await s.lookup(bookA, url('2')), isNull);
      expect(await s.lookup(bookB, url('1')), isNotNull);
      expect(await s.bookBytes(bookA), 0);
      expect(await s.bookBytes(bookB), 6);
      expect(await s.downloadedBytes(), 6);

      // 清理不存在的书不抛出。
      await s.clearBook(bookHashOf('missing-book'));
    });

    test('clearAll 清空全部书的离线图，根目录保留', () async {
      final s = store();
      expect(await s.pin(bookA, url('1'), bytesOf(4, 1)), isTrue);
      expect(await s.pin(bookB, url('1'), bytesOf(5, 2)), isTrue);
      await s.clearAll();
      expect(await s.downloadedBytes(), 0);
      expect(await s.lookup(bookA, url('1')), isNull);
      expect(await s.lookup(bookB, url('1')), isNull);
      expect(pinnedDir().existsSync(), isTrue);
      // 清空后仍可重新 pin。
      expect(await s.pin(bookA, url('1'), jpeg), isTrue);
      expect(await s.downloadedBytes(), jpeg.length);
    });

    test('超配额拒绝新 pin 且不删除已有离线图', () async {
      final s = store(maxBytes: 10);
      expect(await s.pin(bookA, url('1'), bytesOf(8, 1)), isTrue);
      // 新 pin 超配额：返回 false，已有图保留。
      expect(await s.pin(bookA, url('2'), bytesOf(8, 2)), isFalse);
      expect(await s.pin(bookB, url('3'), bytesOf(8, 3)), isFalse);
      expect(await s.lookup(bookA, url('1')), isNotNull);
      expect(await s.lookup(bookA, url('2')), isNull);
      expect(await s.lookup(bookB, url('3')), isNull);
      expect(await s.downloadedBytes(), 8);

      // 覆盖同一 URL：按「总量 - 旧大小 + 新大小」判定，恰好等于配额允许。
      expect(await s.pin(bookA, url('1'), bytesOf(10, 9)), isTrue);
      expect((await s.lookup(bookA, url('1')))!.readAsBytesSync(), bytesOf(10, 9));
      expect(await s.downloadedBytes(), 10);

      // 覆盖后超配额被拒，旧图保持完好（原子写不破坏已有文件）。
      expect(await s.pin(bookA, url('1'), bytesOf(11, 7)), isFalse);
      expect((await s.lookup(bookA, url('1')))!.readAsBytesSync(), bytesOf(10, 9));
      expect(await s.downloadedBytes(), 10);
      // 不产生残留临时文件。
      final leftovers = pinnedDir()
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.tmp'))
          .toList();
      expect(leftovers, isEmpty);
    });

    test('空字节与非法 bookHash 返回 false 且不写入', () async {
      final s = store();
      expect(await s.pin(bookA, url('1'), const <int>[]), isFalse);
      expect(await s.pin('', url('1'), jpeg), isFalse);
      expect(await s.pin('../escape', url('1'), jpeg), isFalse);
      expect(await s.pin('a/b', url('1'), jpeg), isFalse);
      expect(await s.downloadedBytes(), 0);
      expect(await s.lookup('../escape', url('1')), isNull);
      expect(await s.bookBytes('../escape'), 0);
    });

    test('并发 pin 串行执行，配额统计不被竞争破坏', () async {
      final s = store(maxBytes: 30);
      final results = await Future.wait(<Future<bool>>[
        for (var i = 0; i < 5; i++) s.pin(bookA, url('c$i'), bytesOf(8, i)),
      ]);
      // 串行判定：恰好 3 张（3 × 8 = 24 ≤ 30）成功，其余 2 张因超配额被拒。
      expect(results.where((ok) => ok).length, 3);
      expect(await s.downloadedBytes(), 24);
      expect(await s.bookBytes(bookA), 24);
      // 成功的 3 张全部可读，且至少前 3 个 URL 成功（串行按调用顺序入队）。
      expect(results.sublist(0, 3), everyElement(isTrue));
      for (var i = 0; i < 3; i++) {
        expect(await s.contains(bookA, url('c$i')), isTrue);
      }
      // 并发写入多本书也不会互相覆盖（独立的第二目录，避免与上一组共用配额统计）。
      final s2 = ReaderImageOfflineStore(
        rootDir: Directory(
          '${tempDir.path}${Platform.pathSeparator}pinned_second',
        ),
        maxBytes: 1024,
      );
      final mixed = await Future.wait(<Future<bool>>[
        for (var i = 0; i < 6; i++)
          s2.pin(i.isEven ? bookA : bookB, url('m$i'), bytesOf(10, i)),
      ]);
      expect(mixed, everyElement(isTrue));
      expect(await s2.bookBytes(bookA), 30);
      expect(await s2.bookBytes(bookB), 30);
      expect(await s2.downloadedBytes(), 60);
    });

    test('maxBytes 运行时可更新：新 pin 按新配额判定且不删除已有离线图', () async {
      final s = store(maxBytes: 12);
      expect(await s.pin(bookA, url('1'), bytesOf(6, 1)), isTrue);
      expect(await s.pin(bookA, url('2'), bytesOf(6, 2)), isTrue);
      expect(await s.downloadedBytes(), 12);

      // 调低配额：已有离线图保留，新 pin 被拒。
      s.maxBytes = 8;
      expect(s.maxBytes, 8);
      expect(await s.pin(bookA, url('3'), bytesOf(1, 3)), isFalse);
      expect(await s.lookup(bookA, url('1')), isNotNull);
      expect(await s.lookup(bookA, url('2')), isNotNull);
      expect(await s.downloadedBytes(), 12);

      // 调高配额：新 pin 按新配额放行。
      s.maxBytes = 20;
      expect(await s.pin(bookA, url('3'), bytesOf(8, 3)), isTrue);
      expect(await s.downloadedBytes(), 20);

      // 配额 0：拒绝全部新 pin，已有离线图保留。
      s.maxBytes = 0;
      expect(await s.pin(bookB, url('4'), bytesOf(1, 4)), isFalse);
      expect(await s.downloadedBytes(), 20);
      expect(await s.lookup(bookA, url('3')), isNotNull);
    });

    test('maxBytes 不允许负数：运行时传入负数抛出 ArgumentError', () {
      final s = store(maxBytes: 8);
      expect(() => s.maxBytes = -1, throwsArgumentError);
      expect(s.maxBytes, 8, reason: '非法赋值不应改动当前配额');
    });
  });
}
