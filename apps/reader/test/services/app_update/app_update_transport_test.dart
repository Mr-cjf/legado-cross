import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/app_update/app_update_service.dart';

Matcher throwsTransportKind(AppUpdateTransportErrorKind kind) => throwsA(
  isA<AppUpdateTransportException>().having(
    (error) => error.kind,
    'kind',
    kind,
  ),
);

void main() {
  test('下载请求保持持久连接、声明 identity 与 User-Agent，close 后释放 client', () async {
    final payload = utf8.encode('legado-cross-android-apk-payload-transport');
    final requests = <_FakeHttpClientRequest>[];
    final client = _FakeHttpClient((uri) async {
      final request = _FakeHttpClientRequest(
        uri,
        _FakeHttpClientResponse(
          statusCode: HttpStatus.ok,
          contentLength: payload.length,
          body: payload,
        ),
      );
      requests.add(request);
      return request;
    });
    final transport = HttpAppUpdateTransport(clientFactory: () => client);

    final response = await transport.openDownload(
      Uri.parse(appUpdateAssetUrl('v1.0.1+2', appUpdateAndroidAssetName)),
    );
    final request = requests.single;
    expect(request.persistentConnection, isTrue);
    expect(request.followRedirects, isFalse);
    expect(request.maxRedirects, 0);
    final headers = (request.headers as _FakeHttpHeaders).values;
    expect(headers['accept-encoding'], 'identity');
    expect(headers['accept'], 'application/octet-stream');
    expect(headers['user-agent'], appUpdateUserAgent);
    expect(headers['connection'], isNull);

    expect(response.statusCode, HttpStatus.ok);
    expect(response.contentLength, payload.length);
    final received = <int>[];
    await for (final chunk in response.body) {
      received.addAll(chunk);
    }
    expect(received, payload);
    expect(client.closeForce, isEmpty);

    await response.close();
    expect(client.closeForce, <bool>[true]);
  });

  test('元数据请求保持持久连接并在完成后强制关闭 client', () async {
    final body = utf8.encode('[]');
    final requests = <_FakeHttpClientRequest>[];
    final client = _FakeHttpClient((uri) async {
      final request = _FakeHttpClientRequest(
        uri,
        _FakeHttpClientResponse(
          statusCode: HttpStatus.ok,
          contentLength: body.length,
          body: body,
        ),
      );
      requests.add(request);
      return request;
    });
    final transport = HttpAppUpdateTransport(clientFactory: () => client);

    final result = await transport.fetchMetadata(appUpdateReleasesUri);
    expect(result.statusCode, HttpStatus.ok);
    expect(result.body, '[]');
    final request = requests.single;
    expect(request.persistentConnection, isTrue);
    expect(request.followRedirects, isFalse);
    expect(request.maxRedirects, 0);
    final headers = (request.headers as _FakeHttpHeaders).values;
    expect(headers['accept'], 'application/json');
    expect(headers['user-agent'], appUpdateUserAgent);
    expect(headers['connection'], isNull);
    expect(client.closeForce, <bool>[true]);
  });

  test('静态清单元数据请求被允许：不重定向、带 User-Agent 并关闭 client', () async {
    final body = utf8.encode('[]');
    final requests = <_FakeHttpClientRequest>[];
    final client = _FakeHttpClient((uri) async {
      final request = _FakeHttpClientRequest(
        uri,
        _FakeHttpClientResponse(
          statusCode: HttpStatus.ok,
          contentLength: body.length,
          body: body,
        ),
      );
      requests.add(request);
      return request;
    });
    final transport = HttpAppUpdateTransport(clientFactory: () => client);

    final result = await transport.fetchMetadata(
      appUpdateReleasesManifestUri,
    );
    expect(result.statusCode, HttpStatus.ok);
    expect(result.body, '[]');
    expect(requests.single.uri, appUpdateReleasesManifestUri);
    expect(requests.single.followRedirects, isFalse);
    expect(client.closeForce, <bool>[true]);
  });

  group('openDownloadRange', () {
    test('206：透传 Range/If-Range 请求头并解析 Content-Range 与 ETag', () async {
      final payload = utf8.encode('range-bytes');
      const total = 500;
      final requests = <_FakeHttpClientRequest>[];
      final client = _FakeHttpClient((uri) async {
        final request = _FakeHttpClientRequest(
          uri,
          _FakeHttpClientResponse(
            statusCode: HttpStatus.partialContent,
            contentLength: payload.length,
            body: payload,
            headers: <String, String>{
              'content-range':
                  'bytes 100-${100 + payload.length - 1}/$total',
              'etag': '"etag-abc123"',
            },
          ),
        );
        requests.add(request);
        return request;
      });
      final transport = HttpAppUpdateTransport(clientFactory: () => client);
      final uri = Uri.parse(
        appUpdateAssetUrl('v1.0.1+2', appUpdateMacosAssetName),
      );

      final response = await transport.openDownloadRange(
        uri,
        start: 100,
        ifRange: '"etag-abc123"',
      );

      final request = requests.single;
      expect(request.persistentConnection, isTrue);
      expect(request.followRedirects, isFalse);
      final headers = (request.headers as _FakeHttpHeaders).values;
      expect(headers['range'], 'bytes=100-');
      expect(headers['if-range'], '"etag-abc123"');
      expect(headers['accept-encoding'], 'identity');
      expect(headers['user-agent'], appUpdateUserAgent);

      expect(response.statusCode, HttpStatus.partialContent);
      expect(
        response.contentRange,
        'bytes 100-${100 + payload.length - 1}/$total',
      );
      expect(response.rangeStart, 100);
      expect(response.rangeEnd, 100 + payload.length - 1);
      expect(response.totalLength, total);
      expect(response.etag, '"etag-abc123"');

      final received = <int>[];
      await for (final chunk in response.body) {
        received.addAll(chunk);
      }
      expect(received, payload);
      expect(client.closeForce, isEmpty);

      await response.close();
      await response.close();
      expect(client.closeForce, <bool>[true, true]);
    });

    test('200：服务端忽略 Range 时返回全量响应与 Content-Length 总长', () async {
      final payload = utf8.encode('full-body');
      final client = _FakeHttpClient((uri) async {
        return _FakeHttpClientRequest(
          uri,
          _FakeHttpClientResponse(
            statusCode: HttpStatus.ok,
            contentLength: payload.length,
            body: payload,
            headers: <String, String>{'etag': 'W/"weak-etag"'},
          ),
        );
      });
      final transport = HttpAppUpdateTransport(clientFactory: () => client);

      final response = await transport.openDownloadRange(
        Uri.parse(appUpdateAssetUrl('v1.0.1+2', appUpdateLinuxAssetName)),
      );

      expect(response.statusCode, HttpStatus.ok);
      expect(response.contentRange, isNull);
      expect(response.rangeStart, isNull);
      expect(response.rangeEnd, isNull);
      expect(response.totalLength, payload.length);
      expect(response.etag, 'W/"weak-etag"');
      final received = <int>[];
      await for (final chunk in response.body) {
        received.addAll(chunk);
      }
      expect(received, payload);
      await response.close();
    });

    test('416：透传 416 与 bytes */total，不当作网络错误', () async {
      final requests = <_FakeHttpClientRequest>[];
      final client = _FakeHttpClient((uri) async {
        final request = _FakeHttpClientRequest(
          uri,
          _FakeHttpClientResponse(
            statusCode: HttpStatus.requestedRangeNotSatisfiable,
            contentLength: 0,
            body: const <int>[],
            headers: <String, String>{
              'content-range': 'bytes */500',
              'etag': '"etag-416"',
            },
          ),
        );
        requests.add(request);
        return request;
      });
      final transport = HttpAppUpdateTransport(clientFactory: () => client);

      final response = await transport.openDownloadRange(
        Uri.parse(appUpdateAssetUrl('v1.0.1+2', appUpdateAndroidAssetName)),
        start: 500,
        ifRange: '"etag-416"',
      );

      final headers = (requests.single.headers as _FakeHttpHeaders).values;
      expect(headers['range'], 'bytes=500-');
      expect(headers['if-range'], '"etag-416"');

      expect(response.statusCode, HttpStatus.requestedRangeNotSatisfiable);
      expect(response.contentRange, 'bytes */500');
      expect(response.rangeStart, isNull);
      expect(response.rangeEnd, isNull);
      expect(response.totalLength, 500);
      expect(response.etag, '"etag-416"');
      final received = <int>[];
      await for (final chunk in response.body) {
        received.addAll(chunk);
      }
      expect(received, isEmpty);
      await response.close();
    });

    test('重定向仅跳到白名单 hosts 并保留 Range/If-Range 请求头', () async {
      final payload = utf8.encode('redirected-range');
      final requests = <_FakeHttpClientRequest>[];
      final client = _FakeHttpClient((uri) async {
        final request = _FakeHttpClientRequest(
          uri,
          uri.host == 'github.com'
              ? _FakeHttpClientResponse(
                  statusCode: HttpStatus.found,
                  contentLength: 0,
                  body: const <int>[],
                  headers: <String, String>{
                    'location':
                        'https://release-assets.githubusercontent.com/signed?x=1',
                  },
                  redirect: true,
                )
              : _FakeHttpClientResponse(
                  statusCode: HttpStatus.partialContent,
                  contentLength: payload.length,
                  body: payload,
                  headers: <String, String>{
                    'content-range':
                        'bytes 10-${10 + payload.length - 1}/100',
                    'etag': '"redirect-etag"',
                  },
                ),
        );
        requests.add(request);
        return request;
      });
      final transport = HttpAppUpdateTransport(clientFactory: () => client);

      final response = await transport.openDownloadRange(
        Uri.parse(appUpdateAssetUrl('v1.0.1+2', appUpdateMacosAssetName)),
        start: 10,
        ifRange: '"redirect-etag"',
      );

      expect(requests.length, 2);
      expect(requests[0].uri.host, 'github.com');
      expect(requests[1].uri.host, 'release-assets.githubusercontent.com');
      for (final request in requests) {
        final headers = (request.headers as _FakeHttpHeaders).values;
        expect(headers['range'], 'bytes=10-');
        expect(headers['if-range'], '"redirect-etag"');
      }
      expect(response.statusCode, HttpStatus.partialContent);
      expect(response.rangeStart, 10);
      expect(response.totalLength, 100);
      expect(response.etag, '"redirect-etag"');
      await response.close();
    });

    test('重定向到非白名单主机时抛 invalidRedirect 并关闭 client', () async {
      final client = _FakeHttpClient((uri) async {
        return _FakeHttpClientRequest(
          uri,
          _FakeHttpClientResponse(
            statusCode: HttpStatus.found,
            contentLength: 0,
            body: const <int>[],
            headers: <String, String>{
              'location': 'https://evil.example/legado-cross-linux-x64.tar.gz',
            },
            redirect: true,
          ),
        );
      });
      final transport = HttpAppUpdateTransport(clientFactory: () => client);

      await expectLater(
        transport.openDownloadRange(
          Uri.parse(appUpdateAssetUrl('v1.0.1+2', appUpdateLinuxAssetName)),
        ),
        throwsTransportKind(AppUpdateTransportErrorKind.invalidRedirect),
      );
      expect(client.closeForce, <bool>[true]);
    });

    test('start 为负或 If-Range 非法时抛 ArgumentError', () async {
      final transport = HttpAppUpdateTransport(
        clientFactory: () => _FakeHttpClient(
          (uri) async => throw StateError('must not be called'),
        ),
      );
      final uri = Uri.parse(
        appUpdateAssetUrl('v1.0.1+2', appUpdateLinuxAssetName),
      );

      await expectLater(
        transport.openDownloadRange(uri, start: -1),
        throwsArgumentError,
      );
      for (final bad in <String>[
        '',
        '   ',
        '"abc"\r\nX-Injected: 1',
        'a' * 257,
        '中文',
      ]) {
        await expectLater(
          transport.openDownloadRange(uri, ifRange: bad),
          throwsArgumentError,
          reason: bad,
        );
      }
    });

    test('默认实现拒绝未授权起始地址且不发起网络请求', () async {
      final transport = HttpAppUpdateTransport();
      await expectLater(
        transport.openDownloadRange(
          Uri.parse('https://evil.example/$appUpdateMacosAssetName'),
        ),
        throwsTransportKind(AppUpdateTransportErrorKind.protocol),
      );
      await expectLater(
        transport.openDownloadRange(
          Uri.parse(appUpdateAssetUrl('v1.0.1+2', appUpdateSumsAssetName)),
        ),
        throwsTransportKind(AppUpdateTransportErrorKind.protocol),
      );
      await expectLater(
        transport.openDownloadRange(
          Uri.parse(
            'https://github.com/Mr-cjf/legado-cross/releases/download/v1.0.1+2/$appUpdateLinuxAssetName?x=1',
          ),
        ),
        throwsTransportKind(AppUpdateTransportErrorKind.protocol),
      );
    });
  });

  group('URL 白名单（五端）', () {
    test('静态清单元数据地址白名单：仅允许官方仓库 main 上的 releases.json', () {
      expect(
        appUpdateReleasesManifestUri.toString(),
        'https://raw.githubusercontent.com/Mr-cjf/legado-cross/main/updates/releases.json',
      );
      expect(
        isAllowedAppUpdateMetadataUri(appUpdateReleasesManifestUri),
        isTrue,
      );
      for (final url in <String>[
        'https://raw.githubusercontent.com/other/legado-cross/main/updates/releases.json',
        'https://raw.githubusercontent.com/Mr-cjf/other/main/updates/releases.json',
        'https://raw.githubusercontent.com/Mr-cjf/legado-cross/dev/updates/releases.json',
        'https://raw.githubusercontent.com/Mr-cjf/legado-cross/main/updates/other.json',
        'http://raw.githubusercontent.com/Mr-cjf/legado-cross/main/updates/releases.json',
        'https://raw.githubusercontent.com/Mr-cjf/legado-cross/main/updates/releases.json?x=1',
        'https://raw.githubusercontent.com/Mr-cjf/legado-cross/main/updates/releases.json#frag',
      ]) {
        expect(
          isAllowedAppUpdateMetadataUri(Uri.parse(url)),
          isFalse,
          reason: url,
        );
      }
    });

    test('四个应用内资产起始地址允许，其它资产名拒绝', () {
      for (final name in <String>[
        appUpdateAndroidAssetName,
        appUpdateWindowsAssetName,
        appUpdateMacosAssetName,
        appUpdateLinuxAssetName,
      ]) {
        final uri = Uri.parse(appUpdateAssetUrl('v1.0.1+2', name));
        expect(isAllowedAppUpdateDownloadStartUri(uri), isTrue, reason: name);
        expect(
          isOfficialAppUpdateAssetUri(uri, 'v1.0.1+2', name),
          isTrue,
          reason: name,
        );
      }
      for (final name in <String>[
        appUpdateSumsAssetName,
        'legado-cross-ios.ipa',
        'other.apk',
        '',
      ]) {
        expect(
          isAllowedAppUpdateDownloadStartUri(
            Uri.parse(appUpdateAssetUrl('v1.0.1+2', name)),
          ),
          isFalse,
          reason: name,
        );
      }
      expect(
        isAllowedAppUpdateDownloadStartUri(
          Uri.parse(
            'https://github.com/Mr-cjf/legado-cross/releases/download/bad..tag/$appUpdateMacosAssetName',
          ),
        ),
        isFalse,
      );
    });

    test('macOS/Linux 资产地址非法形态拒绝', () {
      const tag = 'v1.0.1+2';
      final badUrls = <String>[
        'https://github.com/other/legado-cross/releases/download/$tag/$appUpdateMacosAssetName',
        'http://github.com/Mr-cjf/legado-cross/releases/download/$tag/$appUpdateLinuxAssetName',
        'https://github.com/Mr-cjf/legado-cross/releases/download/$tag/$appUpdateMacosAssetName?download=1',
        'https://github.com/Mr-cjf/legado-cross/releases/download/$tag/$appUpdateLinuxAssetName#frag',
        'https://github.com/Mr-cjf/legado-cross/releases/download/$tag/$appUpdateMacosAssetName/',
        'https://github.com:8443/Mr-cjf/legado-cross/releases/download/$tag/$appUpdateLinuxAssetName',
        'https://user@github.com/Mr-cjf/legado-cross/releases/download/$tag/$appUpdateMacosAssetName',
        'https://evil.example/$appUpdateLinuxAssetName',
      ];
      for (final url in badUrls) {
        expect(
          isAllowedAppUpdateDownloadStartUri(Uri.parse(url)),
          isFalse,
          reason: url,
        );
      }
    });

    test('release 页面地址白名单（iOS 外链）', () {
      expect(
        appUpdateReleasePageUrl('preview-abc1234'),
        'https://github.com/Mr-cjf/legado-cross/releases/tag/preview-abc1234',
      );
      expect(
        isAllowedAppUpdateReleasePageUri(
          Uri.parse(appUpdateReleasePageUrl('preview-abc1234')),
        ),
        isTrue,
      );
      expect(
        isAllowedAppUpdateReleasePageUri(
          Uri.parse(appUpdateReleasePageUrl('v1.0.1+2')),
        ),
        isTrue,
      );
      final badUrls = <String>[
        'http://github.com/Mr-cjf/legado-cross/releases/tag/preview-abc1234',
        'https://github.com/other/legado-cross/releases/tag/preview-abc1234',
        'https://github.com/Mr-cjf/other/releases/tag/preview-abc1234',
        'https://github.com/Mr-cjf/legado-cross/releases/tag/preview-abc1234?x=1',
        'https://github.com/Mr-cjf/legado-cross/releases/tag/preview-abc1234#frag',
        'https://github.com/Mr-cjf/legado-cross/releases/tag/bad..tag',
        'https://github.com/Mr-cjf/legado-cross/releases/tag/',
        'https://github.com/Mr-cjf/legado-cross/releases/tag/preview-abc1234/',
        'https://github.com:8443/Mr-cjf/legado-cross/releases/tag/preview-abc1234',
        'https://user@github.com/Mr-cjf/legado-cross/releases/tag/preview-abc1234',
        'https://evil.example/Mr-cjf/legado-cross/releases/tag/preview-abc1234',
        'https://github.com/Mr-cjf/legado-cross/releases/download/v1.0.1+2/$appUpdateMacosAssetName',
      ];
      for (final url in badUrls) {
        expect(
          isAllowedAppUpdateReleasePageUri(Uri.parse(url)),
          isFalse,
          reason: url,
        );
      }
    });

    test('preview tag 仅接受 preview-<7 位小写十六进制>', () {
      expect(isValidAppPreviewTag('preview-abc1234'), isTrue);
      expect(isValidAppPreviewTag('preview-0123456'), isTrue);
      expect(isValidAppPreviewTag('preview-2594e5c'), isTrue);
      for (final bad in <String>[
        'preview-ABC1234',
        'preview-abc123',
        'preview-abc12345',
        'preview-xyz1234',
        'preview-',
        'preview-abc1234+1',
        'preview- abc1234',
        'v1.0.1+2',
        'nightly-abc1234',
        '',
      ]) {
        expect(isValidAppPreviewTag(bad), isFalse, reason: bad);
      }
    });
  });
}

final class _FakeHttpClient implements HttpClient {
  _FakeHttpClient(this.onGetUrl);

  final Future<HttpClientRequest> Function(Uri uri) onGetUrl;

  @override
  Duration? connectionTimeout;

  @override
  bool autoUncompress = true;

  final List<bool> closeForce = <bool>[];

  @override
  Future<HttpClientRequest> getUrl(Uri url) => onGetUrl(url);

  @override
  void close({bool force = false}) {
    closeForce.add(force);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FakeHttpClientRequest implements HttpClientRequest {
  _FakeHttpClientRequest(this.uri, this._response);

  @override
  final Uri uri;

  final HttpClientResponse _response;

  @override
  bool followRedirects = true;

  @override
  int maxRedirects = 5;

  @override
  bool persistentConnection = true;

  @override
  final HttpHeaders headers = _FakeHttpHeaders();

  @override
  Future<HttpClientResponse> close() async => _response;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FakeHttpHeaders implements HttpHeaders {
  final Map<String, Object> values = <String, Object>{};

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    values[name.toLowerCase()] = value;
  }

  @override
  String? value(String name) {
    final value = values[name.toLowerCase()];
    return value is String ? value : null;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FakeHttpClientResponse extends Stream<List<int>>
    implements HttpClientResponse {
  _FakeHttpClientResponse({
    required this.statusCode,
    required this.contentLength,
    required this.body,
    Map<String, String> headers = const <String, String>{},
    bool redirect = false,
  }) : _headers = _FakeHttpHeaders() {
    headers.forEach((name, value) => _headers.set(name, value));
    _isRedirect = redirect;
  }

  @override
  final int statusCode;

  @override
  final int contentLength;

  @override
  bool get isRedirect => _isRedirect;

  bool _isRedirect = false;

  final _FakeHttpHeaders _headers;

  @override
  HttpHeaders get headers => _headers;

  final List<int> body;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => Stream<List<int>>.fromIterable(
    body.isEmpty ? const <List<int>>[] : <List<int>>[body],
  ).listen(onData, onError: onError, onDone: onDone, cancelOnError: cancelOnError);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
