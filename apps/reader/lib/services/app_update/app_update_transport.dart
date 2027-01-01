/// 应用更新传输层：可注入的纯数据抽象 + 默认 `dart:io` HTTP 实现。
///
/// 默认实现只访问官方 HTTPS 地址，不携带任何凭据，禁止自动重定向
/// （SHA-256 校验文件与资产下载仅手动跳转到精确的 GitHub 官方 assets hosts）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'app_update_models.dart';

/// 官方仓库与发行资产名称。
const String appUpdateRepoOwner = 'Mr-cjf';
const String appUpdateRepoName = 'legado-cross';
const String appUpdateAndroidAssetName = 'legado-cross-android.apk';
const String appUpdateWindowsAssetName = 'legado-cross-windows-x64.zip';
const String appUpdateMacosAssetName = 'legado-cross-macos-universal.zip';
const String appUpdateLinuxAssetName = 'legado-cross-linux-x64.tar.gz';
const String appUpdateSumsAssetName = 'SHA256SUMS.txt';

/// 全部允许下载的官方应用内资产名（iOS 无应用内资产，仅发布页外链）。
const Set<String> appUpdateDownloadAssetNames = <String>{
  appUpdateAndroidAssetName,
  appUpdateWindowsAssetName,
  appUpdateMacosAssetName,
  appUpdateLinuxAssetName,
};

/// 资产大小合理上限（512 MiB）与校验文件上限（1 MiB）。
const int appUpdateMaxAssetSizeBytes = 512 * 1024 * 1024;
const int appUpdateMaxSumsSizeBytes = 1024 * 1024;

/// 元数据响应体上限（4 MiB）。
const int appUpdateMaxMetadataBytes = 4 * 1024 * 1024;

/// GitHub Releases API（公开匿名 GET，含 prerelease，最多 30 条）。
final Uri appUpdateReleasesUri = Uri.parse(
  'https://api.github.com/repos/$appUpdateRepoOwner/$appUpdateRepoName/releases?per_page=30',
);

/// 更新元数据静态清单（主源）：由发布流程在正式版发布后自动维护，与 GitHub
/// Releases API 数组同构（裁剪版）。`raw.githubusercontent.com` 不消耗 GitHub
/// API 匿名额度，避免 60 次/小时/IP 的限流（403）。
final Uri appUpdateReleasesManifestUri = Uri.parse(
  'https://raw.githubusercontent.com/$appUpdateRepoOwner/$appUpdateRepoName/main/updates/releases.json',
);

/// 公开 API 限流/不可达时的只读回退源（与 API 完全相同的 JSON 数组格式）。
final Uri appUpdatePreviewFallbackUri = Uri.parse(
  'https://raw.githubusercontent.com/$appUpdateRepoOwner/$appUpdateRepoName/main/updates/preview.json',
);

/// 下载重定向允许的精确 GitHub 官方 assets hosts（HTTPS 443）。
const Set<String> appUpdateDownloadRedirectHosts = <String>{
  'release-assets.githubusercontent.com',
  'objects.githubusercontent.com',
  'github-releases.githubusercontent.com',
};

/// 单次元数据请求的 User-Agent（不携带凭据）。
const String appUpdateUserAgent = 'legado-cross-app-update';

/// 元数据响应纯数据结果。
class AppUpdateMetadataResult {
  const AppUpdateMetadataResult({required this.statusCode, required this.body});

  final int statusCode;
  final String body;
}

/// 下载响应纯数据抽象；[body] 必须是一次性的字节流。
abstract interface class AppUpdateDownloadResponse {
  int get statusCode;

  /// 服务端声明的响应长度；未知时为 `null`。
  int? get contentLength;

  Stream<List<int>> get body;

  /// 中止/释放底层连接；必须幂等且不抛异常。
  Future<void> close();
}

/// 可取消的 Range 下载响应纯数据抽象；状态码原样透传（200 全量 / 206 部分
/// 内容 / 416 范围不可满足），仅网络、超时、非法重定向与协议问题才抛
/// [AppUpdateTransportException]，416 不是网络错误。
abstract interface class AppUpdateRangeResponse {
  /// HTTP 状态码；200、206 与 416 原样返回。
  int get statusCode;

  /// 原始 `Content-Range` 响应头（如 `bytes 100-199/200`、`bytes */200`）；缺省为 `null`。
  String? get contentRange;

  /// 206 响应 `Content-Range` 声明的起始偏移；非 206 或无法解析时为 `null`。
  int? get rangeStart;

  /// 206 响应 `Content-Range` 声明的结束偏移（含）；非 206 或无法解析时为 `null`。
  int? get rangeEnd;

  /// 资源总长度：206/416 取自 `Content-Range`（`*` 时为 `null`），200 取
  /// `Content-Length`；未知时为 `null`。
  int? get totalLength;

  /// 响应 `ETag`（原样，含引号）；缺省为 `null`。
  String? get etag;

  /// 响应体字节流；416 时为空流。一次性读取，不得重复监听。
  Stream<List<int>> get body;

  /// 取消/释放底层连接；必须幂等且不抛异常。
  Future<void> close();
}

/// 传输失败的分类：[network]/[timeout] 允许继续尝试下一个元数据源。
enum AppUpdateTransportErrorKind {
  network,
  timeout,
  invalidRedirect,
  tooLarge,
  protocol,
}

/// 传输层异常；消息不面向 UI（由服务层转换为中文提示）。
class AppUpdateTransportException implements Exception {
  const AppUpdateTransportException(this.kind);

  final AppUpdateTransportErrorKind kind;

  @override
  String toString() => 'AppUpdateTransportException(${kind.name})';
}

/// 更新元数据与资产下载的可注入传输抽象（测试注入 fake，不访问网络）。
abstract interface class AppUpdateTransport {
  /// 获取元数据文本。
  ///
  /// 仅支持静态清单、API、preview 回退与 SHA256SUMS.txt 官方地址；非 200
  /// 状态码以 [AppUpdateMetadataResult.statusCode] 返回。网络/超时/超限/非法
  /// 重定向抛 [AppUpdateTransportException]；响应体非 UTF-8 抛
  /// [AppUpdateException]。
  Future<AppUpdateMetadataResult> fetchMetadata(Uri uri);

  /// 发起下载并返回最终响应（默认实现仅允许官方资产地址及限定跳转）。
  Future<AppUpdateDownloadResponse> openDownload(Uri uri);

  /// 发起可取消的流式 Range 下载请求（`Range: bytes=<start>-`，可选 `If-Range`）。
  ///
  /// 默认实现仅允许官方应用内资产地址及白名单重定向；200/206/416 原样返回，
  /// 不当作网络错误。响应流由调用方消费并通过 [AppUpdateRangeResponse.close]
  /// 释放连接。
  Future<AppUpdateRangeResponse> openDownloadRange(
    Uri uri, {
    int start = 0,
    String? ifRange,
  });
}

final RegExp _threePart = RegExp(r'^[0-9]{1,9}\.[0-9]{1,9}\.[0-9]{1,9}$');
final RegExp _sha256Hex = RegExp(r'^[0-9a-f]{64}$');
final RegExp _sha256HexUpper = RegExp(r'^[0-9a-fA-F]{64}$');
final RegExp _previewTagPattern = RegExp(r'^preview-[0-9a-f]{7}$');
final RegExp _contentRangeBytesPattern = RegExp(
  r'^bytes\s+(\d{1,15})-(\d{1,15})/(\d{1,15}|\*)$',
  caseSensitive: false,
);
final RegExp _contentRangeUnsatisfiedPattern = RegExp(
  r'^bytes\s+\*/(\d{1,15})$',
  caseSensitive: false,
);

bool _isAsciiDigit(int codeUnit) => codeUnit >= 0x30 && codeUnit <= 0x39;
bool _isAsciiAlpha(int codeUnit) =>
    (codeUnit >= 0x41 && codeUnit <= 0x5A) ||
    (codeUnit >= 0x61 && codeUnit <= 0x7A);
bool _isAsciiAlphaNumeric(int codeUnit) =>
    _isAsciiDigit(codeUnit) || _isAsciiAlpha(codeUnit);

/// release tag 合法性：ASCII 字母数字、`.-_+`，首字符字母数字，长度 1-100，
/// 不含 `..`。
bool isValidAppReleaseTag(String tag) {
  if (tag.isEmpty || tag.length > 100) return false;
  if (!_isAsciiAlphaNumeric(tag.codeUnitAt(0))) return false;
  if (tag.contains('..')) return false;
  for (final code in tag.codeUnits) {
    if (!_isAsciiAlphaNumeric(code) &&
        code != 0x2D && // -
        code != 0x2E && // .
        code != 0x5F && // _
        code != 0x2B) {
      // +
      return false;
    }
  }
  return true;
}

/// 官方预览 tag 合法性：`preview-<7 位小写十六进制>`（iOS 发布页外链要求）。
bool isValidAppPreviewTag(String tag) => _previewTagPattern.hasMatch(tag);

/// 三段版本字符串是否合法（`MAJOR.MINOR.PATCH`）。
bool isValidAppVersionTriple(String version) => _threePart.hasMatch(version);

/// 是否为 64 位小写十六进制 SHA-256。
bool isLowerHexSha256(String value) => _sha256Hex.hasMatch(value);

/// 是否为 64 位十六进制 SHA-256（大小写均可）。
bool isHexSha256(String value) => _sha256HexUpper.hasMatch(value);

/// 官方 release 资产地址：`https://github.com/Mr-cjf/legado-cross/releases/download/<tag>/<name>`。
String appUpdateAssetUrl(String tag, String name) =>
    'https://github.com/$appUpdateRepoOwner/$appUpdateRepoName/releases/download/$tag/$name';

/// 精确核对官方 release 资产地址（协议/主机/端口/无凭据/无查询/无片段 + tag 合法）。
bool isOfficialAppUpdateAssetUri(Uri uri, String tag, String name) {
  if (!isValidAppReleaseTag(tag)) return false;
  if (uri.scheme != 'https' ||
      uri.host != 'github.com' ||
      uri.port != 443 ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment) {
    return false;
  }
  return uri.toString() == appUpdateAssetUrl(tag, name);
}

/// 精确核对官方 release tag 页面地址（供 iOS 外链打开）。
bool isAllowedAppUpdateReleasePageUri(Uri uri) {
  if (uri.scheme != 'https' ||
      uri.host != 'github.com' ||
      uri.port != 443 ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment) {
    return false;
  }
  final segments = uri.pathSegments;
  if (segments.length != 5 ||
      segments[0] != appUpdateRepoOwner ||
      segments[1] != appUpdateRepoName ||
      segments[2] != 'releases' ||
      segments[3] != 'tag') {
    return false;
  }
  final tag = segments[4];
  if (!isValidAppReleaseTag(tag)) return false;
  return uri.toString() == appUpdateReleasePageUrl(tag);
}

/// 允许的元数据地址：静态清单、API、preview 回退、官方 SHA256SUMS.txt release 资产。
bool isAllowedAppUpdateMetadataUri(Uri uri) {
  final text = uri.toString();
  if (text == appUpdateReleasesManifestUri.toString() ||
      text == appUpdateReleasesUri.toString() ||
      text == appUpdatePreviewFallbackUri.toString()) {
    return true;
  }
  return isAllowedAppUpdateSumsUri(uri);
}

/// 官方 SHA256SUMS.txt release 资产地址（允许有限跳转到 assets hosts）。
bool isAllowedAppUpdateSumsUri(Uri uri) {
  if (uri.scheme != 'https' ||
      uri.host != 'github.com' ||
      uri.port != 443 ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment) {
    return false;
  }
  final segments = uri.pathSegments;
  if (segments.length != 6 ||
      segments[0] != appUpdateRepoOwner ||
      segments[1] != appUpdateRepoName ||
      segments[2] != 'releases' ||
      segments[3] != 'download' ||
      segments[5] != appUpdateSumsAssetName) {
    return false;
  }
  final tag = segments[4];
  if (!isValidAppReleaseTag(tag)) return false;
  return uri.toString() == appUpdateAssetUrl(tag, appUpdateSumsAssetName);
}

/// 允许的下载起始地址（官方应用内资产：APK / Windows、macOS、Linux 压缩包）。
bool isAllowedAppUpdateDownloadStartUri(Uri uri) {
  if (uri.scheme != 'https' ||
      uri.host != 'github.com' ||
      uri.port != 443 ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment) {
    return false;
  }
  final segments = uri.pathSegments;
  if (segments.length != 6 ||
      segments[0] != appUpdateRepoOwner ||
      segments[1] != appUpdateRepoName ||
      segments[2] != 'releases' ||
      segments[3] != 'download') {
    return false;
  }
  final tag = segments[4];
  final name = segments[5];
  if (!appUpdateDownloadAssetNames.contains(name)) return false;
  if (!isValidAppReleaseTag(tag)) return false;
  return uri.toString() == appUpdateAssetUrl(tag, name);
}

/// 下载重定向目标校验：HTTPS 443、无凭据、无片段、精确 host 属于官方 assets hosts。
/// 允许查询串（官方签名 URL 携带参数）。
bool isAllowedAppUpdateDownloadRedirectUri(Uri uri) {
  if (uri.scheme != 'https' || uri.port != 443 || uri.userInfo.isNotEmpty) {
    return false;
  }
  if (uri.hasFragment) return false;
  if (uri.toString().contains(r'\')) return false;
  return appUpdateDownloadRedirectHosts.contains(uri.host.toLowerCase());
}

HttpClient _defaultHttpClient() => HttpClient();

final class _ContentRange {
  const _ContentRange({this.start, this.end, this.total});

  final int? start;
  final int? end;
  final int? total;
}

_ContentRange? _parseContentRange(String? value) {
  if (value == null) return null;
  final text = value.trim();
  if (text.isEmpty) return null;
  final unsatisfied = _contentRangeUnsatisfiedPattern.firstMatch(text);
  if (unsatisfied != null) {
    return _ContentRange(total: int.tryParse(unsatisfied.group(1)!));
  }
  final match = _contentRangeBytesPattern.firstMatch(text);
  if (match == null) return null;
  final start = int.tryParse(match.group(1)!);
  final end = int.tryParse(match.group(2)!);
  if (start == null || end == null || end < start) return null;
  final totalText = match.group(3)!;
  final total = totalText == '*' ? null : int.tryParse(totalText);
  return _ContentRange(start: start, end: end, total: total);
}

/// 校验 `If-Range` 头值：仅允许非空、ASCII 可见字符、长度不超过 256 的 ETag
/// 或 HTTP-date，禁止 CR/LF 等头注入字符。
String? _validatedIfRange(String? ifRange) {
  if (ifRange == null) return null;
  final trimmed = ifRange.trim();
  if (trimmed.isEmpty || trimmed.length > 256) {
    throw ArgumentError.value(ifRange, 'ifRange', 'must be a non-empty ETag');
  }
  for (final code in trimmed.codeUnits) {
    if (code < 0x20 || code > 0x7E) {
      throw ArgumentError.value(ifRange, 'ifRange', 'must be ASCII visible');
    }
  }
  return trimmed;
}

bool _isFixedMetadataUri(Uri uri) {
  final text = uri.toString();
  return text == appUpdateReleasesManifestUri.toString() ||
      text == appUpdateReleasesUri.toString() ||
      text == appUpdatePreviewFallbackUri.toString();
}

/// 基于 `dart:io` [HttpClient] 的默认传输实现。
///
/// - 自动重定向关闭；仅 SHA256SUMS.txt 资产与下载允许手动跳到白名单 hosts。
/// - 元数据请求总超时 [metadataTimeout]、响应体上限 [maxMetadataBytes]。
/// - 下载响应头获取超时 [downloadHeadersTimeout]、最多 [maxDownloadRedirects]
///   次跳转；响应流由服务层限制时长与字节数。
/// - 不写入 Authorization/Cookie 等任何凭据。
final class HttpAppUpdateTransport implements AppUpdateTransport {
  HttpAppUpdateTransport({
    this.metadataTimeout = const Duration(seconds: 15),
    this.downloadHeadersTimeout = const Duration(seconds: 15),
    this.maxMetadataBytes = appUpdateMaxMetadataBytes,
    this.maxDownloadRedirects = 5,
    HttpClient Function()? clientFactory,
  }) : _clientFactory = clientFactory ?? _defaultHttpClient {
    if (metadataTimeout <= Duration.zero) {
      throw ArgumentError.value(
        metadataTimeout,
        'metadataTimeout',
        'must be positive',
      );
    }
    if (downloadHeadersTimeout <= Duration.zero) {
      throw ArgumentError.value(
        downloadHeadersTimeout,
        'downloadHeadersTimeout',
        'must be positive',
      );
    }
    if (maxMetadataBytes <= 0 || maxMetadataBytes > appUpdateMaxMetadataBytes) {
      throw ArgumentError.value(
        maxMetadataBytes,
        'maxMetadataBytes',
        'must be in 1..$appUpdateMaxMetadataBytes',
      );
    }
    if (maxDownloadRedirects < 0) {
      throw ArgumentError.value(
        maxDownloadRedirects,
        'maxDownloadRedirects',
        'must be >= 0',
      );
    }
  }

  final Duration metadataTimeout;
  final Duration downloadHeadersTimeout;
  final int maxMetadataBytes;
  final int maxDownloadRedirects;
  final HttpClient Function() _clientFactory;

  @override
  Future<AppUpdateMetadataResult> fetchMetadata(Uri uri) async {
    if (!isAllowedAppUpdateMetadataUri(uri)) {
      throw const AppUpdateTransportException(
        AppUpdateTransportErrorKind.protocol,
      );
    }
    final allowRedirects = !_isFixedMetadataUri(uri);
    final client = _clientFactory()..connectionTimeout = metadataTimeout;
    try {
      return await _fetchMetadata(
        client,
        uri,
        allowRedirects,
      ).timeout(metadataTimeout);
    } on AppUpdateTransportException {
      rethrow;
    } on AppUpdateException {
      rethrow;
    } on TimeoutException {
      throw const AppUpdateTransportException(
        AppUpdateTransportErrorKind.timeout,
      );
    } on SocketException {
      throw const AppUpdateTransportException(
        AppUpdateTransportErrorKind.network,
      );
    } on HttpException {
      throw const AppUpdateTransportException(
        AppUpdateTransportErrorKind.network,
      );
    } catch (_) {
      throw const AppUpdateTransportException(
        AppUpdateTransportErrorKind.protocol,
      );
    } finally {
      client.close(force: true);
    }
  }

  Future<AppUpdateMetadataResult> _fetchMetadata(
    HttpClient client,
    Uri uri,
    bool allowRedirects,
  ) async {
    var current = uri;
    var redirects = 0;
    while (true) {
      final request = await client.getUrl(current);
      request.followRedirects = false;
      request.maxRedirects = 0;
      request.persistentConnection = true;
      request.headers.set(HttpHeaders.userAgentHeader, appUpdateUserAgent);
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      final response = await request.close();
      if (response.isRedirect) {
        final location = response.headers.value(HttpHeaders.locationHeader);
        await _discard(response);
        if (!allowRedirects ||
            location == null ||
            location.isEmpty ||
            redirects >= maxDownloadRedirects) {
          throw const AppUpdateTransportException(
            AppUpdateTransportErrorKind.invalidRedirect,
          );
        }
        final next = current.resolve(location);
        if (!isAllowedAppUpdateDownloadRedirectUri(next)) {
          throw const AppUpdateTransportException(
            AppUpdateTransportErrorKind.invalidRedirect,
          );
        }
        current = next;
        redirects++;
        continue;
      }
      if (response.statusCode != HttpStatus.ok) {
        await _discard(response);
        return AppUpdateMetadataResult(
          statusCode: response.statusCode,
          body: '',
        );
      }
      final declaredLength = response.contentLength;
      if (declaredLength > maxMetadataBytes) {
        await _discard(response);
        throw const AppUpdateTransportException(
          AppUpdateTransportErrorKind.tooLarge,
        );
      }
      final builder = BytesBuilder(copy: false);
      await for (final chunk in response) {
        if (builder.length + chunk.length > maxMetadataBytes) {
          throw const AppUpdateTransportException(
            AppUpdateTransportErrorKind.tooLarge,
          );
        }
        builder.add(chunk);
      }
      try {
        return AppUpdateMetadataResult(
          statusCode: response.statusCode,
          body: utf8.decode(builder.takeBytes()),
        );
      } on FormatException {
        throw const AppUpdateException('更新信息格式错误');
      }
    }
  }

  @override
  Future<AppUpdateDownloadResponse> openDownload(Uri uri) async {
    final opened = await _openAssetResponse(uri);
    return _HttpDownloadResponse(opened.response, opened.client);
  }

  @override
  Future<AppUpdateRangeResponse> openDownloadRange(
    Uri uri, {
    int start = 0,
    String? ifRange,
  }) async {
    if (start < 0) {
      throw ArgumentError.value(start, 'start', 'must be >= 0');
    }
    final validatedIfRange = _validatedIfRange(ifRange);
    final opened = await _openAssetResponse(
      uri,
      range: 'bytes=$start-',
      ifRange: validatedIfRange,
    );
    return _HttpRangeResponse(opened.response, opened.client);
  }

  Future<({HttpClient client, HttpClientResponse response})> _openAssetResponse(
    Uri uri, {
    String? range,
    String? ifRange,
  }) async {
    if (!isAllowedAppUpdateDownloadStartUri(uri)) {
      throw const AppUpdateTransportException(
        AppUpdateTransportErrorKind.protocol,
      );
    }
    final client = _clientFactory()
      ..connectionTimeout = downloadHeadersTimeout
      ..autoUncompress = false;
    try {
      final response = await _openAssetResponseWithRedirects(
        client,
        uri,
        range: range,
        ifRange: ifRange,
      ).timeout(downloadHeadersTimeout * 2);
      return (client: client, response: response);
    } on AppUpdateTransportException {
      client.close(force: true);
      rethrow;
    } on TimeoutException {
      client.close(force: true);
      throw const AppUpdateTransportException(
        AppUpdateTransportErrorKind.timeout,
      );
    } on SocketException {
      client.close(force: true);
      throw const AppUpdateTransportException(
        AppUpdateTransportErrorKind.network,
      );
    } on HttpException {
      client.close(force: true);
      throw const AppUpdateTransportException(
        AppUpdateTransportErrorKind.network,
      );
    } catch (_) {
      client.close(force: true);
      throw const AppUpdateTransportException(
        AppUpdateTransportErrorKind.protocol,
      );
    }
  }

  Future<HttpClientResponse> _openAssetResponseWithRedirects(
    HttpClient client,
    Uri uri, {
    String? range,
    String? ifRange,
  }
  ) async {
    var current = uri;
    var redirects = 0;
    while (true) {
      final request = await client.getUrl(current);
      request.followRedirects = false;
      request.maxRedirects = 0;
      // 保持 HTTP/1.1 持久连接：Connection: close 下大资产流可能被提前断开。
      request.persistentConnection = true;
      request.headers.set(HttpHeaders.userAgentHeader, appUpdateUserAgent);
      request.headers.set(HttpHeaders.acceptHeader, 'application/octet-stream');
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      if (range != null) {
        request.headers.set(HttpHeaders.rangeHeader, range);
      }
      if (ifRange != null) {
        request.headers.set('if-range', ifRange);
      }
      final response = await request.close();
      if (response.isRedirect) {
        final location = response.headers.value(HttpHeaders.locationHeader);
        await _discard(response);
        if (location == null ||
            location.isEmpty ||
            redirects >= maxDownloadRedirects) {
          throw const AppUpdateTransportException(
            AppUpdateTransportErrorKind.invalidRedirect,
          );
        }
        final next = current.resolve(location);
        if (!isAllowedAppUpdateDownloadRedirectUri(next)) {
          throw const AppUpdateTransportException(
            AppUpdateTransportErrorKind.invalidRedirect,
          );
        }
        current = next;
        redirects++;
        continue;
      }
      return response;
    }
  }

  Future<void> _discard(HttpClientResponse response) async {
    try {
      final subscription = response.listen((_) {}, onError: (Object _) {});
      await subscription.cancel();
    } catch (_) {
      // 连接异常时忽略；调用方 finally 会强制关闭 HttpClient。
    }
  }
}

final class _HttpDownloadResponse implements AppUpdateDownloadResponse {
  _HttpDownloadResponse(this._response, this._client);

  final HttpClientResponse _response;
  final HttpClient _client;

  @override
  int get statusCode => _response.statusCode;

  @override
  int? get contentLength {
    final length = _response.contentLength;
    return length >= 0 ? length : null;
  }

  @override
  Stream<List<int>> get body => _response;

  @override
  Future<void> close() async {
    _client.close(force: true);
  }
}

final class _HttpRangeResponse implements AppUpdateRangeResponse {
  _HttpRangeResponse(this._response, this._client);

  final HttpClientResponse _response;
  final HttpClient _client;

  @override
  int get statusCode => _response.statusCode;

  @override
  String? get contentRange {
    final value = _response.headers.value(HttpHeaders.contentRangeHeader);
    if (value == null) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  @override
  int? get rangeStart {
    if (_response.statusCode != HttpStatus.partialContent) return null;
    return _parseContentRange(contentRange)?.start;
  }

  @override
  int? get rangeEnd {
    if (_response.statusCode != HttpStatus.partialContent) return null;
    return _parseContentRange(contentRange)?.end;
  }

  @override
  int? get totalLength {
    final parsed = _parseContentRange(contentRange);
    if (parsed != null && parsed.total != null) return parsed.total;
    if (_response.statusCode == HttpStatus.ok) {
      final length = _response.contentLength;
      return length >= 0 ? length : null;
    }
    return null;
  }

  @override
  String? get etag {
    final value = _response.headers.value(HttpHeaders.etagHeader);
    if (value == null) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  @override
  Stream<List<int>> get body => _response;

  @override
  Future<void> close() async {
    _client.close(force: true);
  }
}
