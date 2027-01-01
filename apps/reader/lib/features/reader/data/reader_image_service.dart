import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'reader_image_cache.dart';
import 'reader_image_headers.dart';
import 'reader_image_offline_store.dart';

/// 图片缓存层选择。
enum ImageTier {
  /// 可淘汰 LRU 层（现有 512 MiB 层）。
  evictable,

  /// 离线固定层（按 bookHash 作用域固定保存，单独配额）。
  offline,
}

/// 图片字节来源。
enum ImageSource {
  /// 离线固定层命中。
  offlineCache,

  /// 可淘汰层命中。
  evictableCache,

  /// 本次经网络获取成功。
  network,

  /// 未得到可用图片（失败）。
  none,
}

/// 失败分类，供调用方区分可辨识的失败原因。
enum ImageFailure {
  /// 负缓存命中（近期该地址已确定性失败）。
  negativeCache,

  /// 4xx（非 429）客户端错误，不重试。
  ///
  /// 仅 404/410 视为确定性不存在并记入负缓存（7 天）；400/401/403/405/408 等
  /// 多为可恢复问题（鉴权失效、防盗链、参数/方法错误、瞬时超时），不记负缓存。
  httpClientError,

  /// 网络错误 / 5xx / 429，重试耗尽后仍失败。
  networkOrServerError,

  /// 响应不是受支持的图片（magic bytes 校验失败或内容为空），不写盘。
  invalidImage,

  /// 离线固定层写入失败（可能超出配额或磁盘写入异常）。
  ///
  /// 兼容保留：当前 [ReaderImageService.ensure] 不再把 pin 失败当作坏图返回，
  /// 而是降级写入可淘汰层并在 [ImageFetchResult.warning] 中标注「未固定」。
  /// 枚举本身保留以维持公共 API 稳定，便于调用方对历史结果做分类。
  offlinePinFailed,
}

/// 一次图片网络获取的结果（由可注入的 fetcher 返回）。
class ImageFetchResponse {
  const ImageFetchResponse({
    this.bytes,
    this.statusCode = 200,
    this.error,
    this.retryable = true,
  });

  /// 响应体字节；非 2xx 或网络错误时可为 null。
  final List<int>? bytes;

  /// HTTP 状态码；0 表示网络层错误（未收到响应）。
  final int statusCode;

  /// 可选的错误/原因摘要（如 HTTP reason phrase 或异常文本）。
  final String? error;

  /// 失败是否可重试；false 表示确定性失败（如响应体超过上限），服务层不重试。
  final bool retryable;

  /// 2xx 成功响应。
  factory ImageFetchResponse.ok(List<int> bytes) =>
      ImageFetchResponse(bytes: bytes, statusCode: 200);

  /// 非 2xx 的 HTTP 响应。
  factory ImageFetchResponse.http(int statusCode, [String? error]) =>
      ImageFetchResponse(statusCode: statusCode, error: error);

  /// 网络层错误（超时、连接失败、DNS 等），statusCode 记 0。
  factory ImageFetchResponse.networkError(String error, {bool retryable = true}) =>
      ImageFetchResponse(statusCode: 0, error: error, retryable: retryable);

  bool get isSuccess => statusCode >= 200 && statusCode < 300;
}

/// 图片获取回调：给定目标地址与已构建的请求头，返回响应字节与状态。
typedef ImageFetcher =
    Future<ImageFetchResponse> Function(
      Uri uri,
      ImageRequestHeaders headers,
    );

/// 可注入的等待函数（默认 `Future.delayed`；测试注入计数避免真实等待）。
typedef ImageSleep = Future<void> Function(Duration duration);

/// 图片获取结果：来源（离线命中/可淘汰命中/网络）、成功/失败与错误摘要。
class ImageFetchResult {
  const ImageFetchResult({
    required this.success,
    required this.source,
    this.bytes,
    this.error,
    this.failure,
    this.warning,
  });

  /// 命中缓存（离线固定层或可淘汰层）。
  const ImageFetchResult.hit({
    required this.source,
    required Uint8List bytes,
    this.warning,
  })
    : success = true,
      // ignore: prefer_initializing_formals
      bytes = bytes,
      error = null,
      failure = null;

  /// 本次从网络获取并成功返回字节（离线固定层失败时降级写入可淘汰层）。
  const ImageFetchResult.fetched(Uint8List bytes, {this.warning})
    : success = true,
      source = ImageSource.network,
      // ignore: prefer_initializing_formals
      bytes = bytes,
      error = null,
      failure = null;

  /// 失败结果，[error] 为可展示的摘要，[failure] 为可辨识的分类。
  const ImageFetchResult.failed({
    required this.failure,
    required this.error,
    this.source = ImageSource.none,
  }) : success = false,
       bytes = null,
       warning = null;

  final bool success;
  final ImageSource source;
  final Uint8List? bytes;
  final String? error;
  final ImageFailure? failure;

  /// 成功结果的警示信息（如 offline 模式下补固定/固定失败而「未固定」）。
  ///
  /// 为 null 表示一切按目标层完成；非 null 时 [success] 仍为 true。
  final String? warning;

  /// 成功且字节来自缓存（未发起本次网络请求）。
  bool get isCached => success && source != ImageSource.network;
}

/// 判断字节是否为受支持的图片格式（只校验文件头 magic bytes）。
///
/// 支持 JPEG（FF D8 FF）、PNG（89 50 4E 47）、GIF（47 49 46）、
/// WEBP（RIFF....WEBP）。AVIF/HEIC 后置，当前一律返回 false。
bool isSupportedImageBytes(List<int> bytes) {
  if (bytes.length >= 3 &&
      bytes[0] == 0xFF &&
      bytes[1] == 0xD8 &&
      bytes[2] == 0xFF) {
    return true; // JPEG
  }
  if (bytes.length >= 4 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47) {
    return true; // PNG
  }
  if (bytes.length >= 3 &&
      bytes[0] == 0x47 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46) {
    return true; // GIF
  }
  if (bytes.length >= 12 &&
      bytes[0] == 0x52 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x46 &&
      bytes[8] == 0x57 &&
      bytes[9] == 0x45 &&
      bytes[10] == 0x42 &&
      bytes[11] == 0x50) {
    return true; // WEBP (RIFF....WEBP)
  }
  return false;
}

/// 默认单次图片请求总超时（连接 + 响应头 + 读完响应体）。
const Duration defaultImageRequestTimeout = Duration(seconds: 20);

/// 默认单张图片响应体上限：32 MiB，超限立即停止读取并报错（不写盘、不重试）。
const int defaultImageMaxBytes = 32 * 1024 * 1024;

/// 默认网络 fetcher：用 dart:io HttpClient 发起 GET，透传已构建请求头。
///
/// - [timeout]：单次请求总超时（连接 + 响应头 + 读完响应体），超时返回
///   [ImageFetchResponse.networkError]（可重试，由服务层按退避重试）。
/// - [maxBytes]：响应体字节上限，超限立即中止读取并返回不可重试的失败
///   （不返回字节、不写盘），避免大文件/无限流占满内存。
Future<ImageFetchResponse> defaultImageFetcher(
  Uri uri,
  ImageRequestHeaders headers, {
  Duration timeout = defaultImageRequestTimeout,
  int maxBytes = defaultImageMaxBytes,
}) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
  try {
    return await _downloadImage(client, uri, headers, maxBytes: maxBytes)
        .timeout(timeout);
  } on TimeoutException {
    return ImageFetchResponse.networkError(
      '图片请求超时（${timeout.inMilliseconds}ms）',
    );
  } on _ImageResponseTooLargeException catch (error) {
    return ImageFetchResponse.networkError(error.toString(), retryable: false);
  } catch (error) {
    return ImageFetchResponse.networkError(error.toString());
  } finally {
    client.close(force: true);
  }
}

Future<ImageFetchResponse> _downloadImage(
  HttpClient client,
  Uri uri,
  ImageRequestHeaders headers, {
  required int maxBytes,
}) async {
  final request = await client.getUrl(uri);
  request.headers.removeAll(HttpHeaders.acceptEncodingHeader);
  headers.headers.forEach((name, value) {
    if (name.isNotEmpty && value.isNotEmpty) {
      request.headers.set(name, value);
    }
  });
  final response = await request.close();
  final status = response.statusCode;
  if (status < 200 || status >= 300) {
    try {
      await response.drain<void>();
    } catch (_) {
      // 丢弃错误响应体失败不影响状态码汇报。
    }
    return ImageFetchResponse.http(status, response.reasonPhrase);
  }
  if (response.contentLength > maxBytes) {
    throw _ImageResponseTooLargeException(maxBytes);
  }
  final builder = BytesBuilder(copy: false);
  var received = 0;
  await for (final chunk in response) {
    received += chunk.length;
    if (received > maxBytes) {
      throw _ImageResponseTooLargeException(maxBytes);
    }
    builder.add(chunk);
  }
  return ImageFetchResponse.ok(builder.takeBytes());
}

/// 响应体超过字节上限时抛出，由 [defaultImageFetcher] 转为不可重试失败。
class _ImageResponseTooLargeException implements Exception {
  const _ImageResponseTooLargeException(this.maxBytes);

  final int maxBytes;

  @override
  String toString() => '图片响应体超过上限 $maxBytes 字节';
}

/// 统一图片服务：离线固定层 → 可淘汰层 → 网络（带重试、magic 校验、负缓存）。
///
/// - 查图顺序：tier=offline 且提供 bookHash 时先查离线固定层；其后任何 tier
///   都会查可淘汰层；都未命中才发起网络请求。
/// - offline 模式命中可淘汰层时顺带补一次离线固定（pin）；补固定失败不影响
///   本次成功，只在 [ImageFetchResult.warning] 标注「未固定」。
/// - 重试：最多 [maxAttempts] 次尝试，退避 500ms/1500ms（可注入 sleep）；
///   网络错误 / 5xx / 429 可重试，重试耗尽后不记负缓存（避免瞬时故障被长期屏蔽）；
///   3xx 等其它非 2xx 不重试；fetcher 标记 retryable=false 的失败也不重试。
/// - 4xx（非 429）不重试：仅 404/410 视为确定性不存在并记入内存负缓存
///   （TTL 默认 7 天，可注入 clock）；400/401/403/405/408 等可恢复错误不记负缓存。
/// - 写入前校验 magic bytes：非法不写盘、不记负缓存，返回 [ImageFailure.invalidImage]。
/// - 写层：tier=offline 且 bookHash 非空先写离线固定层；pin 失败（配额满/磁盘
///   异常）时降级写入可淘汰层并仍返回成功（source=network），在
///   [ImageFetchResult.warning] 标注「未固定」；其它情况写可淘汰层（写盘失败
///   不影响本次返回字节）。
/// - tier=offline 但 bookHash 为空时降级为可淘汰层写入（无处固定）。
class ReaderImageService {
  /// 单次 ensure 的最大尝试次数（含首次）。
  static const int maxAttempts = 3;

  /// 重试退避：第 1 次失败后等 500ms，第 2 次失败后等 1500ms。
  static const List<Duration> retryBackoff = <Duration>[
    Duration(milliseconds: 500),
    Duration(milliseconds: 1500),
  ];

  /// 负缓存默认 TTL：7 天。
  static const Duration defaultNegativeTtl = Duration(days: 7);

  final ReaderImageCache evictableCache;
  final ReaderImageOfflineStore offlineStore;
  final ImageFetcher _fetcher;
  final ImageSleep _sleep;
  final DateTime Function() _clock;

  /// 负缓存有效期。
  final Duration negativeTtl;

  final Map<String, DateTime> _negativeUntil = <String, DateTime>{};

  ReaderImageService({
    required this.evictableCache,
    required this.offlineStore,
    ImageFetcher? fetcher,
    ImageSleep? sleep,
    DateTime Function()? clock,
    this.negativeTtl = defaultNegativeTtl,
  }) : _fetcher = fetcher ?? defaultImageFetcher,
       _sleep = sleep ?? _defaultSleep,
       _clock = clock ?? DateTime.now;

  static Future<void> _defaultSleep(Duration duration) =>
      Future<void>.delayed(duration);

  /// 确保 [uri] 对应的图片可用，返回来源与字节或失败摘要。
  ///
  /// [headers] 为随网络请求发送的请求头（由 [buildImageRequestHeaders] 构建）。
  Future<ImageFetchResult> ensure(
    Uri uri,
    ImageRequestHeaders headers, {
    String? bookHash,
    ImageTier tier = ImageTier.evictable,
    bool ignoreNegativeCache = false,
  }) async {
    final hash = bookHash?.trim() ?? '';

    // 1. 离线固定层（仅 offline 模式且提供 bookHash）。
    if (tier == ImageTier.offline && hash.isNotEmpty) {
      final offline = await _readFile(await offlineStore.lookup(hash, uri));
      if (offline != null) {
        return ImageFetchResult.hit(
          source: ImageSource.offlineCache,
          bytes: offline,
        );
      }
    }

    // 2. 可淘汰层（任何模式都查）。
    final cached = await _readFile(await evictableCache.lookup(uri));
    if (cached != null) {
      // offline 模式命中可淘汰层：补一次离线固定，避免一直命中可淘汰层而
      // 永不落离线层。补固定失败不影响本次成功，只标注 warning。
      String? warning;
      if (tier == ImageTier.offline && hash.isNotEmpty) {
        final pinned = await _tryPin(hash, uri, cached);
        if (!pinned) {
          warning =
              '未固定到离线层：离线固定层写入失败（可能超出配额或磁盘异常），本次返回可淘汰缓存';
        }
      }
      return ImageFetchResult.hit(
        source: ImageSource.evictableCache,
        bytes: cached,
        warning: warning,
      );
    }

    // 3. 内存负缓存（可绕过）。
    final key = uri.toString();
    if (!ignoreNegativeCache) {
      final until = _negativeUntil[key];
      if (until != null) {
        if (_clock().isBefore(until)) {
          return const ImageFetchResult.failed(
            failure: ImageFailure.negativeCache,
            error: '负缓存命中：该图片地址近期已确定性失败',
          );
        }
        _negativeUntil.remove(key);
      }
    }

    // 4. 网络获取（含重试）。
    final attempt = await _fetchWithRetry(uri, headers);
    if (!attempt.ok) {
      if (attempt.negativeCacheStatus != null) {
        _negativeUntil[key] = _clock().add(negativeTtl);
      }
      return ImageFetchResult.failed(
        failure: attempt.failure!,
        error: attempt.error ?? '图片获取失败',
      );
    }

    final raw = attempt.bytes;
    if (raw == null || raw.isEmpty) {
      return const ImageFetchResult.failed(
        failure: ImageFailure.invalidImage,
        error: '图片内容为空',
      );
    }
    final bytes = raw is Uint8List ? raw : Uint8List.fromList(raw);

    // 5. 写入前 magic bytes 校验：非法不写盘、不触碰已有缓存。
    if (!isSupportedImageBytes(bytes)) {
      return const ImageFetchResult.failed(
        failure: ImageFailure.invalidImage,
        error: '图片内容校验失败：响应不是受支持的图片格式',
      );
    }

    // 网络取图成功且内容合法：清除该地址可能残留的旧负缓存条目。
    _negativeUntil.remove(key);

    // 6. 写入目标层。
    if (tier == ImageTier.offline && hash.isNotEmpty) {
      final pinned = await _tryPin(hash, uri, bytes);
      if (pinned) {
        return ImageFetchResult.fetched(bytes);
      }
      // pin 失败（离线配额满/磁盘异常）不应把已下载的合法字节当坏图丢弃：
      // 降级写入可淘汰层，仍返回成功（source=network），用 warning 标注未固定。
      try {
        await evictableCache.put(uri, bytes);
      } catch (_) {
        // 可淘汰层写盘失败不影响本次返回字节。
      }
      return ImageFetchResult.fetched(
        bytes,
        warning:
            '未固定到离线层：离线固定层写入失败（可能超出配额或磁盘异常），已降级写入可淘汰层',
      );
    }

    try {
      await evictableCache.put(uri, bytes);
    } catch (_) {
      // 可淘汰层写盘失败不影响本次返回字节（与阅读页现有行为一致）。
    }
    return ImageFetchResult.fetched(bytes);
  }

  /// 尝试把字节固定到离线层；任何异常都折算为 false（由调用方决定降级或告警）。
  Future<bool> _tryPin(String hash, Uri uri, List<int> bytes) async {
    try {
      return await offlineStore.pin(hash, uri, bytes);
    } catch (_) {
      return false;
    }
  }

  /// 清空内存负缓存；可选只清某个 [uri]。
  void clearNegativeCache([Uri? uri]) {
    if (uri == null) {
      _negativeUntil.clear();
    } else {
      _negativeUntil.remove(uri.toString());
    }
  }

  /// 当前内存负缓存条目数（便于诊断与测试）。
  int get negativeCacheLength => _negativeUntil.length;

  /// 重试循环：4xx（非 429）、3xx 及 retryable=false 的失败不重试；
  /// 网络错误/5xx/429 按退避重试。
  Future<_FetchAttempt> _fetchWithRetry(
    Uri uri,
    ImageRequestHeaders headers,
  ) async {
    _FetchAttempt? last;
    var attempts = 0;
    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      if (attempt > 0) {
        final index = attempt - 1 < retryBackoff.length
            ? attempt - 1
            : retryBackoff.length - 1;
        await _sleep(retryBackoff[index]);
      }
      attempts++;
      ImageFetchResponse? response;
      String? thrown;
      try {
        response = await _fetcher(uri, headers);
      } catch (error) {
        thrown = error.toString();
      }
      if (thrown != null) {
        last = _FetchAttempt(
          failure: ImageFailure.networkOrServerError,
          error: '网络错误：$thrown',
        );
        continue;
      }
      final status = response?.statusCode ?? 0;
      if (status == 0) {
        final detail = response?.error ?? '请求失败';
        last = _FetchAttempt(
          failure: ImageFailure.networkOrServerError,
          error: '网络错误：$detail',
        );
        if (response != null && !response.retryable) break;
        continue;
      }
      if (status >= 200 && status < 300) {
        return _FetchAttempt(bytes: response!.bytes);
      }
      final detail = (response?.error ?? '').trim();
      final suffix = detail.isEmpty ? '' : '：$detail';
      if (status >= 400 && status < 500 && status != 429) {
        // 4xx（非 429）：不重试。仅 404/410 视为确定性不存在并由调用方记
        // 7 天负缓存；400/401/403/405/408 等多为可恢复问题（鉴权失效、
        // 防盗链、参数/方法错误、瞬时超时），不记负缓存，下次 ensure 再试。
        final permanent = status == 404 || status == 410;
        return _FetchAttempt(
          failure: ImageFailure.httpClientError,
          error: 'HTTP $status$suffix',
          negativeCacheStatus: permanent ? status : null,
        );
      }
      if (status >= 300 && status < 400) {
        // 3xx（HttpClient 已跟随重定向后仍返回 3xx）：不重试也不记负缓存。
        return _FetchAttempt(
          failure: ImageFailure.networkOrServerError,
          error: 'HTTP $status$suffix',
        );
      }
      // 5xx、429 及其它非 2xx：可重试。
      last = _FetchAttempt(
        failure: ImageFailure.networkOrServerError,
        error: 'HTTP $status$suffix',
      );
    }
    final error = last?.error ?? '图片下载失败';
    return _FetchAttempt(
      failure: last?.failure ?? ImageFailure.networkOrServerError,
      error: '$error（已尝试 $attempts 次）',
    );
  }

  Future<Uint8List?> _readFile(File? file) async {
    if (file == null) return null;
    try {
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty) return null;
      return bytes;
    } on FileSystemException {
      return null;
    }
  }
}

class _FetchAttempt {
  _FetchAttempt({
    this.bytes,
    this.error,
    this.failure,
    this.negativeCacheStatus,
  });

  final List<int>? bytes;
  final String? error;
  final ImageFailure? failure;

  /// 需要记负缓存的状态码（仅 404/410 等确定性客户端错误）。
  final int? negativeCacheStatus;

  bool get ok => failure == null;
}
