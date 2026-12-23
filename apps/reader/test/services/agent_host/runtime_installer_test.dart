import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/agent_host/agent_host_errors.dart';
import 'package:legado_cross/services/agent_host/agent_host_layout.dart';
import 'package:legado_cross/services/agent_host/agent_runtime.dart';
import 'package:legado_cross/services/agent_host/runtime_installer_impl.dart';

import 'runtime_test_fixtures.dart';

const String _entryPath = 'runtime/dsh.exe';
const String _companionPath = 'runtime/rg.exe';
const String _dataPath = 'runtime/data.json';
const String _licensePath = 'licenses/LICENSE';
const String _noticesPath = 'licenses/THIRD_PARTY_NOTICES.md';
const String _unlistedPath = 'runtime/unlisted.txt';
const String _artifactUrl = 'https://example.invalid/runtime.whl';

void main() {
  group('HttpAgentRuntimeDownloader', () {
    late Directory tempRoot;

    setUp(() {
      tempRoot = Directory.systemTemp.createTempSync('http-downloader-test-');
    });

    tearDown(() {
      if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
    });

    Matcher throwsRuntimeError(AgentHostErrorCode code) => throwsA(
          isA<AgentRuntimeException>().having(
            (e) => e.runtimeCode,
            'runtimeCode',
            code,
          ),
        );

    HttpAgentRuntimeDownloader newDownloader() => HttpAgentRuntimeDownloader();

    test('成功下载并回报递增进度（>64KiB 触发多次回调）', () async {
      final payload = List<int>.generate(150 * 1024, (i) => i % 251);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        request.response.add(payload);
        await request.response.close();
      }, onError: (_) {});

      final destination = _join(tempRoot.path, 'runtime.whl');
      final progress = <List<int>>[];
      await newDownloader().download(
        Uri.parse('http://127.0.0.1:${server.port}/runtime.whl'),
        destination,
        expectedSizeBytes: payload.length,
        onProgress: (received, total) => progress.add([received, total]),
      );

      expect(File(destination).readAsBytesSync(), payload);
      expect(progress.first, [0, payload.length]);
      expect(progress.last, [payload.length, payload.length]);
      expect(progress.length, greaterThanOrEqualTo(3));
      for (var i = 1; i < progress.length; i++) {
        expect(progress[i][0], greaterThanOrEqualTo(progress[i - 1][0]));
        expect(progress[i][1], payload.length);
      }
    });

    test('重定向（302）被跟随', () async {
      final payload = List<int>.generate(1024, (i) => i % 199);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        if (request.uri.path == '/redirect') {
          request.response.statusCode = HttpStatus.found;
          request.response.headers.set(HttpHeaders.locationHeader, '/file');
        } else {
          request.response.add(payload);
        }
        await request.response.close();
      }, onError: (_) {});

      final destination = _join(tempRoot.path, 'redirected.whl');
      await newDownloader().download(
        Uri.parse('http://127.0.0.1:${server.port}/redirect'),
        destination,
        expectedSizeBytes: payload.length,
      );
      expect(File(destination).readAsBytesSync(), payload);
    });

    test('重定向到非 http(s) 目标被拒绝（不写目标文件）', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        request.response.statusCode = HttpStatus.found;
        request.response.headers.set(HttpHeaders.locationHeader, 'file:///etc/passwd');
        await request.response.close();
      }, onError: (_) {});

      final destination = _join(tempRoot.path, 'scheme.whl');
      await expectLater(
        newDownloader().download(
          Uri.parse('http://127.0.0.1:${server.port}/redirect'),
          destination,
          expectedSizeBytes: 10,
        ),
        throwsRuntimeError(AgentHostErrorCode.runtimeDownloadFailed),
      );
      expect(File(destination).existsSync(), isFalse);
    });

    test('重定向循环超过上限被拒绝', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        request.response.statusCode = HttpStatus.found;
        request.response.headers.set(HttpHeaders.locationHeader, '/loop');
        await request.response.close();
      }, onError: (_) {});

      final destination = _join(tempRoot.path, 'loop.whl');
      await expectLater(
        newDownloader().download(
          Uri.parse('http://127.0.0.1:${server.port}/loop'),
          destination,
          expectedSizeBytes: 10,
        ),
        throwsRuntimeError(AgentHostErrorCode.runtimeDownloadFailed),
      );
      expect(File(destination).existsSync(), isFalse);
    });

    test('HTTP 404 → runtimeDownloadFailed 且不保留目标文件', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        request.response.statusCode = HttpStatus.notFound;
        request.response.write('not found');
        await request.response.close();
      }, onError: (_) {});

      final destination = _join(tempRoot.path, 'missing.whl');
      await expectLater(
        newDownloader().download(
          Uri.parse('http://127.0.0.1:${server.port}/x'),
          destination,
          expectedSizeBytes: 10,
        ),
        throwsRuntimeError(AgentHostErrorCode.runtimeDownloadFailed),
      );
      expect(File(destination).existsSync(), isFalse);
    });

    test('响应超过 expectedSizeBytes → 中止并抛 runtimeDownloadFailed，无残留文件', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        request.response.add(List<int>.filled(4096, 7));
        await request.response.close();
      }, onError: (_) {});

      final destination = _join(tempRoot.path, 'oversize.whl');
      await expectLater(
        newDownloader().download(
          Uri.parse('http://127.0.0.1:${server.port}/big'),
          destination,
          expectedSizeBytes: 1024,
        ),
        throwsRuntimeError(AgentHostErrorCode.runtimeDownloadFailed),
      );
      expect(File(destination).existsSync(), isFalse);
    });

    test('响应短于 expectedSizeBytes → 字节数不符抛 runtimeDownloadFailed，无残留文件', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        request.response.add(List<int>.filled(50, 3));
        await request.response.close();
      }, onError: (_) {});

      final destination = _join(tempRoot.path, 'short.whl');
      await expectLater(
        newDownloader().download(
          Uri.parse('http://127.0.0.1:${server.port}/short'),
          destination,
          expectedSizeBytes: 100,
        ),
        throwsRuntimeError(AgentHostErrorCode.runtimeDownloadFailed),
      );
      expect(File(destination).existsSync(), isFalse);
    });

    test('连接失败 → 包装为 runtimeDownloadFailed', () async {
      final probe = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final closedPort = probe.port;
      await probe.close();

      final destination = _join(tempRoot.path, 'refused.whl');
      await expectLater(
        newDownloader().download(
          Uri.parse('http://127.0.0.1:$closedPort/x'),
          destination,
          expectedSizeBytes: 10,
        ),
        throwsRuntimeError(AgentHostErrorCode.runtimeDownloadFailed),
      );
      expect(File(destination).existsSync(), isFalse);
    });
  });

  group('DefaultAgentRuntimeInstaller', () {
    late Directory tempRoot;
    late _Fixture fixture;
    late String fixtureZipPath;
    late AgentHostLayout layout;
    late _FakeDownloader downloader;
    late AgentRuntimeManifest manifest;

    setUp(() {
      tempRoot = Directory.systemTemp.createTempSync('runtime-installer-test-');
      fixture = _Fixture();
      fixtureZipPath = _join(tempRoot.path, 'fixture.whl');
      File(fixtureZipPath).writeAsBytesSync(fixture.zipBytes);
      layout = AgentHostLayout('${tempRoot.path}/agent_host');
      downloader = _FakeDownloader(fixtureZipPath);
      manifest = _manifest(fixture);
    });

    tearDown(() {
      if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
    });

    String targetDir() =>
        _localize(layout.runtimeDirectory('win', 'x64', '0.3.0-rc.2'));

    String runtimeParentDir() => _join(layout.runtimesDirectory, 'win-x64');

    DefaultAgentRuntimeInstaller newInstaller({
      AgentRuntimeDownloader? withDownloader,
      AgentRuntimeManifest? withManifest,
    }) =>
        DefaultAgentRuntimeInstaller(
          layout: layout,
          manifest: withManifest ?? manifest,
          downloader: withDownloader ?? downloader,
        );

    Matcher throwsRuntimeError(AgentHostErrorCode code) => throwsA(
          isA<AgentRuntimeException>().having(
            (e) => e.runtimeCode,
            'runtimeCode',
            code,
          ),
        );

    test('完整安装：阶段顺序、落位文件、仅提取清单路径、清理临时文件', () async {
      final events = <AgentRuntimeInstallProgress>[];
      final installer = newInstaller();
      await installer.install(manifest, onProgress: events.add);

      final phaseOrder = <AgentRuntimeInstallPhase>[];
      for (final event in events) {
        if (phaseOrder.isEmpty || phaseOrder.last != event.phase) {
          phaseOrder.add(event.phase);
        }
      }
      expect(phaseOrder, [
        AgentRuntimeInstallPhase.downloading,
        AgentRuntimeInstallPhase.verifyingArtifact,
        AgentRuntimeInstallPhase.extracting,
        AgentRuntimeInstallPhase.verifyingPayload,
        AgentRuntimeInstallPhase.completed,
      ]);

      final downloadingEvents = events
          .where((e) => e.phase == AgentRuntimeInstallPhase.downloading)
          .toList();
      expect(downloadingEvents.first.receivedBytes, 0);
      expect(downloadingEvents.first.totalBytes, fixture.zipBytes.length);
      expect(downloadingEvents.last.receivedBytes, fixture.zipBytes.length);
      expect(downloadingEvents.last.fraction, closeTo(1.0, 1e-9));
      expect(events.last.phase, AgentRuntimeInstallPhase.completed);

      final target = targetDir();
      expect(Directory(target).existsSync(), isTrue);
      expect(
        File(_join(target, _entryPath)).readAsBytesSync(),
        fixture.files[_entryPath],
      );
      expect(
        File(_join(target, _companionPath)).readAsBytesSync(),
        fixture.files[_companionPath],
      );
      expect(
        File(_join(target, _dataPath)).readAsBytesSync(),
        fixture.files[_dataPath],
      );
      expect(File(_join(target, _licensePath)).existsSync(), isTrue);
      expect(File(_join(target, _noticesPath)).existsSync(), isTrue);
      // 归档中未列入清单的条目不被提取。
      expect(File(_join(target, _unlistedPath)).existsSync(), isFalse);

      expect(_baseNames(layout.downloadsDirectory), isEmpty);
      expect(_baseNames(runtimeParentDir()), ['0.3.0-rc.2']);
      expect(downloader.downloadCount, 1);
      expect(downloader.lastUri, Uri.parse(_artifactUrl));
      expect(downloader.lastExpectedSizeBytes, fixture.zipBytes.length);
    });

    test('安装后 findInstalled 返回 downloaded/verified 且可执行路径正确', () async {
      final installer = newInstaller();
      await installer.install(manifest);

      final resolved = await installer.findInstalled(manifest);
      final expectedExe = _join(targetDir(), _entryPath);
      expect(
        resolved,
        ResolvedRuntime(
          source: AgentRuntimeSource.downloaded,
          platform: 'win',
          arch: 'x64',
          executablePath: expectedExe,
          version: '0.3.0-rc.2',
          distributionVersion: '0.3.0rc2',
          verification: AgentRuntimeVerification.verified,
        ),
      );
      expect(File(resolved!.executablePath).existsSync(), isTrue);
    });

    test('二次 install 幂等：findInstalled 已通过时不再下载、不回报进度', () async {
      final installer = newInstaller();
      await installer.install(manifest);
      expect(downloader.downloadCount, 1);

      final events = <AgentRuntimeInstallProgress>[];
      await installer.install(manifest, onProgress: events.add);
      expect(downloader.downloadCount, 1);
      expect(events, isEmpty);
    });

    test('findInstalled：目标目录/文件不存在 → null', () async {
      final installer = newInstaller();
      expect(await installer.findInstalled(manifest), isNull);

      // 空目录也不通过。
      Directory(targetDir()).createSync(recursive: true);
      expect(await installer.findInstalled(manifest), isNull);
    });

    test('findInstalled：entry 同长度篡改、companion/payload/许可缺失 → null', () async {
      final installer = newInstaller();
      await installer.install(manifest);
      expect(await installer.findInstalled(manifest), isNotNull);
      final target = targetDir();

      // 1) entry 同长度内容篡改 → sha256 不符
      final entry = File(_join(target, _entryPath));
      final tampered = Uint8List.fromList(entry.readAsBytesSync());
      tampered[0] ^= 0xFF;
      entry.writeAsBytesSync(tampered);
      expect(await installer.findInstalled(manifest), isNull);

      // install 会重新下载并替换无效目标
      await installer.install(manifest);
      expect(await installer.findInstalled(manifest), isNotNull);

      // 2) companion 缺失
      File(_join(target, _companionPath)).deleteSync();
      expect(await installer.findInstalled(manifest), isNull);
      await installer.install(manifest);
      expect(await installer.findInstalled(manifest), isNotNull);

      // 3) payload 缺失
      File(_join(target, _dataPath)).deleteSync();
      expect(await installer.findInstalled(manifest), isNull);
      await installer.install(manifest);
      expect(await installer.findInstalled(manifest), isNotNull);

      // 4) 许可文件缺失
      File(_join(target, _noticesPath)).deleteSync();
      expect(await installer.findInstalled(manifest), isNull);
      expect(downloader.downloadCount, 4);
    });

    test('findInstalled：目标目录出现清单外多余文件 → null（防 DLL side-load）', () async {
      final installer = newInstaller();
      await installer.install(manifest);
      expect(await installer.findInstalled(manifest), isNotNull);
      final target = targetDir();

      final extra = File(_join(target, 'runtime/evil.dll'))..writeAsStringSync('evil');
      expect(await installer.findInstalled(manifest), isNull);
      extra.deleteSync();
      expect(await installer.findInstalled(manifest), isNotNull);

      final nested = File(_join(target, 'nested/deep/extra.txt'))
        ..createSync(recursive: true);
      nested.writeAsStringSync('extra');
      expect(await installer.findInstalled(manifest), isNull);
    });

    test('制品 sha256 不符 → runtimeVerificationFailed，目标与临时文件不残留', () async {
      final badManifest = _manifest(
        fixture,
        artifactSha256: List<String>.filled(64, '0').join(),
      );
      final installer = newInstaller(withManifest: badManifest);
      await expectLater(
        installer.install(badManifest),
        throwsRuntimeError(AgentHostErrorCode.runtimeVerificationFailed),
      );
      expect(Directory(targetDir()).existsSync(), isFalse);
      expect(_baseNames(layout.runtimesDirectory), isEmpty);
      expect(_baseNames(layout.downloadsDirectory), isEmpty);
      expect(await installer.findInstalled(badManifest), isNull);
    });

    test('制品 size 不符（下载内容被截断）→ runtimeVerificationFailed，无残留', () async {
      final truncatedPath = _join(tempRoot.path, 'truncated.whl');
      File(truncatedPath)
          .writeAsBytesSync(fixture.zipBytes.sublist(0, fixture.zipBytes.length - 16));
      final truncatedDownloader = _FakeDownloader(truncatedPath);
      final installer = newInstaller(withDownloader: truncatedDownloader);
      await expectLater(
        installer.install(manifest),
        throwsRuntimeError(AgentHostErrorCode.runtimeVerificationFailed),
      );
      expect(Directory(targetDir()).existsSync(), isFalse);
      expect(_baseNames(layout.runtimesDirectory), isEmpty);
      expect(_baseNames(layout.downloadsDirectory), isEmpty);
    });

    test('zip 缺少 entry 文件 → runtimeVerificationFailed，不落位且无 staging 残留', () async {
      final noEntryFixture = _Fixture(includeEntry: false);
      final noEntryZipPath = _join(tempRoot.path, 'no-entry.whl');
      File(noEntryZipPath).writeAsBytesSync(noEntryFixture.zipBytes);
      final noEntryManifest = _manifest(
        noEntryFixture,
        entryOverride: <String, Object?>{
          'path': 'runtime/missing.exe',
          'sizeBytes': 100,
          'sha256': List<String>.filled(64, 'c').join(),
        },
      );
      final installer = newInstaller(
        withDownloader: _FakeDownloader(noEntryZipPath),
        withManifest: noEntryManifest,
      );
      await expectLater(
        installer.install(noEntryManifest),
        throwsRuntimeError(AgentHostErrorCode.runtimeVerificationFailed),
      );
      expect(Directory(targetDir()).existsSync(), isFalse);
      expect(_baseNames(runtimeParentDir()), isEmpty);
      expect(_baseNames(layout.downloadsDirectory), isEmpty);
    });

    test('归档含目录穿越条目 → runtimeVerificationFailed 且不写出目标外文件', () async {
      final traversalFixture = _Fixture(includeTraversal: true);
      final traversalZipPath = _join(tempRoot.path, 'traversal.whl');
      File(traversalZipPath).writeAsBytesSync(traversalFixture.zipBytes);
      final traversalManifest = _manifest(traversalFixture);
      final installer = newInstaller(
        withDownloader: _FakeDownloader(traversalZipPath),
        withManifest: traversalManifest,
      );
      await expectLater(
        installer.install(traversalManifest),
        throwsRuntimeError(AgentHostErrorCode.runtimeVerificationFailed),
      );
      expect(Directory(targetDir()).existsSync(), isFalse);
      // 穿越条目没有任何落盘（含 runtimeParentDir 与 tempRoot）。
      expect(
        File(_join(runtimeParentDir(), 'evil.txt')).existsSync(),
        isFalse,
      );
      expect(File(_join(tempRoot.path, 'evil.txt')).existsSync(), isFalse);
      expect(_baseNames(runtimeParentDir()), isEmpty);
      expect(_baseNames(layout.downloadsDirectory), isEmpty);
    });

    test('旧目录替换：安装成功后旧内容消失且无 .old/.staging 残留', () async {
      final target = targetDir();
      Directory(_join(target, 'old-stuff')).createSync(recursive: true);
      File(_join(target, 'old-marker.txt')).writeAsStringSync('stale');

      final installer = newInstaller();
      expect(await installer.findInstalled(manifest), isNull);
      await installer.install(manifest);

      expect(File(_join(target, 'old-marker.txt')).existsSync(), isFalse);
      expect(Directory(_join(target, 'old-stuff')).existsSync(), isFalse);
      expect(File(_join(target, _entryPath)).existsSync(), isTrue);
      expect(_baseNames(runtimeParentDir()), ['0.3.0-rc.2']);
      expect(await installer.findInstalled(manifest), isNotNull);
    });

    test('下载失败保留既有（无效）目标目录，清理 .part 且不创建 staging', () async {
      final target = targetDir();
      Directory(target).createSync(recursive: true);
      File(_join(target, 'keep-me.txt')).writeAsStringSync('old');

      downloader.failWith = AgentRuntimeException(
        AgentHostErrorCode.runtimeDownloadFailed,
        'simulated download failure',
      );
      final installer = newInstaller();
      await expectLater(
        installer.install(manifest),
        throwsRuntimeError(AgentHostErrorCode.runtimeDownloadFailed),
      );
      expect(File(_join(target, 'keep-me.txt')).readAsStringSync(), 'old');
      expect(_baseNames(runtimeParentDir()), ['0.3.0-rc.2']);
      expect(_baseNames(layout.downloadsDirectory), isEmpty);
    });

    test('非 AgentRuntimeException 下载错误包装为 runtimeDownloadFailed，失败后可重试成功', () async {
      downloader.failWith = StateError('network blip');
      final installer = newInstaller();
      await expectLater(
        installer.install(manifest),
        throwsRuntimeError(AgentHostErrorCode.runtimeDownloadFailed),
      );
      expect(Directory(targetDir()).existsSync(), isFalse);
      expect(_baseNames(layout.downloadsDirectory), isEmpty);

      downloader.failWith = null;
      await installer.install(manifest);
      expect(await installer.findInstalled(manifest), isNotNull);
      expect(downloader.downloadCount, 2);
    });

    test('并发 install 复用同一 future，只下载一次', () async {
      downloader.gate = Completer<void>();
      final installer = newInstaller();
      final first = installer.install(manifest);
      final second = installer.install(manifest);
      expect(identical(first, second), isTrue);

      downloader.gate!.complete();
      await Future.wait([first, second]);

      expect(downloader.downloadCount, 1);
      expect(await installer.findInstalled(manifest), isNotNull);
    });
  });
}

final class _Fixture {
  _Fixture({bool includeEntry = true, bool includeTraversal = false}) {
    files = <String, List<int>>{
      if (includeEntry)
        _entryPath: List<int>.generate(2048, (i) => (i * 13) % 251),
      _companionPath: List<int>.generate(512, (i) => (i * 7) % 253),
      _dataPath: utf8.encode('{"ok":true}'),
      _licensePath: utf8.encode('MIT License\n'),
      _noticesPath: utf8.encode('Third party notices\n'),
      _unlistedPath: utf8.encode('should not be extracted'),
    };
    zipBytes = buildTestZip(<TestZipEntry>[
      for (final entry in files.entries) TestZipEntry(entry.key, entry.value),
      if (includeTraversal)
        TestZipEntry('../evil.txt', utf8.encode('evil')),
    ]);
  }

  late final Map<String, List<int>> files;
  late final Uint8List zipBytes;
}

AgentRuntimeManifest _manifest(
  _Fixture fixture, {
  String platform = 'win',
  String arch = 'x64',
  String runtimeVersion = '0.3.0-rc.2',
  String distributionVersion = '0.3.0rc2',
  int? artifactSizeBytes,
  String? artifactSha256,
  Map<String, Object?>? entryOverride,
}) {
  final zip = fixture.zipBytes;
  int sizeOf(String path) => fixture.files[path]!.length;
  String shaOf(String path) => sha256.convert(fixture.files[path]!).toString();
  final entryMap = entryOverride ??
      <String, Object?>{
        'path': _entryPath,
        'sizeBytes': sizeOf(_entryPath),
        'sha256': shaOf(_entryPath),
      };
  return AgentRuntimeManifest.fromJson(<String, Object?>{
    'schemaVersion': 1,
    'distributionVersion': distributionVersion,
    'runtimeVersion': runtimeVersion,
    'platform': platform,
    'arch': arch,
    'artifact': <String, Object?>{
      'kind': 'wheel',
      'packageName': 'deepseek-harness-runtime-bin',
      'version': '0.3.0rc2',
      'fileName': 'fixture-runtime.whl',
      'url': _artifactUrl,
      'sizeBytes': artifactSizeBytes ?? zip.length,
      'sha256': artifactSha256 ?? sha256.convert(zip).toString(),
    },
    'entry': entryMap,
    'companions': <Object?>[
      <String, Object?>{
        'path': _companionPath,
        'sizeBytes': sizeOf(_companionPath),
        'sha256': shaOf(_companionPath),
      },
    ],
    'payload': <Object?>[
      <String, Object?>{
        'path': _dataPath,
        'sizeBytes': sizeOf(_dataPath),
        'sha256': shaOf(_dataPath),
      },
      // sha256/size 为空的 payload 条目只校验存在性。
      <String, Object?>{'path': _licensePath},
    ],
    'unpacked': <String, Object?>{
      'totalBytes':
          fixture.files.values.fold<int>(0, (sum, data) => sum + data.length),
      'fileCount': fixture.files.length,
    },
    'licenses': <String, Object?>{
      'expression': 'MIT',
      'licensePath': _licensePath,
      'thirdPartyNoticesPath': _noticesPath,
    },
    'source': <String, Object?>{
      'registry': 'pypi',
      'indexUrl': 'https://pypi.org/pypi/deepseek-harness-runtime-bin/json',
    },
  });
}

final class _FakeDownloader implements AgentRuntimeDownloader {
  _FakeDownloader(this.sourcePath);

  String sourcePath;
  Object? failWith;
  Completer<void>? gate;
  int downloadCount = 0;
  int? lastExpectedSizeBytes;
  Uri? lastUri;

  @override
  Future<void> download(
    Uri uri,
    String destinationFilePath, {
    required int expectedSizeBytes,
    void Function(int received, int totalBytes)? onProgress,
  }) async {
    downloadCount++;
    lastUri = uri;
    lastExpectedSizeBytes = expectedSizeBytes;
    final pending = gate;
    if (pending != null) await pending.future;
    final failure = failWith;
    if (failure != null) throw failure;
    final bytes = File(sourcePath).readAsBytesSync();
    onProgress?.call(0, expectedSizeBytes);
    onProgress?.call(bytes.length ~/ 2, expectedSizeBytes);
    onProgress?.call(bytes.length, expectedSizeBytes);
    File(destinationFilePath).writeAsBytesSync(bytes);
  }
}

String _join(String base, String relative) =>
    '$base${Platform.pathSeparator}'
    '${relative.replaceAll('/', Platform.pathSeparator)}';

String _localize(String slashPath) =>
    slashPath.replaceAll('/', Platform.pathSeparator);

List<String> _baseNames(String directory) {
  final dir = Directory(_localize(directory));
  if (!dir.existsSync()) return <String>[];
  return dir
      .listSync()
      .map((entity) => entity.path.split(Platform.pathSeparator).last)
      .toList()
    ..sort();
}
