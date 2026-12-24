import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/app_update/app_update_service.dart';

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
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FakeHttpClientResponse extends Stream<List<int>>
    implements HttpClientResponse {
  _FakeHttpClientResponse({
    required this.statusCode,
    required this.contentLength,
    required this.body,
  });

  @override
  final int statusCode;

  @override
  final int contentLength;

  @override
  bool get isRedirect => false;

  final List<int> body;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => Stream<List<int>>.fromIterable(<List<int>>[body]).listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
