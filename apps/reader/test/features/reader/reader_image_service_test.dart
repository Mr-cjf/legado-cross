import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/data/reader_image_cache.dart';
import 'package:legado_cross/features/reader/data/reader_image_headers.dart';
import 'package:legado_cross/features/reader/data/reader_image_offline_store.dart';
import 'package:legado_cross/features/reader/data/reader_image_service.dart';
import 'package:legado_cross/features/reader/data/reader_image_uri.dart';

void main() {
  late Directory tempDir;
  late ReaderImageCache cache;
  late ReaderImageOfflineStore offline;
  late List<Duration> sleeps;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('legado_image_service_');
    cache = ReaderImageCache(
      rootDir: Directory('${tempDir.path}${Platform.pathSeparator}evictable'),
      maxBytes: 1024 * 1024,
    );
    offline = ReaderImageOfflineStore(
      rootDir: Directory('${tempDir.path}${Platform.pathSeparator}pinned'),
      maxBytes: 1024 * 1024,
    );
    sleeps = <Duration>[];
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  final jpeg = Uint8List.fromList(<int>[
    0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0x01,
  ]);
  final png = Uint8List.fromList(<int>[
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00,
  ]);

  Uri url(String id) => Uri.parse('https://img.example.com/$id.jpg');

  final bookHash = bookHashOf('book-1');
  final otherBookHash = bookHashOf('book-2');

  ReaderImageService serviceWith(
    ImageFetcher fetcher, {
    DateTime Function()? clock,
    ReaderImageOfflineStore? store,
  }) => ReaderImageService(
    evictableCache: cache,
    offlineStore: store ?? offline,
    fetcher: fetcher,
    sleep: (Duration duration) async {
      sleeps.add(duration);
    },
    clock: clock,
  );

  const noHeaders = ImageRequestHeaders();

  group('isSupportedImageBytes', () {
    test('识别 JPEG/PNG/GIF/WEBP', () {
      expect(isSupportedImageBytes(jpeg), isTrue);
      expect(isSupportedImageBytes(png), isTrue);
      expect(isSupportedImageBytes('GIF89a'.codeUnits), isTrue);
      expect(
        isSupportedImageBytes(<int>[
          0x52, 0x49, 0x46, 0x46, 0, 0, 0, 0, 0x57, 0x45, 0x42, 0x50,
        ]),
        isTrue,
      );
    });

    test('拒绝非图片、空内容与后置格式（AVIF/HEIC/BMP/HTML）', () {
      expect(isSupportedImageBytes(const <int>[]), isFalse);
      expect(isSupportedImageBytes(const <int>[0xFF, 0xD8]), isFalse);
      expect(isSupportedImageBytes('<html>404</html>'.codeUnits), isFalse);
      expect(isSupportedImageBytes('BM'.codeUnits + List<int>.filled(20, 0)), isFalse);
      // AVIF: ....ftypavif；HEIC: ....ftypheic —— 均后置，当前拒绝。
      expect(
        isSupportedImageBytes(<int>[
          0x00, 0x00, 0x00, 0x1C, 0x66, 0x74, 0x79, 0x70, 0x61, 0x76, 0x69, 0x66,
        ]),
        isFalse,
      );
      expect(
        isSupportedImageBytes(<int>[
          0x00, 0x00, 0x00, 0x1C, 0x66, 0x74, 0x79, 0x70, 0x68, 0x65, 0x69, 0x63,
        ]),
        isFalse,
      );
      // RIFF 但不是 WEBP：长度不足或第 8 字节不是 WEBP。
      expect(
        isSupportedImageBytes(<int>[
          0x52, 0x49, 0x46, 0x46, 0, 0, 0, 0, 0x57, 0x41, 0x56, 0x45,
        ]),
        isFalse,
      );
      expect(
        isSupportedImageBytes(<int>[0x52, 0x49, 0x46, 0x46, 0, 0, 0, 0]),
        isFalse,
      );
    });
  });

  group('ReaderImageService 命中路径', () {
    test('fetcher 成功：evictable 写入可淘汰层并返回 network 来源，二次命中 evictable', () async {
      var calls = 0;
      ImageRequestHeaders? seenHeaders;
      final service = serviceWith((Uri uri, ImageRequestHeaders headers) async {
        calls++;
        seenHeaders = headers;
        return ImageFetchResponse.ok(jpeg);
      });
      final headers = buildImageRequestHeaders(
        targetUri: url('1'),
        sourceHeaders: {'Referer': 'https://source.example.com/', 'User-Agent': 'Reader/1.0'},
      );

      final first = await service.ensure(url('1'), headers);
      expect(first.success, isTrue);
      expect(first.source, ImageSource.network);
      expect(first.failure, isNull);
      expect(first.error, isNull);
      expect(first.bytes, jpeg);
      expect(first.isCached, isFalse);
      expect(calls, 1);
      expect(seenHeaders, same(headers));
      expect(sleeps, isEmpty);
      expect(await cache.lookup(url('1')), isNotNull);
      expect((await cache.lookup(url('1')))!.readAsBytesSync(), jpeg);
      expect(await offline.lookup(bookHash, url('1')), isNull);
      expect(await offline.downloadedBytes(), 0);

      final second = await service.ensure(url('1'), headers);
      expect(second.success, isTrue);
      expect(second.source, ImageSource.evictableCache);
      expect(second.isCached, isTrue);
      expect(second.bytes, jpeg);
      expect(calls, 1, reason: '命中缓存不应再发起网络请求');
    });

    test('offline 模式：先写离线固定层（不写可淘汰层），二次命中 offline 来源，按书隔离', () async {
      var calls = 0;
      final service = serviceWith((Uri uri, ImageRequestHeaders headers) async {
        calls++;
        return ImageFetchResponse.ok(jpeg);
      });

      final first = await service.ensure(
        url('1'),
        noHeaders,
        bookHash: bookHash,
        tier: ImageTier.offline,
      );
      expect(first.success, isTrue);
      expect(first.source, ImageSource.network);
      expect(first.bytes, jpeg);
      expect(calls, 1);
      expect(await offline.lookup(bookHash, url('1')), isNotNull);
      expect(await offline.bookBytes(bookHash), jpeg.length);
      expect(await cache.lookup(url('1')), isNull);

      final second = await service.ensure(
        url('1'),
        noHeaders,
        bookHash: bookHash,
        tier: ImageTier.offline,
      );
      expect(second.success, isTrue);
      expect(second.source, ImageSource.offlineCache);
      expect(second.isCached, isTrue);
      expect(second.bytes, jpeg);
      expect(calls, 1);

      // 另一本书看不到第一本书的离线固定图；可淘汰层也未写入 → 重新走网络。
      final otherBook = await service.ensure(
        url('1'),
        noHeaders,
        bookHash: otherBookHash,
        tier: ImageTier.offline,
      );
      expect(otherBook.success, isTrue);
      expect(otherBook.source, ImageSource.network);
      expect(calls, 2);
      expect(await offline.lookup(otherBookHash, url('1')), isNotNull);
    });

    test('offline 模式查图顺序：offline 命中优先于 evictable', () async {
      await cache.put(url('1'), png);
      expect(await offline.pin(bookHash, url('1'), jpeg), isTrue);
      var calls = 0;
      final service = serviceWith((Uri uri, ImageRequestHeaders headers) async {
        calls++;
        return ImageFetchResponse.ok(jpeg);
      });

      final offlineHit = await service.ensure(
        url('1'),
        noHeaders,
        bookHash: bookHash,
        tier: ImageTier.offline,
      );
      expect(offlineHit.success, isTrue);
      expect(offlineHit.source, ImageSource.offlineCache);
      expect(offlineHit.bytes, jpeg);

      final evictableHit = await service.ensure(
        url('1'),
        noHeaders,
        bookHash: bookHash,
      );
      expect(evictableHit.success, isTrue);
      expect(evictableHit.source, ImageSource.evictableCache);
      expect(evictableHit.bytes, png);
      expect(calls, 0);
    });

    test('offline 模式：evictable 层已有图时命中并补固定到离线层，不重复下载', () async {
      await cache.put(url('1'), png);
      var calls = 0;
      final service = serviceWith((Uri uri, ImageRequestHeaders headers) async {
        calls++;
        return ImageFetchResponse.ok(jpeg);
      });
      final result = await service.ensure(
        url('1'),
        noHeaders,
        bookHash: bookHash,
        tier: ImageTier.offline,
      );
      expect(result.success, isTrue);
      expect(result.source, ImageSource.evictableCache);
      expect(result.bytes, png);
      expect(result.warning, isNull);
      expect(calls, 0);
      // P1-1：命中可淘汰层后补固定到离线层（否则永远不落离线层）。
      expect(await offline.lookup(bookHash, url('1')), isNotNull);
      expect(await offline.bookBytes(bookHash), png.length);

      // 补固定后再次 offline 模式取图：直接命中离线固定层。
      final second = await service.ensure(
        url('1'),
        noHeaders,
        bookHash: bookHash,
        tier: ImageTier.offline,
      );
      expect(second.success, isTrue);
      expect(second.source, ImageSource.offlineCache);
      expect(second.bytes, png);
      expect(calls, 0);
      expect(second.warning, isNull);
    });

    test('offline 模式：evictable 命中但补固定失败（配额满）仍成功返回并标注未固定', () async {
      final smallOffline = ReaderImageOfflineStore(
        rootDir: Directory('${tempDir.path}${Platform.pathSeparator}pinned_small_evictable'),
        maxBytes: 12,
      );
      expect(
        await smallOffline.pin(otherBookHash, url('existing'), const <int>[1, 2, 3, 4]),
        isTrue,
      );
      // png 10 字节 + 占位 4 字节 = 14 > 12：补固定失败。
      await cache.put(url('1'), png);
      var calls = 0;
      final service = serviceWith(
        (Uri uri, ImageRequestHeaders headers) async {
          calls++;
          return ImageFetchResponse.ok(jpeg);
        },
        store: smallOffline,
      );
      final result = await service.ensure(
        url('1'),
        noHeaders,
        bookHash: bookHash,
        tier: ImageTier.offline,
      );
      expect(result.success, isTrue);
      expect(result.failure, isNull);
      expect(result.source, ImageSource.evictableCache);
      expect(result.bytes, png);
      expect(result.warning, contains('未固定'));
      expect(result.error, isNull);
      expect(calls, 0);
      expect(await smallOffline.lookup(bookHash, url('1')), isNull);
      // 已有离线图保留（超配额不淘汰），可淘汰层缓存保留可继续命中。
      expect(await smallOffline.lookup(otherBookHash, url('existing')), isNotNull);
      expect(await smallOffline.downloadedBytes(), 4);
      expect(await cache.lookup(url('1')), isNotNull);
    });

    test('offline 模式但 bookHash 为空：降级写可淘汰层', () async {
      final service = serviceWith((Uri uri, ImageRequestHeaders headers) async {
        return ImageFetchResponse.ok(jpeg);
      });
      final result = await service.ensure(
        url('1'),
        noHeaders,
        tier: ImageTier.offline,
      );
      expect(result.success, isTrue);
      expect(result.source, ImageSource.network);
      expect(await cache.lookup(url('1')), isNotNull);
      expect(await offline.downloadedBytes(), 0);
    });
  });

  group('ReaderImageService 写入校验与失败', () {
    test('magic bytes 校验失败：不写盘、不记负缓存，返回 invalidImage', () async {
      var calls = 0;
      final service = serviceWith((Uri uri, ImageRequestHeaders headers) async {
        calls++;
        return ImageFetchResponse.ok('<html>challenge page</html>'.codeUnits);
      });

      final result = await service.ensure(url('bad'), noHeaders);
      expect(result.success, isFalse);
      expect(result.failure, ImageFailure.invalidImage);
      expect(result.source, ImageSource.none);
      expect(result.bytes, isNull);
      expect(result.error, contains('校验'));
      expect(calls, 1);
      expect(sleeps, isEmpty);
      expect(await cache.lookup(url('bad')), isNull);
      expect(await offline.lookup(bookHash, url('bad')), isNull);

      // 非法内容不记负缓存：再次调用会重新尝试网络。
      final again = await service.ensure(url('bad'), noHeaders);
      expect(again.success, isFalse);
      expect(again.failure, ImageFailure.invalidImage);
      expect(calls, 2);
    });

    test('空响应体：不写盘返回 invalidImage', () async {
      var calls = 0;
      final service = serviceWith((Uri uri, ImageRequestHeaders headers) async {
        calls++;
        return ImageFetchResponse.ok(const <int>[]);
      });
      final result = await service.ensure(url('empty'), noHeaders);
      expect(result.success, isFalse);
      expect(result.failure, ImageFailure.invalidImage);
      expect(result.error, contains('为空'));
      expect(calls, 1);
      expect(await cache.lookup(url('empty')), isNull);
    });

    test('offline 模式超配额 pin 失败：降级写入可淘汰层并返回成功（标注未固定），不丢已下载字节', () async {
      // 配额 12 字节，恰好容得下一张 12 字节 JPEG；先占 4 字节使离线写入超配额。
      final smallOffline = ReaderImageOfflineStore(
        rootDir: Directory('${tempDir.path}${Platform.pathSeparator}pinned_small'),
        maxBytes: 12,
      );
      expect(
        await smallOffline.pin(otherBookHash, url('existing'), const <int>[1, 2, 3, 4]),
        isTrue,
      );
      var calls = 0;
      final service = serviceWith(
        (Uri uri, ImageRequestHeaders headers) async {
          calls++;
          return ImageFetchResponse.ok(jpeg);
        },
        store: smallOffline,
      );
      final result = await service.ensure(
        url('1'),
        noHeaders,
        bookHash: bookHash,
        tier: ImageTier.offline,
      );
      // P1-2：pin 失败不把合法字节当坏图返回失败，而是降级写入可淘汰层并成功返回。
      expect(result.success, isTrue);
      expect(result.failure, isNull);
      expect(result.source, ImageSource.network);
      expect(result.bytes, jpeg);
      expect(result.warning, contains('未固定'));
      expect(result.error, isNull);
      expect(calls, 1);
      expect(sleeps, isEmpty);
      expect(await smallOffline.lookup(bookHash, url('1')), isNull);
      // 已有离线图保留（超配额不淘汰），离线层总量仍为占位的 4 字节。
      expect(await smallOffline.lookup(otherBookHash, url('existing')), isNotNull);
      expect(await smallOffline.downloadedBytes(), 4);
      // 降级写入可淘汰层：已下载的合法字节不因离线配额满而被丢弃。
      expect(await cache.lookup(url('1')), isNotNull);
      expect((await cache.lookup(url('1')))!.readAsBytesSync(), jpeg);

      // 空间释放后再次 ensure：命中可淘汰层并补固定到离线层，无需重复下载网络。
      await smallOffline.clearBook(otherBookHash);
      final retry = await service.ensure(
        url('1'),
        noHeaders,
        bookHash: bookHash,
        tier: ImageTier.offline,
      );
      expect(retry.success, isTrue);
      expect(retry.source, ImageSource.evictableCache);
      expect(retry.warning, isNull);
      expect(calls, 1, reason: '降级写入了可淘汰层，空间释放后命中并补固定，无需重复下载');
      expect(await smallOffline.lookup(bookHash, url('1')), isNotNull);
      expect(await smallOffline.downloadedBytes(), jpeg.length);

      // 清掉可淘汰层与离线层后重新走网络：pin 成功，返回 network 且无 warning。
      await cache.remove(url('1'));
      await smallOffline.clearBook(bookHash);
      final refetch = await service.ensure(
        url('1'),
        noHeaders,
        bookHash: bookHash,
        tier: ImageTier.offline,
      );
      expect(refetch.success, isTrue);
      expect(refetch.source, ImageSource.network);
      expect(refetch.warning, isNull);
      expect(calls, 2);
      expect(await smallOffline.lookup(bookHash, url('1')), isNotNull);
      expect(await smallOffline.downloadedBytes(), jpeg.length);
    });
  });

  group('ReaderImageService 重试、4xx 与负缓存', () {
    test('网络异常重试 3 次尝试，退避 500ms/1500ms 后失败（不记负缓存）', () async {
      var calls = 0;
      final service = serviceWith((Uri uri, ImageRequestHeaders headers) async {
        calls++;
        throw const SocketException('connection refused');
      });
      final result = await service.ensure(url('1'), noHeaders);
      expect(result.success, isFalse);
      expect(result.failure, ImageFailure.networkOrServerError);
      expect(result.error, contains('已尝试 3 次'));
      expect(calls, 3);
      expect(sleeps, const <Duration>[
        Duration(milliseconds: 500),
        Duration(milliseconds: 1500),
      ]);
      expect(service.negativeCacheLength, 0);

      // 失败未记负缓存：再次 ensure 会重新尝试（再 3 次）。
      await service.ensure(url('1'), noHeaders);
      expect(calls, 6);
      expect(sleeps.length, 4);
    });

    test('5xx 与 429 可重试，第三次成功返回网络来源', () async {
      var calls = 0;
      final service = serviceWith((Uri uri, ImageRequestHeaders headers) async {
        calls++;
        if (calls == 1) return ImageFetchResponse.http(503, 'Service Unavailable');
        if (calls == 2) return ImageFetchResponse.http(429, 'Too Many Requests');
        return ImageFetchResponse.ok(jpeg);
      });
      final result = await service.ensure(url('1'), noHeaders);
      expect(result.success, isTrue);
      expect(result.source, ImageSource.network);
      expect(result.bytes, jpeg);
      expect(calls, 3);
      expect(sleeps, const <Duration>[
        Duration(milliseconds: 500),
        Duration(milliseconds: 1500),
      ]);
      expect(await cache.lookup(url('1')), isNotNull);
    });

    test('5xx 连续失败重试耗尽返回 networkOrServerError', () async {
      var calls = 0;
      final service = serviceWith((Uri uri, ImageRequestHeaders headers) async {
        calls++;
        return ImageFetchResponse.http(500);
      });
      final result = await service.ensure(url('1'), noHeaders);
      expect(result.success, isFalse);
      expect(result.failure, ImageFailure.networkOrServerError);
      expect(result.error, contains('HTTP 500'));
      expect(calls, 3);
      expect(sleeps.length, 2);
    });

    test('404（4xx 非 429）不重试并记 7 天负缓存；负缓存命中不再请求；ignoreNegativeCache 可绕过', () async {
      var calls = 0;
      final service = serviceWith((Uri uri, ImageRequestHeaders headers) async {
        calls++;
        return ImageFetchResponse.http(404, 'Not Found');
      });

      final first = await service.ensure(url('missing'), noHeaders);
      expect(first.success, isFalse);
      expect(first.failure, ImageFailure.httpClientError);
      expect(first.source, ImageSource.none);
      expect(first.error, contains('HTTP 404'));
      expect(calls, 1);
      expect(sleeps, isEmpty, reason: '4xx 不重试也不退避');
      expect(service.negativeCacheLength, 1);
      expect(await cache.lookup(url('missing')), isNull);

      final cachedFailure = await service.ensure(url('missing'), noHeaders);
      expect(cachedFailure.success, isFalse);
      expect(cachedFailure.failure, ImageFailure.negativeCache);
      expect(cachedFailure.error, contains('负缓存'));
      expect(calls, 1, reason: '负缓存命中不应再发起网络请求');
      expect(sleeps, isEmpty);

      final bypassed = await service.ensure(
        url('missing'),
        noHeaders,
        ignoreNegativeCache: true,
      );
      expect(bypassed.success, isFalse);
      expect(bypassed.failure, ImageFailure.httpClientError);
      expect(calls, 2);
      expect(sleeps, isEmpty);
      // 绕过并再次失败后仍重新记入负缓存。
      expect(service.negativeCacheLength, 1);
      final cachedAgain = await service.ensure(url('missing'), noHeaders);
      expect(cachedAgain.failure, ImageFailure.negativeCache);
      expect(calls, 2);
    });

    test('仅 404/410 记 7 天负缓存；401/403/400/405 不重试也不记负缓存（可恢复）', () async {
      for (final status in <int>[400, 401, 403, 405]) {
        var calls = 0;
        final service = serviceWith((Uri uri, ImageRequestHeaders headers) async {
          calls++;
          return ImageFetchResponse.http(status);
        });
        final result = await service.ensure(url('e$status'), noHeaders);
        expect(result.success, isFalse);
        expect(result.failure, ImageFailure.httpClientError);
        expect(result.error, contains('HTTP $status'));
        expect(calls, 1, reason: '4xx 不重试');
        expect(sleeps, isEmpty);
        expect(service.negativeCacheLength, 0, reason: '$status 可恢复，不记负缓存');
        // 不记负缓存：再次 ensure 会重新请求（而非命中 negativeCache）。
        final again = await service.ensure(url('e$status'), noHeaders);
        expect(again.failure, ImageFailure.httpClientError);
        expect(calls, 2);
        expect(service.negativeCacheLength, 0);
      }

      for (final status in <int>[404, 410]) {
        var calls = 0;
        final service = serviceWith((Uri uri, ImageRequestHeaders headers) async {
          calls++;
          return ImageFetchResponse.http(status);
        });
        final result = await service.ensure(url('p$status'), noHeaders);
        expect(result.failure, ImageFailure.httpClientError);
        expect(calls, 1);
        expect(service.negativeCacheLength, 1);
        final cachedResult = await service.ensure(url('p$status'), noHeaders);
        expect(cachedResult.failure, ImageFailure.negativeCache);
        expect(calls, 1);
      }
    });

    test('负缓存 TTL 7 天，过期后（注入 clock）重新请求并可成功', () async {
      var now = DateTime(2026, 1, 1, 12);
      var calls = 0;
      final service = serviceWith(
        (Uri uri, ImageRequestHeaders headers) async {
          calls++;
          if (calls == 1) return ImageFetchResponse.http(404, 'Not Found');
          return ImageFetchResponse.ok(jpeg);
        },
        clock: () => now,
      );

      final first = await service.ensure(url('1'), noHeaders);
      expect(first.failure, ImageFailure.httpClientError);
      expect(service.negativeCacheLength, 1);

      // 6 天后仍在 TTL 内：负缓存命中，不发请求。
      now = now.add(const Duration(days: 6));
      final stillCached = await service.ensure(url('1'), noHeaders);
      expect(stillCached.failure, ImageFailure.negativeCache);
      expect(calls, 1);

      // 恰好 TTL 边界之前仍命中。
      now = DateTime(2026, 1, 1, 12).add(const Duration(days: 7, minutes: -1));
      final beforeExpiry = await service.ensure(url('1'), noHeaders);
      expect(beforeExpiry.failure, ImageFailure.negativeCache);
      expect(calls, 1);

      // 超过 7 天后过期：重新请求并成功。
      now = DateTime(2026, 1, 1, 12).add(const Duration(days: 7, seconds: 1));
      final expired = await service.ensure(url('1'), noHeaders);
      expect(expired.success, isTrue);
      expect(expired.source, ImageSource.network);
      expect(expired.bytes, jpeg);
      expect(calls, 2);
      expect(service.negativeCacheLength, 0);
      expect(await cache.lookup(url('1')), isNotNull);
    });

    test('ignoreNegativeCache 强制重取成功后清除旧负缓存条目', () async {
      var calls = 0;
      final service = serviceWith((Uri uri, ImageRequestHeaders headers) async {
        calls++;
        if (calls == 1) return ImageFetchResponse.http(404, 'Not Found');
        return ImageFetchResponse.ok(jpeg);
      });
      expect(
        (await service.ensure(url('1'), noHeaders)).failure,
        ImageFailure.httpClientError,
      );
      expect(service.negativeCacheLength, 1);
      final bypassed = await service.ensure(
        url('1'),
        noHeaders,
        ignoreNegativeCache: true,
      );
      expect(bypassed.success, isTrue);
      expect(bypassed.source, ImageSource.network);
      expect(calls, 2);
      // 成功后旧负缓存条目被清除：再次 ensure 命中缓存而不是 negativeCache。
      expect(service.negativeCacheLength, 0);
      final again = await service.ensure(url('1'), noHeaders);
      expect(again.success, isTrue);
      expect(again.source, ImageSource.evictableCache);
    });

    test('负缓存按 URL 隔离，不影响其它图片；clearNegativeCache 可清除', () async {
      var calls = 0;
      final service = serviceWith((Uri uri, ImageRequestHeaders headers) async {
        calls++;
        if (uri.path.contains('missing')) {
          return ImageFetchResponse.http(404);
        }
        return ImageFetchResponse.ok(jpeg);
      });
      expect((await service.ensure(url('missing'), noHeaders)).failure, ImageFailure.httpClientError);
      expect((await service.ensure(url('missing'), noHeaders)).failure, ImageFailure.negativeCache);
      final other = await service.ensure(url('ok'), noHeaders);
      expect(other.success, isTrue);
      expect(calls, 2);
      service.clearNegativeCache();
      expect(service.negativeCacheLength, 0);
      final afterClear = await service.ensure(url('missing'), noHeaders);
      expect(afterClear.failure, ImageFailure.httpClientError);
      expect(calls, 3);
    });

    test('fetcher 返回 networkError（statusCode 0）视作网络错误并重试', () async {
      var calls = 0;
      final service = serviceWith((Uri uri, ImageRequestHeaders headers) async {
        calls++;
        if (calls < 3) return ImageFetchResponse.networkError('timeout');
        return ImageFetchResponse.ok(png);
      });
      final result = await service.ensure(url('1'), noHeaders);
      expect(result.success, isTrue);
      expect(result.source, ImageSource.network);
      expect(result.bytes, png);
      expect(calls, 3);
      expect(sleeps, const <Duration>[
        Duration(milliseconds: 500),
        Duration(milliseconds: 1500),
      ]);
    });

    test('3xx（非 2xx/429/5xx）不重试也不记负缓存', () async {
      var calls = 0;
      final service = serviceWith((Uri uri, ImageRequestHeaders headers) async {
        calls++;
        return ImageFetchResponse.http(302, 'Found');
      });
      final result = await service.ensure(url('redirect'), noHeaders);
      expect(result.success, isFalse);
      expect(result.failure, ImageFailure.networkOrServerError);
      expect(result.error, contains('HTTP 302'));
      expect(calls, 1);
      expect(sleeps, isEmpty);
      expect(service.negativeCacheLength, 0);
      expect(await cache.lookup(url('redirect')), isNull);
    });
  });

  group('defaultImageFetcher 超时与上限（本地 loopback）', () {
    test('响应体超过 maxBytes：返回不可重试的失败，不返回字节', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((HttpRequest request) async {
        request.response.statusCode = 200;
        request.response.add(List<int>.filled(1024, 0x41));
        try {
          await request.response.close();
        } catch (_) {
          // 客户端提前断开忽略。
        }
      });
      final result = await defaultImageFetcher(
        Uri.parse('http://127.0.0.1:${server.port}/big.jpg'),
        const ImageRequestHeaders(),
        maxBytes: 64,
      );
      expect(result.isSuccess, isFalse);
      expect(result.statusCode, 0);
      expect(result.bytes, isNull);
      expect(result.retryable, isFalse);
      expect(result.error, contains('上限'));
    });

    test('总超时：服务器迟迟不响应时返回超时错误', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final release = Completer<void>();
      addTearDown(() async {
        if (!release.isCompleted) release.complete();
        await server.close(force: true);
      });
      server.listen((HttpRequest request) async {
        await release.future;
        try {
          request.response.add(jpeg);
          await request.response.close();
        } catch (_) {
          // 客户端已超时断开，忽略写入异常。
        }
      });
      final watch = Stopwatch()..start();
      final result = await defaultImageFetcher(
        Uri.parse('http://127.0.0.1:${server.port}/slow.jpg'),
        const ImageRequestHeaders(),
        timeout: const Duration(milliseconds: 300),
      );
      watch.stop();
      expect(result.isSuccess, isFalse);
      expect(result.statusCode, 0);
      expect(result.bytes, isNull);
      expect(result.error, contains('超时'));
      expect(
        watch.elapsedMilliseconds,
        lessThan(4000),
        reason: '不应等到服务器释放响应后才返回',
      );
    });

    test('服务层不重试 retryable=false 的超限失败，也不写盘、不记负缓存', () async {
      var calls = 0;
      final service = serviceWith((Uri uri, ImageRequestHeaders headers) async {
        calls++;
        return ImageFetchResponse.networkError(
          '图片响应体超过上限 64 字节',
          retryable: false,
        );
      });
      final result = await service.ensure(url('big'), noHeaders);
      expect(result.success, isFalse);
      expect(result.failure, ImageFailure.networkOrServerError);
      expect(result.error, contains('上限'));
      expect(result.error, contains('已尝试 1 次'));
      expect(calls, 1);
      expect(sleeps, isEmpty);
      expect(service.negativeCacheLength, 0);
      expect(await cache.lookup(url('big')), isNull);
    });
  });
}
