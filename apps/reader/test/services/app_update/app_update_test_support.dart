import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:legado_cross/services/app_update/app_update_service.dart';

const String androidAsset = appUpdateAndroidAssetName;
const String windowsAsset = appUpdateWindowsAssetName;
const String macosAsset = appUpdateMacosAssetName;
const String linuxAsset = appUpdateLinuxAssetName;
const String sumsAsset = appUpdateSumsAssetName;

String sha256Hex(List<int> bytes) => sha256.convert(bytes).toString();

List<int> utf8Bytes(String text) => utf8.encode(text);

Map<String, Object?> assetJson({
  required String name,
  required String tag,
  Object? state = 'uploaded',
  Object? size,
  Object? digest,
  Object? browserDownloadUrl,
}) => <String, Object?>{
  'name': name,
  'state': state,
  'size': size,
  'digest': digest,
  'browser_download_url': browserDownloadUrl ?? appUpdateAssetUrl(tag, name),
};

Map<String, Object?> androidAssetJson({
  String tag = 'v1.0.1+2',
  required int size,
  String? sha256,
  Object? digest,
}) => assetJson(
  name: androidAsset,
  tag: tag,
  size: size,
  digest: digest ?? (sha256 == null ? null : 'sha256:$sha256'),
);

Map<String, Object?> windowsAssetJson({
  String tag = 'v1.0.1+2',
  required int size,
  String? sha256,
  Object? digest,
}) => assetJson(
  name: windowsAsset,
  tag: tag,
  size: size,
  digest: digest ?? (sha256 == null ? null : 'sha256:$sha256'),
);

Map<String, Object?> macosAssetJson({
  String tag = 'v1.0.1+2',
  required int size,
  String? sha256,
  Object? digest,
}) => assetJson(
  name: macosAsset,
  tag: tag,
  size: size,
  digest: digest ?? (sha256 == null ? null : 'sha256:$sha256'),
);

Map<String, Object?> linuxAssetJson({
  String tag = 'v1.0.1+2',
  required int size,
  String? sha256,
  Object? digest,
}) => assetJson(
  name: linuxAsset,
  tag: tag,
  size: size,
  digest: digest ?? (sha256 == null ? null : 'sha256:$sha256'),
);

Map<String, Object?> sumsAssetJson({String tag = 'v1.0.1+2', int size = 128}) =>
    assetJson(name: sumsAsset, tag: tag, size: size);

Map<String, Object?> releaseJson({
  required String tag,
  String name = '',
  String body = '',
  Object? draft = false,
  Object? prerelease = true,
  List<Object?> assets = const <Object?>[],
}) => <String, Object?>{
  'tag_name': tag,
  'name': name,
  'body': body,
  'draft': draft,
  'prerelease': prerelease,
  'assets': assets,
};

typedef DownloadHandler = Future<AppUpdateDownloadResponse> Function(Uri uri);

typedef RangeDownloadHandler =
    Future<AppUpdateRangeResponse> Function(Uri uri, int start, String? ifRange);

/// 纯数据脚本化传输：不发任何网络请求，并按 URI 记录调用顺序。
class ScriptedTransport implements AppUpdateTransport {
  ScriptedTransport({
    Map<String, Object>? metadata,
    this.download,
    this.rangeDownload,
  })
    : metadata = metadata ?? <String, Object>{};

  final Map<String, Object> metadata;
  DownloadHandler? download;
  RangeDownloadHandler? rangeDownload;
  final List<Uri> metadataCalls = <Uri>[];
  final List<Uri> downloadCalls = <Uri>[];
  final List<({Uri uri, int start, String? ifRange})> rangeDownloadCalls =
      <({Uri uri, int start, String? ifRange})>[];

  void setMetadataJson(Uri uri, String body, {int statusCode = 200}) {
    metadata[uri.toString()] = AppUpdateMetadataResult(
      statusCode: statusCode,
      body: body,
    );
  }

  void setMetadataError(Uri uri, Object error) {
    metadata[uri.toString()] = error;
  }

  @override
  Future<AppUpdateMetadataResult> fetchMetadata(Uri uri) async {
    metadataCalls.add(uri);
    final value = metadata[uri.toString()];
    if (value == null) {
      throw StateError('Unexpected metadata request: $uri');
    }
    if (value is AppUpdateMetadataResult) return value;
    throw value;
  }

  @override
  Future<AppUpdateDownloadResponse> openDownload(Uri uri) async {
    downloadCalls.add(uri);
    final handler = download;
    if (handler == null) {
      throw StateError('Unexpected download request: $uri');
    }
    return handler(uri);
  }

  @override
  Future<AppUpdateRangeResponse> openDownloadRange(
    Uri uri, {
    int start = 0,
    String? ifRange,
  }) async {
    rangeDownloadCalls.add((uri: uri, start: start, ifRange: ifRange));
    final handler = rangeDownload;
    if (handler == null) {
      throw StateError('Unexpected range download request: $uri');
    }
    return handler(uri, start, ifRange);
  }
}

/// 一次性响应：把固定分块作为响应流返回。
class TestDownloadResponse implements AppUpdateDownloadResponse {
  TestDownloadResponse({
    this.statusCode = 200,
    this.contentLength,
    required this.body,
    this.onClose,
  });

  @override
  final int statusCode;

  @override
  final int? contentLength;

  @override
  final Stream<List<int>> body;
  final Future<void> Function()? onClose;
  int closeCalls = 0;

  @override
  Future<void> close() async {
    closeCalls++;
    await onClose?.call();
  }
}

/// 可手工推送分块、可挂起的下载响应（单订阅控制器会缓冲先到事件）。
class ManualDownloadResponse implements AppUpdateDownloadResponse {
  ManualDownloadResponse({this.statusCode = 200, this.contentLength});

  final StreamController<List<int>> _controller = StreamController<List<int>>();
  int closeCalls = 0;

  @override
  final int statusCode;

  @override
  final int? contentLength;

  void add(List<int> chunk) => _controller.add(chunk);

  Future<void> end() => _controller.close();

  void addError(Object error) => _controller.addError(error);

  @override
  Stream<List<int>> get body => _controller.stream;

  @override
  Future<void> close() async {
    closeCalls++;
    if (!_controller.isClosed) {
      unawaited(_controller.close());
    }
  }
}

/// 把字节按固定大小切片成流。
Stream<List<int>> chunkedBytes(List<int> bytes, {int chunkSize = 4}) async* {
  for (var offset = 0; offset < bytes.length; offset += chunkSize) {
    final end = offset + chunkSize < bytes.length
        ? offset + chunkSize
        : bytes.length;
    yield bytes.sublist(offset, end);
  }
}

Future<void> waitUntil(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 5),
  String reason = '',
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('waitUntil timed out: $reason');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

AppRelease androidReleaseFor(
  List<int> payload, {
  String version = '1.0.1',
  int? build = 2,
  String tag = 'v1.0.1+2',
}) => AppRelease(
  version: AppVersion(version, build),
  tag: tag,
  url: Uri.parse(appUpdateAssetUrl(tag, androidAsset)),
  sizeBytes: payload.length,
  sha256: sha256Hex(payload),
);

/// 一次性 Range 响应：把固定分块作为响应流返回。
class TestRangeResponse implements AppUpdateRangeResponse {
  TestRangeResponse({
    this.statusCode = 206,
    this.contentRange,
    this.rangeStart,
    this.rangeEnd,
    this.totalLength,
    this.etag,
    required this.body,
    this.onClose,
  });

  @override
  final int statusCode;

  @override
  final String? contentRange;

  @override
  final int? rangeStart;

  @override
  final int? rangeEnd;

  @override
  final int? totalLength;

  @override
  final String? etag;

  @override
  final Stream<List<int>> body;
  final Future<void> Function()? onClose;
  int closeCalls = 0;

  @override
  Future<void> close() async {
    closeCalls++;
    await onClose?.call();
  }
}

/// 可手工推送分块、可挂起的 Range 响应。
class ManualRangeResponse implements AppUpdateRangeResponse {
  ManualRangeResponse({
    this.statusCode = 206,
    this.contentRange,
    this.rangeStart = 0,
    this.rangeEnd,
    this.totalLength,
    this.etag,
  });

  final StreamController<List<int>> _controller = StreamController<List<int>>();
  int closeCalls = 0;

  @override
  final int statusCode;

  @override
  final String? contentRange;

  @override
  final int? rangeStart;

  @override
  final int? rangeEnd;

  @override
  final int? totalLength;

  @override
  final String? etag;

  void add(List<int> chunk) => _controller.add(chunk);

  void addError(Object error) => _controller.addError(error);

  Future<void> end() => _controller.close();

  @override
  Stream<List<int>> get body => _controller.stream;

  @override
  Future<void> close() async {
    closeCalls++;
    if (!_controller.isClosed) {
      unawaited(_controller.close());
    }
  }
}

/// 构造一个 206 续传响应，自动补全 rangeStart/rangeEnd/totalLength。
TestRangeResponse range206For(
  List<int> payload, {
  int start = 0,
  String? etag = 'W/"v1"',
  int? totalLength,
  int chunkSize = 5,
}) {
  final total = totalLength ?? payload.length;
  final bytes = payload.sublist(start);
  final end = start + bytes.length - 1;
  return TestRangeResponse(
    statusCode: 206,
    contentRange: 'bytes $start-$end/$total',
    rangeStart: start,
    rangeEnd: end,
    totalLength: total,
    etag: etag,
    body: chunkedBytes(bytes, chunkSize: chunkSize),
  );
}

/// 构造一个 200 全量响应（服务器忽略 Range 或 If-Range 未命中）。
TestRangeResponse range200For(
  List<int> payload, {
  String? etag = 'W/"v2"',
  int? contentLength,
  int chunkSize = 5,
}) => TestRangeResponse(
  statusCode: 200,
  totalLength: contentLength ?? payload.length,
  etag: etag,
  body: chunkedBytes(payload, chunkSize: chunkSize),
);

/// 构造一个 416 响应（分片已满足完整长度或范围不可满足）。
TestRangeResponse range416For({int? totalLength}) => TestRangeResponse(
  statusCode: 416,
  contentRange: totalLength == null ? null : 'bytes */$totalLength',
  totalLength: totalLength,
  body: const Stream<List<int>>.empty(),
);

AppRelease macosReleaseFor(
  List<int> payload, {
  String version = '1.0.1',
  int? build = 2,
  String tag = 'v1.0.1+2',
}) => AppRelease(
  version: AppVersion(version, build),
  tag: tag,
  url: Uri.parse(appUpdateAssetUrl(tag, macosAsset)),
  sizeBytes: payload.length,
  sha256: sha256Hex(payload),
);

AppRelease linuxReleaseFor(
  List<int> payload, {
  String version = '1.0.1',
  int? build = 2,
  String tag = 'v1.0.1+2',
}) => AppRelease(
  version: AppVersion(version, build),
  tag: tag,
  url: Uri.parse(appUpdateAssetUrl(tag, linuxAsset)),
  sizeBytes: payload.length,
  sha256: sha256Hex(payload),
);

AppRelease windowsReleaseFor(
  List<int> payload, {
  String version = '1.0.1',
  int? build = 2,
  String tag = 'v1.0.1+2',
}) => AppRelease(
  version: AppVersion(version, build),
  tag: tag,
  url: Uri.parse(appUpdateAssetUrl(tag, windowsAsset)),
  sizeBytes: payload.length,
  sha256: sha256Hex(payload),
);
