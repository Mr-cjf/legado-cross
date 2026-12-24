import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/agent_host/agent_host_errors.dart';
import 'package:legado_cross/services/agent_host/android_npm_archive.dart';

const String _scopedPackage = '@deepseek-ai/dsh';
const String _scopedVersion = '0.3.0-rc.3';
const String _scopedUrl =
    'https://registry.npmjs.org/@deepseek-ai/dsh/-/dsh-0.3.0-rc.3.tgz';

Uri _scopedUri() => Uri.parse(_scopedUrl);

void main() {
  late Directory tempDir;
  late Directory destination;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('android_npm_archive_test_');
    destination = Directory('${tempDir.path}${Platform.pathSeparator}dest');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  List<FileSystemEntity> leftovers() => tempDir
      .listSync()
      .where((entity) => entity.path != destination.path)
      .toList(growable: false);

  Future<void> expectFailure(
    Future<void> Function() action, {
    required AgentHostErrorCode code,
    String? messageContains,
  }) async {
    try {
      await action();
    } on AgentHostException catch (error) {
      expect(error.code, code, reason: 'unexpected error: ${error.message}');
      if (messageContains != null) {
        expect(
          error.message.toLowerCase(),
          contains(messageContains.toLowerCase()),
        );
      }
      return;
    }
    fail('expected AgentHostException(${code.name}) but install succeeded');
  }

  group('成功安装', () {
    test('scoped 官方包：去掉 package/ 前缀、保留原始文件、回调进度', () async {
      final tgz = _validTgz();
      final server = _FakeServer((_) async => _FakeHttpClientResponse.ok(tgz));
      final progress = <(int, int?)>[];
      final archive = server.archive();

      await archive.install(
        packageName: _scopedPackage,
        version: _scopedVersion,
        uri: _scopedUri(),
        integrity: _sriFor(tgz),
        destination: destination,
        onProgress: (received, total) => progress.add((received, total)),
      );

      expect(server.requests, <Uri>[_scopedUri()]);
      expect(server.clients.single.closed, isTrue);
      expect(server.lastFollowRedirects, isFalse);
      expect(server.lastAcceptEncoding, 'identity');

      expect(await destination.exists(), isTrue);
      expect(await Directory('${destination.path}/package').exists(), isFalse);
      final packageJson = jsonDecode(
        await File('${destination.path}/package.json').readAsString(),
      ) as Map<String, dynamic>;
      expect(packageJson['name'], _scopedPackage);
      expect(packageJson['version'], _scopedVersion);
      expect(
        await File('${destination.path}/LICENSE').readAsString(),
        'MIT License\n',
      );
      expect(
        await File('${destination.path}/lib/index.js').readAsString(),
        'export const ok = true;\n',
      );
      expect(leftovers(), isEmpty);

      expect(progress, isNotEmpty);
      expect(progress.first, (0, tgz.length));
      expect(progress.last, (tgz.length, tgz.length));
      for (var i = 1; i < progress.length; i++) {
        expect(progress[i].$1, greaterThanOrEqualTo(progress[i - 1].$1));
      }
    });

    test('普通（非 scoped）官方包 URL 也可安装', () async {
      final tgz = _validTgz(name: 'lodash', version: '4.17.21');
      final server = _FakeServer((_) async => _FakeHttpClientResponse.ok(tgz));
      final archive = server.archive();
      final uri = Uri.parse('https://registry.npmjs.org/lodash/-/lodash-4.17.21.tgz');

      await archive.install(
        packageName: 'lodash',
        version: '4.17.21',
        uri: uri,
        integrity: _sriFor(tgz),
        destination: destination,
      );

      expect(server.requests, <Uri>[uri]);
      final packageJson = jsonDecode(
        await File('${destination.path}/package.json').readAsString(),
      ) as Map<String, dynamic>;
      expect(packageJson['name'], 'lodash');
      expect(packageJson['version'], '4.17.21');
    });

    test('SRI 含多个 sha512 时任一匹配即通过', () async {
      final tgz = _validTgz();
      final wrong = 'sha512-${base64.encode(List<int>.filled(64, 0))}';
      final server = _FakeServer((_) async => _FakeHttpClientResponse.ok(tgz));
      final archive = server.archive();

      await archive.install(
        packageName: _scopedPackage,
        version: _scopedVersion,
        uri: _scopedUri(),
        integrity: '$wrong ${_sriFor(tgz)}',
        destination: destination,
      );

      expect(await destination.exists(), isTrue);
    });

    test('PAX 长文件名、GNU 长文件名与 ustar prefix 均可解包', () async {
      final longPax = 'package/lib/${'p' * 120}.js';
      final longGnu = 'package/lib/${'g' * 120}.js';
      final tgz = _validTgz(
        extra: <_TarSpec>[
          _TarSpec(
            name: longPax,
            content: utf8.encode('pax'),
            paxRecords: <String, String>{'path': longPax},
          ),
          _TarSpec(
            name: longGnu,
            content: utf8.encode('gnu'),
            gnuLongName: true,
          ),
          _TarSpec(
            name: 'file.js',
            prefix: 'package/lib/prefix',
            content: utf8.encode('prefix'),
          ),
        ],
      );
      final server = _FakeServer((_) async => _FakeHttpClientResponse.ok(tgz));
      final archive = server.archive();

      await archive.install(
        packageName: _scopedPackage,
        version: _scopedVersion,
        uri: _scopedUri(),
        integrity: _sriFor(tgz),
        destination: destination,
      );

      final paxRelative = longPax.substring('package/'.length);
      final gnuRelative = longGnu.substring('package/'.length);
      expect(await File('${destination.path}/$paxRelative').readAsString(), 'pax');
      expect(await File('${destination.path}/$gnuRelative').readAsString(), 'gnu');
      expect(
        await File('${destination.path}/lib/prefix/file.js').readAsString(),
        'prefix',
      );
    });

    test('显式目录条目与隐式父目录可正常解包', () async {
      final tgz = _validTgz(
        extra: <_TarSpec>[
          _TarSpec(name: 'package/assets/', typeFlag: 0x35),
          _TarSpec(name: 'package/assets/logo.txt', content: utf8.encode('logo')),
        ],
      );
      final server = _FakeServer((_) async => _FakeHttpClientResponse.ok(tgz));
      final archive = server.archive();

      await archive.install(
        packageName: _scopedPackage,
        version: _scopedVersion,
        uri: _scopedUri(),
        integrity: _sriFor(tgz),
        destination: destination,
      );

      expect(
        await File('${destination.path}/assets/logo.txt').readAsString(),
        'logo',
      );
    });

    test('Content-Length 未知（-1）时按流式读取并完成', () async {
      final tgz = _validTgz();
      final server = _FakeServer(
        (_) async => _FakeHttpClientResponse.ok(tgz, declaredLength: -1),
      );
      final archive = server.archive();
      final progress = <(int, int?)>[];

      await archive.install(
        packageName: _scopedPackage,
        version: _scopedVersion,
        uri: _scopedUri(),
        integrity: _sriFor(tgz),
        destination: destination,
        onProgress: (received, total) => progress.add((received, total)),
      );

      expect(await destination.exists(), isTrue);
      expect(progress.first.$2, isNull);
      expect(progress.last.$1, tgz.length);
      expect(progress.last.$2, isNull);
    });

    test('请求保持持久连接、不发送 Connection: close，结束时强制关闭 client', () async {
      final tgz = _validTgz();
      final server = _FakeServer((_) async => _FakeHttpClientResponse.ok(tgz));
      final archive = server.archive();

      await archive.install(
        packageName: _scopedPackage,
        version: _scopedVersion,
        uri: _scopedUri(),
        integrity: _sriFor(tgz),
        destination: destination,
      );

      expect(server.lastPersistentConnection, isTrue);
      expect(server.lastHeaders?.containsKey('connection'), isFalse);
      expect(server.clients.single.closed, isTrue);
      expect(server.clients.single.closedForce, isTrue);
    });
  });

  group('参数与官方 URL 校验', () {
    test('非法包名抛 invalidArgument 且不发请求、不落盘', () async {
      final tgz = _validTgz();
      final server = _FakeServer((_) async => _FakeHttpClientResponse.ok(tgz));
      final archive = server.archive();
      final badNames = <String>[
        '',
        'DeepSeek',
        '@deepseek-ai',
        '@deepseek-ai/',
        '/dsh',
        '@/dsh',
        '@deepseek-ai/dsh/extra',
        '../dsh',
        '@deepseek-ai/d..sh',
        '@deepseek-ai/dsh\n',
        'dsh ',
        '.hidden',
        '_private',
        '@-scope/pkg',
        'a' * 215,
      ];
      for (final name in badNames) {
        await expectFailure(
          () => archive.install(
            packageName: name,
            version: _scopedVersion,
            uri: _scopedUri(),
            integrity: _sriFor(tgz),
            destination: destination,
          ),
          code: AgentHostErrorCode.invalidArgument,
        );
      }
      expect(server.requests, isEmpty);
      expect(await destination.exists(), isFalse);
      expect(tempDir.listSync(), isEmpty);
    });

    test('非法版本抛 invalidArgument 且不发请求', () async {
      final tgz = _validTgz();
      final server = _FakeServer((_) async => _FakeHttpClientResponse.ok(tgz));
      final archive = server.archive();
      final badVersions = <String>[
        '',
        '1.0',
        'v1.0.0',
        '1.0.0-',
        '1.0.0+',
        '1.0.0-..',
        '1.0.0\n',
        '1.0.0/2',
        ' 1.0.0',
        '01.0.0',
      ];
      for (final version in badVersions) {
        await expectFailure(
          () => archive.install(
            packageName: _scopedPackage,
            version: version,
            uri: _scopedUri(),
            integrity: _sriFor(tgz),
            destination: destination,
          ),
          code: AgentHostErrorCode.invalidArgument,
        );
      }
      expect(server.requests, isEmpty);
      expect(tempDir.listSync(), isEmpty);
    });

    test('非精确官方链接全部拒绝且不发请求', () async {
      final tgz = _validTgz();
      final server = _FakeServer((_) async => _FakeHttpClientResponse.ok(tgz));
      final archive = server.archive();
      final badUrls = <String>[
        'http://registry.npmjs.org/@deepseek-ai/dsh/-/dsh-0.3.0-rc.3.tgz',
        'ftp://registry.npmjs.org/@deepseek-ai/dsh/-/dsh-0.3.0-rc.3.tgz',
        'https://evil.example/@deepseek-ai/dsh/-/dsh-0.3.0-rc.3.tgz',
        'https://registry.npmjs.org.evil.example/@deepseek-ai/dsh/-/dsh-0.3.0-rc.3.tgz',
        'https://user:pass@registry.npmjs.org/@deepseek-ai/dsh/-/dsh-0.3.0-rc.3.tgz',
        'https://registry.npmjs.org:8443/@deepseek-ai/dsh/-/dsh-0.3.0-rc.3.tgz',
        'https://registry.npmjs.org/@deepseek-ai/dsh/-/dsh-0.3.0-rc.3.tgz?foo=bar',
        'https://registry.npmjs.org/@deepseek-ai/dsh/-/dsh-0.3.0-rc.3.tgz#frag',
        'https://registry.npmjs.org/@deepseek-ai/dsh/-/dsh-0.3.0-rc.3.tgz/',
        'https://registry.npmjs.org/@deepseek-ai/dsh/-/@deepseek-ai/dsh-0.3.0-rc.3.tgz',
        'https://registry.npmjs.org/%40deepseek-ai/dsh/-/dsh-0.3.0-rc.3.tgz',
        'https://registry.npmjs.org/@deepseek-ai/dsh/-/dsh-0.3.0-rc.3.TGZ',
        'https://registry.npmjs.org/@deepseek-ai/../dsh/-/dsh-0.3.0-rc.3.tgz',
        'https://registry.npmjs.org/@deepseek-ai/dsh/-/dsh-0.3.0-rc.3.tgz%00',
        'https://registry.npmjs.org/@deepseek-ai/dsh/-/dsh-0.3.0-rc.3.tgz/extra',
        'https://registry.npmjs.org/@deepseek-ai/dsh/-/dsh-0.3.0-rc.3.tgz\\\\x',
      ];
      for (final url in badUrls) {
        final Uri uri;
        try {
          uri = Uri.parse(url);
        } on FormatException {
          continue;
        }
        await expectFailure(
          () => archive.install(
            packageName: _scopedPackage,
            version: _scopedVersion,
            uri: uri,
            integrity: _sriFor(tgz),
            destination: destination,
          ),
          code: AgentHostErrorCode.invalidArgument,
        );
      }
      expect(server.requests, isEmpty);
      expect(tempDir.listSync(), isEmpty);
    });

    test('非法 integrity 抛 invalidArgument 且不发请求', () async {
      final tgz = _validTgz();
      final server = _FakeServer((_) async => _FakeHttpClientResponse.ok(tgz));
      final archive = server.archive();
      final badIntegrities = <String>[
        '',
        'sha1-${base64.encode(List<int>.filled(20, 1))}',
        'sha256-${base64.encode(List<int>.filled(32, 1))}',
        'sha512-',
        'sha512-abc',
        'sha512-${'A' * 84}==',
        'sha512-${base64.encode(List<int>.filled(63, 1))}',
        'sha512-${base64.encode(List<int>.filled(64, 1))} sha1-abc',
        'sha512-${base64.encode(List<int>.filled(64, 1))}!',
      ];
      for (final integrity in badIntegrities) {
        await expectFailure(
          () => archive.install(
            packageName: _scopedPackage,
            version: _scopedVersion,
            uri: _scopedUri(),
            integrity: integrity,
            destination: destination,
          ),
          code: AgentHostErrorCode.invalidArgument,
        );
      }
      expect(server.requests, isEmpty);
      expect(tempDir.listSync(), isEmpty);
    });

    test('destination 已存在（目录/文件）时拒绝且保留原内容', () async {
      final tgz = _validTgz();
      final server = _FakeServer((_) async => _FakeHttpClientResponse.ok(tgz));
      final archive = server.archive();

      await destination.create();
      final keep = File('${destination.path}/keep.txt');
      await keep.writeAsString('keep');

      await expectFailure(
        () => archive.install(
          packageName: _scopedPackage,
          version: _scopedVersion,
          uri: _scopedUri(),
          integrity: _sriFor(tgz),
          destination: destination,
        ),
        code: AgentHostErrorCode.invalidArgument,
      );
      expect(await keep.readAsString(), 'keep');
      expect(server.requests, isEmpty);
      expect(tempDir.listSync().map((e) => e.path), <String>[destination.path]);

      await destination.delete(recursive: true);
      final asFile = File(destination.path);
      await asFile.writeAsString('file');
      await expectFailure(
        () => archive.install(
          packageName: _scopedPackage,
          version: _scopedVersion,
          uri: _scopedUri(),
          integrity: _sriFor(tgz),
          destination: destination,
        ),
        code: AgentHostErrorCode.invalidArgument,
      );
      expect(await asFile.readAsString(), 'file');
      expect(server.requests, isEmpty);
    });

    test('父目录不存在时拒绝且不创建任何内容', () async {
      final tgz = _validTgz();
      final server = _FakeServer((_) async => _FakeHttpClientResponse.ok(tgz));
      final archive = server.archive();
      final missing = Directory(
        '${tempDir.path}${Platform.pathSeparator}missing${Platform.pathSeparator}dest',
      );

      await expectFailure(
        () => archive.install(
          packageName: _scopedPackage,
          version: _scopedVersion,
          uri: _scopedUri(),
          integrity: _sriFor(tgz),
          destination: missing,
        ),
        code: AgentHostErrorCode.invalidArgument,
      );
      expect(await missing.exists(), isFalse);
      expect(tempDir.listSync(), isEmpty);
      expect(server.requests, isEmpty);
    });
  });

  group('完整性校验与下载限制', () {
    test('sha512 不匹配时拒绝并清理本次创建的临时内容', () async {
      final tgz = _validTgz();
      final wrong = 'sha512-${base64.encode(List<int>.filled(64, 7))}';
      final server = _FakeServer((_) async => _FakeHttpClientResponse.ok(tgz));
      final archive = server.archive();

      await expectFailure(
        () => archive.install(
          packageName: _scopedPackage,
          version: _scopedVersion,
          uri: _scopedUri(),
          integrity: wrong,
          destination: destination,
        ),
        code: AgentHostErrorCode.runtimeVerificationFailed,
        messageContains: 'integrity',
      );
      expect(server.requests.length, 1, reason: 'SRI 不匹配不重试');
      expect(await destination.exists(), isFalse);
      expect(tempDir.listSync(), isEmpty);
    });

    test('下载数据超过限制时拒绝（Content-Length 声明与流式两种）', () async {
      final tgz = _validTgz();

      final declaredServer = _FakeServer(
        (_) async => _FakeHttpClientResponse.ok(tgz),
      );
      await expectFailure(
        () => declaredServer.archive(maxDownloadBytes: tgz.length - 1).install(
              packageName: _scopedPackage,
              version: _scopedVersion,
              uri: _scopedUri(),
              integrity: _sriFor(tgz),
              destination: destination,
            ),
        code: AgentHostErrorCode.runtimeDownloadFailed,
        messageContains: 'download limit',
      );
      expect(declaredServer.requests.length, 1, reason: '超限不重试');
      expect(tempDir.listSync(), isEmpty);

      final streamServer = _FakeServer(
        (_) async => _FakeHttpClientResponse.ok(tgz, declaredLength: -1),
      );
      await expectFailure(
        () => streamServer.archive(maxDownloadBytes: tgz.length - 1).install(
              packageName: _scopedPackage,
              version: _scopedVersion,
              uri: _scopedUri(),
              integrity: _sriFor(tgz),
              destination: destination,
            ),
        code: AgentHostErrorCode.runtimeDownloadFailed,
        messageContains: 'download limit',
      );
      expect(streamServer.requests.length, 1, reason: '超限不重试');
      expect(tempDir.listSync(), isEmpty);
    });

    test('非 200 状态（含重定向）拒绝且不跟随', () async {
      for (final status in <int>[301, 302, 404, 500]) {
        final server = _FakeServer(
          (_) async => _FakeHttpClientResponse(
            statusCode: status,
            contentLength: 0,
            body: const Stream<List<int>>.empty(),
          ),
        );
        await expectFailure(
          () => server.archive().install(
                packageName: _scopedPackage,
                version: _scopedVersion,
                uri: _scopedUri(),
                integrity: 'sha512-${base64.encode(List<int>.filled(64, 1))}',
                destination: destination,
              ),
          code: AgentHostErrorCode.runtimeDownloadFailed,
          messageContains: 'HTTP status $status',
        );
        expect(server.requests.length, 1, reason: 'status $status 不重试');
        expect(server.lastFollowRedirects, isFalse);
        expect(tempDir.listSync(), isEmpty);
      }
    });

    test('响应体截断（实际字节少于 Content-Length）拒绝', () async {
      final tgz = _validTgz();
      final server = _FakeServer(
        (_) async => _FakeHttpClientResponse.ok(
          tgz,
          declaredLength: tgz.length + 10,
        ),
      );
      await expectFailure(
        () => server.archive().install(
              packageName: _scopedPackage,
              version: _scopedVersion,
              uri: _scopedUri(),
              integrity: _sriFor(tgz),
              destination: destination,
            ),
        code: AgentHostErrorCode.runtimeDownloadFailed,
        messageContains: 'truncated',
      );
      expect(server.requests.length, 2, reason: '主包截断重试一次后仍失败');
      expect(tempDir.listSync(), isEmpty);
    });

    test('响应流挂起时按总超时拒绝并清理', () async {
      final controller = StreamController<List<int>>();
      addTearDown(controller.close);
      final server = _FakeServer(
        (_) async => _FakeHttpClientResponse(
          statusCode: 200,
          contentLength: -1,
          body: controller.stream,
        ),
      );
      await expectFailure(
        () => server
            .archive(totalTimeout: const Duration(milliseconds: 200))
            .install(
              packageName: _scopedPackage,
              version: _scopedVersion,
              uri: _scopedUri(),
              integrity: 'sha512-${base64.encode(List<int>.filled(64, 1))}',
              destination: destination,
            ),
        code: AgentHostErrorCode.runtimeDownloadFailed,
        messageContains: 'timed out',
      );
      expect(server.requests.length, 1, reason: '总超时不重试');
      expect(server.clients.single.closed, isTrue);
      expect(tempDir.listSync(), isEmpty);
    });

    test('响应头迟迟不返回时按连接超时拒绝并清理', () async {
      final pending = Completer<_FakeHttpClientResponse>();
      final server = _FakeServer((_) => pending.future);
      await expectFailure(
        () => server
            .archive(
              connectTimeout: const Duration(milliseconds: 150),
              totalTimeout: const Duration(seconds: 5),
            )
            .install(
              packageName: _scopedPackage,
              version: _scopedVersion,
              uri: _scopedUri(),
              integrity: 'sha512-${base64.encode(List<int>.filled(64, 1))}',
              destination: destination,
            ),
        code: AgentHostErrorCode.runtimeDownloadFailed,
        messageContains: 'timed out',
      );
      expect(server.requests.length, 1, reason: '连接超时不重试');
      expect(server.clients.single.closed, isTrue);
      expect(tempDir.listSync(), isEmpty);
    });
  });

  group('主包下载有限重试', () {
    test('主包读取中断后重试一次成功，且从头写新文件不续拼', () async {
      final tgz = _validTgz();
      var calls = 0;
      final server = _FakeServer((_) async {
        calls++;
        if (calls == 1) {
          return _FakeHttpClientResponse(
            statusCode: 200,
            contentLength: tgz.length,
            body: _interruptedStream(
              tgz,
              tgz.length ~/ 2,
              HttpException('Connection closed while receiving data'),
            ),
          );
        }
        return _FakeHttpClientResponse.ok(tgz);
      });
      final progress = <(int, int?)>[];

      await server.archive().install(
        packageName: _scopedPackage,
        version: _scopedVersion,
        uri: _scopedUri(),
        integrity: _sriFor(tgz),
        destination: destination,
        onProgress: (received, total) => progress.add((received, total)),
      );

      expect(server.requests, <Uri>[_scopedUri(), _scopedUri()]);
      expect(server.clients.length, 2);
      expect(server.clients.every((client) => client.closed), isTrue);
      expect(await destination.exists(), isTrue);
      final packageJson = jsonDecode(
        await File('${destination.path}/package.json').readAsString(),
      ) as Map<String, dynamic>;
      expect(packageJson['name'], _scopedPackage);
      expect(packageJson['version'], _scopedVersion);
      expect(
        await File('${destination.path}/lib/index.js').readAsString(),
        'export const ok = true;\n',
      );
      expect(leftovers(), isEmpty);
      // 第一次中断前写入了部分数据；第二次从 (0, total) 重新开始并完整到达，
      // 解包成功说明没有把两次数据续拼。
      expect(progress.last, (tgz.length, tgz.length));
      expect(
        progress.where((e) => e.$1 == 0 && e.$2 == tgz.length).length,
        2,
      );
    });

    test('响应体截断（Content-Length 未收满）重试一次后成功', () async {
      final tgz = _validTgz();
      var calls = 0;
      final server = _FakeServer((_) async {
        calls++;
        if (calls == 1) {
          return _FakeHttpClientResponse.ok(
            tgz,
            declaredLength: tgz.length + 10,
          );
        }
        return _FakeHttpClientResponse.ok(tgz);
      });

      await server.archive().install(
        packageName: _scopedPackage,
        version: _scopedVersion,
        uri: _scopedUri(),
        integrity: _sriFor(tgz),
        destination: destination,
      );

      expect(server.requests.length, 2);
      expect(server.clients.length, 2);
      expect(await destination.exists(), isTrue);
      expect(leftovers(), isEmpty);
    });

    test('HTTP 429/503 重试一次后成功', () async {
      final tgz = _validTgz();
      for (final status in <int>[429, 503]) {
        final dest = Directory(
          '${tempDir.path}${Platform.pathSeparator}dest-$status',
        );
        var calls = 0;
        final server = _FakeServer((_) async {
          calls++;
          if (calls == 1) {
            return _FakeHttpClientResponse(
              statusCode: status,
              contentLength: 0,
              body: const Stream<List<int>>.empty(),
            );
          }
          return _FakeHttpClientResponse.ok(tgz);
        });

        await server.archive().install(
          packageName: _scopedPackage,
          version: _scopedVersion,
          uri: _scopedUri(),
          integrity: _sriFor(tgz),
          destination: dest,
        );

        expect(server.requests.length, 2, reason: 'status $status');
        expect(server.clients.length, 2, reason: 'status $status');
        expect(server.clients.every((client) => client.closed), isTrue);
        final packageJson = jsonDecode(
          await File('${dest.path}/package.json').readAsString(),
        ) as Map<String, dynamic>;
        expect(packageJson['name'], _scopedPackage);
        expect(packageJson['version'], _scopedVersion);
        expect(
          tempDir
              .listSync()
              .where((e) => e.path.contains('.android_npm_archive_')),
          isEmpty,
          reason: 'status $status 不应残留 staging/tgz',
        );
      }
    });

    test('HTTP 429/503 连续出现时只重试一次后拒绝', () async {
      for (final status in <int>[429, 503]) {
        final dest = Directory(
          '${tempDir.path}${Platform.pathSeparator}dest-fail-$status',
        );
        final server = _FakeServer(
          (_) async => _FakeHttpClientResponse(
            statusCode: status,
            contentLength: 0,
            body: const Stream<List<int>>.empty(),
          ),
        );

        await expectFailure(
          () => server.archive().install(
            packageName: _scopedPackage,
            version: _scopedVersion,
            uri: _scopedUri(),
            integrity: 'sha512-${base64.encode(List<int>.filled(64, 1))}',
            destination: dest,
          ),
          code: AgentHostErrorCode.runtimeDownloadFailed,
          messageContains: 'HTTP status $status',
        );

        expect(server.requests.length, 2, reason: 'status $status 只重试一次');
        expect(server.clients.length, 2);
        expect(server.clients.every((client) => client.closed), isTrue);
        expect(await dest.exists(), isFalse);
        expect(
          tempDir
              .listSync()
              .where((e) => e.path.contains('.android_npm_archive_')),
          isEmpty,
        );
      }
    });

    test('其他永久 HTTP 状态不重试', () async {
      for (final status in <int>[301, 302, 400, 404, 500]) {
        final dest = Directory(
          '${tempDir.path}${Platform.pathSeparator}dest-perm-$status',
        );
        final server = _FakeServer(
          (_) async => _FakeHttpClientResponse(
            statusCode: status,
            contentLength: 0,
            body: const Stream<List<int>>.empty(),
          ),
        );

        await expectFailure(
          () => server.archive().install(
            packageName: _scopedPackage,
            version: _scopedVersion,
            uri: _scopedUri(),
            integrity: 'sha512-${base64.encode(List<int>.filled(64, 1))}',
            destination: dest,
          ),
          code: AgentHostErrorCode.runtimeDownloadFailed,
          messageContains: 'HTTP status $status',
        );

        expect(server.requests.length, 1, reason: 'status $status 不应重试');
        expect(await dest.exists(), isFalse);
      }
    });

    test('SRI 不匹配不重试，直接拒绝', () async {
      final tgz = _validTgz();
      final tampered = _validTgz(
        extra: const <_TarSpec>[
          _TarSpec(name: 'package/extra.txt', content: <int>[1, 2, 3]),
        ],
      );
      var calls = 0;
      final server = _FakeServer((_) async {
        calls++;
        // 第一次返回完整但内容不同的包；若错误地重试，第二次会返回正确包。
        return _FakeHttpClientResponse.ok(calls == 1 ? tampered : tgz);
      });

      await expectFailure(
        () => server.archive().install(
          packageName: _scopedPackage,
          version: _scopedVersion,
          uri: _scopedUri(),
          integrity: _sriFor(tgz),
          destination: destination,
        ),
        code: AgentHostErrorCode.runtimeVerificationFailed,
        messageContains: 'integrity',
      );

      expect(server.requests.length, 1);
      expect(await destination.exists(), isFalse);
      expect(tempDir.listSync(), isEmpty);
    });

    test('非 @deepseek-ai/dsh 包读取中断不重试', () async {
      final tgz = _validTgz(name: 'lodash', version: '4.17.21');
      var calls = 0;
      final server = _FakeServer((_) async {
        calls++;
        if (calls == 1) {
          return _FakeHttpClientResponse(
            statusCode: 200,
            contentLength: tgz.length,
            body: _interruptedStream(
              tgz,
              tgz.length ~/ 2,
              HttpException('Connection closed while receiving data'),
            ),
          );
        }
        return _FakeHttpClientResponse.ok(tgz);
      });

      await expectFailure(
        () => server.archive().install(
          packageName: 'lodash',
          version: '4.17.21',
          uri: Uri.parse(
            'https://registry.npmjs.org/lodash/-/lodash-4.17.21.tgz',
          ),
          integrity: _sriFor(tgz),
          destination: destination,
        ),
        code: AgentHostErrorCode.runtimeDownloadFailed,
        messageContains: 'Connection closed',
      );

      expect(server.requests.length, 1);
      expect(server.clients.single.closed, isTrue);
      expect(await destination.exists(), isFalse);
      expect(tempDir.listSync(), isEmpty);
    });

    test('重试仍受现有总超时约束', () async {
      final controller = StreamController<List<int>>();
      addTearDown(controller.close);
      var calls = 0;
      final server = _FakeServer((_) async {
        calls++;
        if (calls == 1) {
          return _FakeHttpClientResponse(
            statusCode: 503,
            contentLength: 0,
            body: const Stream<List<int>>.empty(),
          );
        }
        return _FakeHttpClientResponse(
          statusCode: 200,
          contentLength: -1,
          body: controller.stream,
        );
      });

      await expectFailure(
        () => server
            .archive(totalTimeout: const Duration(milliseconds: 250))
            .install(
              packageName: _scopedPackage,
              version: _scopedVersion,
              uri: _scopedUri(),
              integrity: 'sha512-${base64.encode(List<int>.filled(64, 1))}',
              destination: destination,
            ),
        code: AgentHostErrorCode.runtimeDownloadFailed,
        messageContains: 'timed out',
      );

      expect(server.requests.length, 2);
      expect(server.clients.length, 2);
      expect(server.clients.every((client) => client.closed), isTrue);
      expect(tempDir.listSync(), isEmpty);
    });
  });

  group('解包安全：损坏归档与恶意 tar', () {
    Future<void> expectTarRejected(
      List<int> tgz, {
      String? messageContains,
      int? maxUnpackedBytes,
      int? maxFileCount,
      int? maxSingleFileBytes,
    }) async {
      final server = _FakeServer((_) async => _FakeHttpClientResponse.ok(tgz));
      await expectFailure(
        () => server
            .archive(
              maxUnpackedBytes: maxUnpackedBytes ?? 256 * 1024 * 1024,
              maxFileCount: maxFileCount ?? 20000,
              maxSingleFileBytes: maxSingleFileBytes ?? 64 * 1024 * 1024,
            )
            .install(
              packageName: _scopedPackage,
              version: _scopedVersion,
              uri: _scopedUri(),
              integrity: _sriFor(tgz),
              destination: destination,
            ),
        code: AgentHostErrorCode.runtimeVerificationFailed,
        messageContains: messageContains,
      );
      expect(await destination.exists(), isFalse);
      expect(tempDir.listSync(), isEmpty);
    }

    Future<void> expectTarRejectedEntries(
      List<_TarSpec> entries, {
      String? messageContains,
      int? maxUnpackedBytes,
      int? maxFileCount,
      int? maxSingleFileBytes,
    }) =>
        expectTarRejected(
          _gzip(_buildTar(entries)),
          messageContains: messageContains,
          maxUnpackedBytes: maxUnpackedBytes,
          maxFileCount: maxFileCount,
          maxSingleFileBytes: maxSingleFileBytes,
        );

    test('非 gzip 数据与截断 gzip 被拒绝', () async {
      final notGzip = Uint8List.fromList(List<int>.filled(2048, 0x41));
      await expectTarRejected(notGzip, messageContains: 'gzip');
      // 截断 gzip：解码器可能静默结束，由 tar 读取发现截断并拒绝。
      final valid = _validTgz();
      await expectTarRejected(valid.sublist(0, valid.length ~/ 2));
    });

    test('tar header checksum 错误、非 ustar、截断、尾部非零被拒绝', () async {
      await expectTarRejectedEntries(
        <_TarSpec>[
          _TarSpec(
            name: 'package/package.json',
            content: utf8.encode('{"name":"$_scopedPackage","version":"$_scopedVersion"}'),
            corruptChecksum: true,
          ),
        ],
        messageContains: 'checksum',
      );
      await expectTarRejectedEntries(
        <_TarSpec>[
          _TarSpec(
            name: 'package/package.json',
            content: utf8.encode('{"name":"$_scopedPackage","version":"$_scopedVersion"}'),
            magic: 'v7tar',
          ),
        ],
        messageContains: 'ustar',
      );
      final truncated = _gzip(
        _buildTar(<_TarSpec>[
          _TarSpec(
            name: 'package/package.json',
            content: utf8.encode('{"name":"$_scopedPackage","version":"$_scopedVersion"}'),
          ),
        ], terminate: false),
      );
      await expectTarRejected(truncated, messageContains: 'unexpected end');

      final tar = _buildTar(<_TarSpec>[
        _TarSpec(
          name: 'package/package.json',
          content: utf8.encode('{"name":"$_scopedPackage","version":"$_scopedVersion"}'),
        ),
      ]);
      await expectTarRejected(
        _gzip(<int>[...tar, 1, 2, 3]),
        messageContains: 'non-zero',
      );
    });

    test('路径穿越、绝对路径、反斜杠、盘符、控制符、空段、非法段被拒绝', () async {
      final badPaths = <String>[
        'package/../evil.js',
        'package/a/../../evil.js',
        '/etc/evil.js',
        'package\\evil.js',
        'C:/evil.js',
        'package/a\u0001.js',
        'package/a\u007f.js',
        'package//a.js',
        'package/./a.js',
        'package/a/',
        'package/CON',
        'package/nul.txt',
        'package/com1.js',
        'package/a.',
        'package/a ',
        'package/ a.js',
        'package/a:b.js',
        'package/a?b.js',
        'package/a*b.js',
        'other/a.js',
        'package2/a.js',
      ];
      for (final path in badPaths) {
        await expectTarRejectedEntries(
          <_TarSpec>[
            _TarSpec(
              name: 'package/package.json',
              content: utf8.encode('{"name":"$_scopedPackage","version":"$_scopedVersion"}'),
            ),
            _TarSpec(name: path, content: utf8.encode('x')),
          ],
          messageContains: 'entry',
        );
      }
      await expectTarRejectedEntries(
        <_TarSpec>[
          _TarSpec(
            name: 'package/package.json',
            content: utf8.encode('{"name":"$_scopedPackage","version":"$_scopedVersion"}'),
          ),
          _TarSpec(name: 'package', content: utf8.encode('x')),
        ],
        messageContains: 'root',
      );
    });

    test('符号链接、硬链接、设备/FIFO、未知类型被拒绝', () async {
      final badTypes = <int>[0x31, 0x32, 0x33, 0x34, 0x36, 0x37, 0x5a];
      for (final type in badTypes) {
        await expectTarRejectedEntries(
          <_TarSpec>[
            _TarSpec(
              name: 'package/package.json',
              content: utf8.encode('{"name":"$_scopedPackage","version":"$_scopedVersion"}'),
            ),
            _TarSpec(
              name: 'package/link',
              typeFlag: type,
              linkName: '../../etc/passwd',
            ),
          ],
          messageContains: 'tar',
        );
      }
    });

    test('setuid/setgid 模式位被拒绝', () async {
      await expectTarRejectedEntries(
        <_TarSpec>[
          _TarSpec(
            name: 'package/package.json',
            content: utf8.encode('{"name":"$_scopedPackage","version":"$_scopedVersion"}'),
          ),
          _TarSpec(
            name: 'package/run.sh',
            content: utf8.encode('#!/bin/sh\n'),
            mode: 0x9ED,
          ),
        ],
        messageContains: 'setuid',
      );
    });

    test('重复条目、大小写冲突、文件与目录冲突被拒绝', () async {
      final packageJson = _TarSpec(
        name: 'package/package.json',
        content: utf8.encode('{"name":"$_scopedPackage","version":"$_scopedVersion"}'),
      );
      await expectTarRejectedEntries(
        <_TarSpec>[
          packageJson,
          _TarSpec(name: 'package/a.js', content: utf8.encode('1')),
          _TarSpec(name: 'package/a.js', content: utf8.encode('2')),
        ],
        messageContains: 'duplicate',
      );
      await expectTarRejectedEntries(
        <_TarSpec>[
          packageJson,
          _TarSpec(name: 'package/A.js', content: utf8.encode('1')),
          _TarSpec(name: 'package/a.js', content: utf8.encode('2')),
        ],
        messageContains: 'duplicate',
      );
      await expectTarRejectedEntries(
        <_TarSpec>[
          packageJson,
          _TarSpec(name: 'package/a', content: utf8.encode('file')),
          _TarSpec(name: 'package/a/b.js', content: utf8.encode('nested')),
        ],
        messageContains: 'conflicts with a file',
      );
      await expectTarRejectedEntries(
        <_TarSpec>[
          packageJson,
          _TarSpec(name: 'package/a/b.js', content: utf8.encode('nested')),
          _TarSpec(name: 'package/a', content: utf8.encode('file')),
        ],
        messageContains: 'conflicting',
      );
    });

    test('原生制品（.so/.so.1/.node/.dll/.exe 等）被拒绝', () async {
      final nativeNames = <String>[
        'package/build/native.so',
        'package/build/libnative.so.1',
        'package/build/libnative.so.1.2.3',
        'package/build/addon.node',
        'package/build/helper.dll',
        'package/build/tool.exe',
        'package/build/lib.dylib',
        'package/build/lib.a',
        'package/build/lib.lib',
        'package/build/obj.o',
        'package/build/obj.obj',
        'package/build/symbols.pdb',
        'package/build/symbols.sym',
        'package/build/ADDON.NODE',
      ];
      for (final name in nativeNames) {
        await expectTarRejectedEntries(
          <_TarSpec>[
            _TarSpec(
              name: 'package/package.json',
              content: utf8.encode('{"name":"$_scopedPackage","version":"$_scopedVersion"}'),
            ),
            _TarSpec(name: name, content: utf8.encode('binary')),
          ],
          messageContains: 'native',
        );
      }
    });

    test('单文件、总解包体积与文件数限制生效', () async {
      final big = Uint8List(2048);
      await expectTarRejectedEntries(
        <_TarSpec>[
          _TarSpec(
            name: 'package/package.json',
            content: utf8.encode('{"name":"$_scopedPackage","version":"$_scopedVersion"}'),
          ),
          _TarSpec(name: 'package/big.bin', content: big),
        ],
        messageContains: 'single-file',
        maxSingleFileBytes: 1024,
      );
      final chunk = Uint8List(800);
      await expectTarRejectedEntries(
        <_TarSpec>[
          _TarSpec(
            name: 'package/package.json',
            content: utf8.encode('{"name":"$_scopedPackage","version":"$_scopedVersion"}'),
          ),
          _TarSpec(name: 'package/a.bin', content: chunk),
          _TarSpec(name: 'package/b.bin', content: chunk),
        ],
        messageContains: 'unpacked size',
        maxUnpackedBytes: 1024,
      );
      await expectTarRejectedEntries(
        <_TarSpec>[
          _TarSpec(
            name: 'package/package.json',
            content: utf8.encode('{"name":"$_scopedPackage","version":"$_scopedVersion"}'),
          ),
          _TarSpec(name: 'package/a.js', content: utf8.encode('1')),
          _TarSpec(name: 'package/b.js', content: utf8.encode('2')),
          _TarSpec(name: 'package/c.js', content: utf8.encode('3')),
        ],
        messageContains: 'entry count',
        maxFileCount: 3,
      );
    });

    test('gzip 炸弹（超高压缩比）按体积限制拒绝且不写文件', () async {
      // 一个声明 8 MiB 的全零文件，gzip 压缩后很小；解包上限 1 MiB。
      final zeros = Uint8List(8 * 1024 * 1024);
      final tgz = _gzip(
        _buildTar(<_TarSpec>[
          _TarSpec(
            name: 'package/package.json',
            content: utf8.encode('{"name":"$_scopedPackage","version":"$_scopedVersion"}'),
          ),
          _TarSpec(name: 'package/bomb.bin', content: zeros),
        ]),
      );
      expect(tgz.length, lessThan(1024 * 1024));
      await expectTarRejected(
        tgz,
        messageContains: 'single-file',
        maxUnpackedBytes: 1024 * 1024,
        maxSingleFileBytes: 1024 * 1024,
      );
    });

    test('package.json 缺失、非法 JSON、name/version 不匹配被拒绝', () async {
      await expectTarRejectedEntries(
        <_TarSpec>[
          _TarSpec(name: 'package/LICENSE', content: utf8.encode('MIT')),
        ],
        messageContains: 'package.json is missing',
      );
      await expectTarRejectedEntries(
        <_TarSpec>[
          _TarSpec(name: 'package/package.json', content: utf8.encode('{bad json')),
        ],
        messageContains: 'valid JSON',
      );
      await expectTarRejectedEntries(
        <_TarSpec>[
          _TarSpec(
            name: 'package/package.json',
            content: utf8.encode('{"name":"@deepseek-ai/other","version":"$_scopedVersion"}'),
          ),
        ],
        messageContains: 'name does not match',
      );
      await expectTarRejectedEntries(
        <_TarSpec>[
          _TarSpec(
            name: 'package/package.json',
            content: utf8.encode('{"name":"$_scopedPackage","version":"9.9.9"}'),
          ),
        ],
        messageContains: 'version does not match',
      );
      await expectTarRejectedEntries(
        <_TarSpec>[
          _TarSpec(name: 'package/package.json', content: utf8.encode('[1,2,3]')),
        ],
        messageContains: 'JSON object',
      );
    });

    test('PAX 记录损坏、PAX 全局覆盖 path、悬空扩展头被拒绝', () async {
      final goodJson = utf8.encode(
        '{"name":"$_scopedPackage","version":"$_scopedVersion"}',
      );
      final badPax = Uint8List.fromList(utf8.encode('x path=package/a.js\n'));
      final builder = BytesBuilder(copy: false);
      _writeHeader(
        builder,
        name: 'PaxHeaders.0/x',
        typeFlag: 0x78,
        size: badPax.length,
      );
      builder.add(badPax);
      builder.add(Uint8List(_pad(badPax.length)));
      _writeHeader(
        builder,
        name: 'package/package.json',
        typeFlag: 0x30,
        size: goodJson.length,
      );
      builder.add(goodJson);
      builder.add(Uint8List(_pad(goodJson.length)));
      builder.add(Uint8List(1024));
      await expectTarRejected(
        _gzip(builder.takeBytes()),
        messageContains: 'PAX',
      );

      // 全局 PAX（'g'）不得覆盖 path。
      final globalData = _encodePax(<String, String>{'path': 'package/evil.js'});
      final globalBuilder = BytesBuilder(copy: false);
      _writeHeader(
        globalBuilder,
        name: 'PaxHeaders.0/global',
        typeFlag: 0x67,
        size: globalData.length,
      );
      globalBuilder.add(globalData);
      globalBuilder.add(Uint8List(_pad(globalData.length)));
      _writeHeader(
        globalBuilder,
        name: 'package/package.json',
        typeFlag: 0x30,
        size: goodJson.length,
      );
      globalBuilder.add(goodJson);
      globalBuilder.add(Uint8List(_pad(goodJson.length)));
      globalBuilder.add(Uint8List(1024));
      await expectTarRejected(
        _gzip(globalBuilder.takeBytes()),
        messageContains: 'global',
      );

      // 仅 PAX 头后直接结束：悬空扩展头。
      final paxOnly = _encodePax(<String, String>{'path': 'package/package.json'});
      final onlyBuilder = BytesBuilder(copy: false);
      _writeHeader(
        onlyBuilder,
        name: 'PaxHeaders.0/x',
        typeFlag: 0x78,
        size: paxOnly.length,
      );
      onlyBuilder.add(paxOnly);
      onlyBuilder.add(Uint8List(_pad(paxOnly.length)));
      onlyBuilder.add(Uint8List(1024));
      await expectTarRejected(
        _gzip(onlyBuilder.takeBytes()),
        messageContains: 'extended header',
      );
    });
  });
}

// ---------------------------------------------------------------------------
// 测试夹具：tar / gzip / SRI
// ---------------------------------------------------------------------------

String _sriFor(List<int> bytes) =>
    'sha512-${base64.encode(sha512.convert(bytes).bytes)}';

int _pad(int size) => (512 - (size % 512)) % 512;

List<int> _gzip(List<int> tarBytes) =>
    Uint8List.fromList(gzip.encode(tarBytes));

List<int> _validTgz({
  String name = _scopedPackage,
  String version = _scopedVersion,
  List<_TarSpec> extra = const <_TarSpec>[],
}) {
  final packageJson = <String, Object?>{
    'name': name,
    'version': version,
    'main': 'lib/index.js',
    'license': 'MIT',
    'scripts': <String, Object?>{'postinstall': 'echo should-not-run'},
  };
  return _gzip(
    _buildTar(<_TarSpec>[
      _TarSpec(
        name: 'package/package.json',
        content: utf8.encode(jsonEncode(packageJson)),
      ),
      _TarSpec(
        name: 'package/LICENSE',
        content: utf8.encode('MIT License\n'),
      ),
      _TarSpec(
        name: 'package/lib/index.js',
        content: utf8.encode('export const ok = true;\n'),
      ),
      ...extra,
    ]),
  );
}

class _TarSpec {
  const _TarSpec({
    required this.name,
    this.typeFlag = 0x30,
    this.content = const <int>[],
    this.mode = 0x1A4,
    this.linkName = '',
    this.prefix = '',
    this.paxRecords,
    this.gnuLongName = false,
    this.corruptChecksum = false,
    this.magic = 'ustar',
  });

  final String name;
  final int typeFlag;
  final List<int> content;
  final int mode;
  final String linkName;
  final String prefix;
  final Map<String, String>? paxRecords;
  final bool gnuLongName;
  final bool corruptChecksum;
  final String magic;
}

List<int> _encodePax(Map<String, String> records) {
  final builder = BytesBuilder(copy: false);
  records.forEach((key, value) {
    final body = utf8.encode('$key=$value\n');
    var length = body.length + 2;
    while (true) {
      final candidate = '$length '.length + body.length;
      if (candidate == length) break;
      length = candidate;
    }
    builder.add(utf8.encode('$length '));
    builder.add(body);
  });
  return builder.takeBytes();
}

Uint8List _buildTar(List<_TarSpec> entries, {bool terminate = true}) {
  final builder = BytesBuilder(copy: false);
  for (final entry in entries) {
    if (entry.paxRecords != null) {
      final data = _encodePax(entry.paxRecords!);
      _writeHeader(
        builder,
        name: 'PaxHeaders.0/x',
        typeFlag: 0x78,
        size: data.length,
      );
      builder.add(data);
      builder.add(Uint8List(_pad(data.length)));
    }
    if (entry.gnuLongName) {
      final data = <int>[...utf8.encode(entry.name), 0];
      _writeHeader(
        builder,
        name: '././@LongLink',
        typeFlag: 0x4c,
        size: data.length,
      );
      builder.add(data);
      builder.add(Uint8List(_pad(data.length)));
    }
    final hasExtended = entry.paxRecords != null || entry.gnuLongName;
    final headerName = hasExtended ? 'package/placeholder' : entry.name;
    final size = entry.typeFlag == 0x35 ? 0 : entry.content.length;
    _writeHeader(
      builder,
      name: headerName,
      typeFlag: entry.typeFlag,
      size: size,
      mode: entry.mode,
      linkName: entry.linkName,
      prefix: entry.prefix,
      corruptChecksum: entry.corruptChecksum,
      magic: entry.magic,
    );
    if (entry.typeFlag != 0x35 && entry.content.isNotEmpty) {
      builder.add(entry.content);
      builder.add(Uint8List(_pad(entry.content.length)));
    }
  }
  if (terminate) builder.add(Uint8List(1024));
  return builder.takeBytes();
}

void _writeHeader(
  BytesBuilder builder, {
  required String name,
  required int typeFlag,
  required int size,
  int mode = 0x1A4,
  String linkName = '',
  String prefix = '',
  bool corruptChecksum = false,
  String magic = 'ustar',
}) {
  final block = Uint8List(512);
  void putString(int start, int length, String value) {
    final bytes = utf8.encode(value);
    final count = bytes.length < length ? bytes.length : length;
    block.setRange(start, start + count, bytes);
  }

  void putOctal(int start, int length, int value) {
    final text = value.toRadixString(8).padLeft(length - 1, '0');
    putString(start, length - 1, text);
    block[start + length - 1] = 0;
  }

  putString(0, 100, name);
  putOctal(100, 8, mode);
  putOctal(108, 8, 0);
  putOctal(116, 8, 0);
  putOctal(124, 12, size);
  putOctal(136, 12, 0);
  block.fillRange(148, 156, 0x20);
  block[156] = typeFlag;
  putString(157, 100, linkName);
  putString(257, 6, magic);
  block[262] = 0;
  putString(263, 2, '00');
  putOctal(329, 8, 0);
  putOctal(337, 8, 0);
  putString(345, 155, prefix);
  var sum = 0;
  for (final byte in block) {
    sum += byte;
  }
  final checksum = corruptChecksum ? sum + 1 : sum;
  putString(148, 6, checksum.toRadixString(8).padLeft(6, '0'));
  block[154] = 0;
  block[155] = 0x20;
  builder.add(block);
}

// ---------------------------------------------------------------------------
// 测试夹具：fake HttpClient
// ---------------------------------------------------------------------------

typedef _Responder = Future<_FakeHttpClientResponse> Function(Uri uri);

final class _FakeServer {
  _FakeServer(this.responder);

  final _Responder responder;
  final List<Uri> requests = <Uri>[];
  final List<_FakeHttpClient> clients = <_FakeHttpClient>[];
  bool lastFollowRedirects = true;
  String? lastAcceptEncoding;
  bool? lastPersistentConnection;
  Map<String, String>? lastHeaders;

  AndroidNpmArchive archive({
    Duration connectTimeout = const Duration(seconds: 5),
    Duration totalTimeout = const Duration(seconds: 10),
    int maxDownloadBytes = 128 * 1024 * 1024,
    int maxUnpackedBytes = 256 * 1024 * 1024,
    int maxFileCount = 20000,
    int maxSingleFileBytes = 64 * 1024 * 1024,
  }) {
    return AndroidNpmArchive(
      httpClientFactory: () {
        final client = _FakeHttpClient(this);
        clients.add(client);
        return client;
      },
      connectTimeout: connectTimeout,
      totalTimeout: totalTimeout,
      maxDownloadBytes: maxDownloadBytes,
      maxUnpackedBytes: maxUnpackedBytes,
      maxFileCount: maxFileCount,
      maxSingleFileBytes: maxSingleFileBytes,
    );
  }
}

final class _FakeHttpClient implements HttpClient {
  _FakeHttpClient(this._server);

  final _FakeServer _server;
  bool closed = false;
  bool closedForce = false;

  @override
  Duration? connectionTimeout;

  @override
  bool autoUncompress = true;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    _server.requests.add(url);
    return _FakeHttpClientRequest(_server, url);
  }

  @override
  void close({bool force = false}) {
    closed = true;
    closedForce = force;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    throw UnsupportedError('unexpected HttpClient call: ${invocation.memberName}');
  }
}

final class _FakeHttpClientRequest implements HttpClientRequest {
  _FakeHttpClientRequest(this._server, this.uri);

  final _FakeServer _server;

  @override
  final Uri uri;

  final _FakeHttpHeaders _headers = _FakeHttpHeaders();

  @override
  bool followRedirects = true;

  @override
  int maxRedirects = 5;

  @override
  bool persistentConnection = true;

  @override
  HttpHeaders get headers => _headers;

  @override
  Future<HttpClientResponse> close() {
    _server.lastFollowRedirects = followRedirects;
    _server.lastAcceptEncoding = _headers.values['accept-encoding'];
    _server.lastPersistentConnection = persistentConnection;
    _server.lastHeaders = Map<String, String>.of(_headers.values);
    return _server.responder(uri);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    throw UnsupportedError(
      'unexpected HttpClientRequest call: ${invocation.memberName}',
    );
  }
}

final class _FakeHttpHeaders implements HttpHeaders {
  final Map<String, String> values = <String, String>{};

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    values[name.toLowerCase()] = '$value';
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    throw UnsupportedError(
      'unexpected HttpHeaders call: ${invocation.memberName}',
    );
  }
}

final class _FakeHttpClientResponse extends Stream<List<int>>
    implements HttpClientResponse {
  _FakeHttpClientResponse({
    required this.statusCode,
    required this.contentLength,
    required this.body,
  });

  factory _FakeHttpClientResponse.ok(
    List<int> bytes, {
    int? declaredLength,
    int chunkSize = 64 * 1024,
  }) {
    return _FakeHttpClientResponse(
      statusCode: 200,
      contentLength: declaredLength ?? bytes.length,
      body: _chunkStream(bytes, chunkSize),
    );
  }

  @override
  final int statusCode;

  @override
  final int contentLength;

  @override
  List<RedirectInfo> get redirects => const <RedirectInfo>[];

  final Stream<List<int>> body;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return body.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    throw UnsupportedError(
      'unexpected HttpClientResponse call: ${invocation.memberName}',
    );
  }
}

Stream<List<int>> _interruptedStream(
  List<int> bytes,
  int cut,
  Object error,
) async* {
  final end = cut < bytes.length ? cut : bytes.length;
  if (end > 0) yield bytes.sublist(0, end);
  throw error;
}

Stream<List<int>> _chunkStream(List<int> bytes, int chunkSize) {
  if (bytes.isEmpty) return const Stream<List<int>>.empty();
  final chunks = <List<int>>[];
  for (var offset = 0; offset < bytes.length; offset += chunkSize) {
    final end = offset + chunkSize < bytes.length
        ? offset + chunkSize
        : bytes.length;
    chunks.add(bytes.sublist(offset, end));
  }
  return Stream<List<int>>.fromIterable(chunks);
}
