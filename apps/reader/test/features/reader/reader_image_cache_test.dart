import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/data/reader_image_cache.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('legado_image_cache_');
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  Directory cacheDir() =>
      Directory('${tempDir.path}${Platform.pathSeparator}reader_image_cache');

  Uri imageUrl(String id) => Uri.parse('https://example.com/comic/$id.jpg');

  List<int> bytesOf(int length, [int seed = 0]) =>
      List<int>.generate(length, (index) => (index + seed) % 256);

  group('ReaderImageCache', () {
    test('ensureReady 创建缓存目录（含多级父目录）且可重复调用', () async {
      final root = Directory(
        '${tempDir.path}${Platform.pathSeparator}nested'
        '${Platform.pathSeparator}cache',
      );
      final cache = ReaderImageCache(rootDir: root);
      expect(root.existsSync(), isFalse);

      await cache.ensureReady();
      expect(root.existsSync(), isTrue);

      await cache.ensureReady();
    });

    test('put 后 lookup 命中，文件名为 URL 的 sha256 hex + .img', () async {
      final cache = ReaderImageCache(rootDir: cacheDir());
      final url = imageUrl('1');
      final bytes = bytesOf(16);
      final expectedName = '${sha256.convert(utf8.encode(url.toString()))}.img';

      final file = await cache.put(url, bytes);
      expect(file.existsSync(), isTrue);
      expect(file.path, endsWith('${Platform.pathSeparator}$expectedName'));

      final hit = await cache.lookup(url);
      expect(hit, isNotNull);
      expect(hit!.path, file.path);
      expect(await hit.readAsBytes(), bytes);
    });

    test('未写入的 URL lookup 返回 null', () async {
      final cache = ReaderImageCache(rootDir: cacheDir());
      expect(await cache.lookup(imageUrl('missing')), isNull);
    });

    test('remove 删除缓存文件，重复删除不抛出', () async {
      final cache = ReaderImageCache(rootDir: cacheDir());
      final url = imageUrl('1');
      await cache.put(url, bytesOf(8));
      expect(await cache.lookup(url), isNotNull);

      await cache.remove(url);
      expect(await cache.lookup(url), isNull);
      expect(await cache.totalBytes(), 0);

      await cache.remove(url);
    });

    test('clear 清空全部缓存，空目录再次清空不抛出', () async {
      final cache = ReaderImageCache(rootDir: cacheDir());
      await cache.put(imageUrl('a'), bytesOf(8));
      await cache.put(imageUrl('b'), bytesOf(12));
      expect(await cache.totalBytes(), 20);

      await cache.clear();
      expect(await cache.totalBytes(), 0);
      expect(await cache.lookup(imageUrl('a')), isNull);
      expect(await cache.lookup(imageUrl('b')), isNull);

      await cache.clear();
    });

    test('totalBytes 汇总全部缓存文件大小', () async {
      final cache = ReaderImageCache(rootDir: cacheDir());
      expect(await cache.totalBytes(), 0);

      await cache.put(imageUrl('a'), bytesOf(5));
      await cache.put(imageUrl('b'), bytesOf(7));
      await cache.put(imageUrl('c'), bytesOf(11));
      expect(await cache.totalBytes(), 23);
    });

    test('重复 put 同一 URL 覆盖旧内容，不重复计数', () async {
      final cache = ReaderImageCache(rootDir: cacheDir());
      final url = imageUrl('same');

      await cache.put(url, bytesOf(10, 1));
      final first = await cache.lookup(url);
      expect(await first!.readAsBytes(), bytesOf(10, 1));

      final file = await cache.put(url, bytesOf(4, 9));
      expect(await file.readAsBytes(), bytesOf(4, 9));
      expect(await cache.totalBytes(), 4);

      final imgFiles = cacheDir().listSync().whereType<File>().where(
        (file) => file.path.endsWith('.img'),
      );
      expect(imgFiles, hasLength(1));
    });

    test('超过 maxBytes 时按 mtime 升序淘汰最旧文件', () async {
      final cache = ReaderImageCache(rootDir: cacheDir(), maxBytes: 10);
      final first = imageUrl('first');
      final second = imageUrl('second');
      final third = imageUrl('third');

      await cache.put(first, bytesOf(4));
      await cache.put(second, bytesOf(4));
      expect(await cache.totalBytes(), 8);

      // 第三个文件写入后总量 12 > 10，最旧的 first 被淘汰。
      await cache.put(third, bytesOf(4));
      expect(await cache.lookup(first), isNull);
      expect(await cache.lookup(second), isNotNull);
      expect(await cache.lookup(third), isNotNull);
      expect(await cache.totalBytes(), 8);
    });

    test('lookup 命中刷新 mtime，最近访问过的旧文件不再优先淘汰', () async {
      final cache = ReaderImageCache(rootDir: cacheDir(), maxBytes: 10);
      final first = imageUrl('first');
      final second = imageUrl('second');
      final third = imageUrl('third');

      await cache.put(first, bytesOf(4));
      await cache.put(second, bytesOf(4));

      // 命中 first，使其比 second 更新。
      expect(await cache.lookup(first), isNotNull);

      await cache.put(third, bytesOf(4));
      expect(await cache.lookup(first), isNotNull);
      expect(await cache.lookup(second), isNull);
      expect(await cache.lookup(third), isNotNull);
    });

    test('重新打开同一目录后仍可直接命中磁盘缓存', () async {
      final root = cacheDir();
      final url = imageUrl('persisted');
      await ReaderImageCache(rootDir: root).put(url, bytesOf(6));

      final reopened = ReaderImageCache(rootDir: root);
      final hit = await reopened.lookup(url);
      expect(hit, isNotNull);
      expect(await hit!.readAsBytes(), bytesOf(6));
    });

    test('单张图片超过 maxBytes 时保留刚写入的文件', () async {
      final cache = ReaderImageCache(rootDir: cacheDir(), maxBytes: 4);
      final url = imageUrl('large');
      final file = await cache.put(url, bytesOf(8));

      expect(file.existsSync(), isTrue);
      expect(await cache.lookup(url), isNotNull);
      expect(await cache.totalBytes(), 8);
    });

    test('maxBytes 运行时可更新：后续淘汰按新上限执行', () async {
      final cache = ReaderImageCache(rootDir: cacheDir(), maxBytes: 12);
      for (final id in <String>['a', 'b', 'c']) {
        await cache.put(imageUrl(id), bytesOf(4));
      }
      expect(await cache.totalBytes(), 12);

      // 运行中把上限从 12 调到 6（如设置项 imageCacheMaxBytes 变更）。
      cache.maxBytes = 6;
      expect(cache.maxBytes, 6);

      // 写入第 4 张：总量 14 > 6，按 mtime 升序淘汰最旧，直到不超 6。
      await cache.put(imageUrl('d'), bytesOf(2));
      expect(await cache.lookup(imageUrl('a')), isNull);
      expect(await cache.lookup(imageUrl('b')), isNull);
      expect(await cache.lookup(imageUrl('c')), isNotNull);
      expect(await cache.lookup(imageUrl('d')), isNotNull);
      expect(await cache.totalBytes(), 6);
    });

    test('调低上限后 trimToLimit 立即淘汰最旧文件到新上限', () async {
      final cache = ReaderImageCache(rootDir: cacheDir(), maxBytes: 100);
      for (final id in <String>['a', 'b', 'c']) {
        await cache.put(imageUrl(id), bytesOf(4));
      }
      expect(await cache.totalBytes(), 12);

      cache.maxBytes = 8;
      await cache.trimToLimit();
      expect(await cache.totalBytes(), 8);
      expect(await cache.lookup(imageUrl('a')), isNull);
      expect(await cache.lookup(imageUrl('b')), isNotNull);
      expect(await cache.lookup(imageUrl('c')), isNotNull);

      // 已满足上限时再次 trim 不删除任何文件。
      await cache.trimToLimit();
      expect(await cache.totalBytes(), 8);
    });

    test('maxBytes 必须为正数：运行时传入 0 或负数抛出 ArgumentError', () {
      final cache = ReaderImageCache(rootDir: cacheDir(), maxBytes: 8);
      expect(() => cache.maxBytes = 0, throwsArgumentError);
      expect(() => cache.maxBytes = -1, throwsArgumentError);
      expect(cache.maxBytes, 8, reason: '非法赋值不应改动当前上限');
    });
  });
}
