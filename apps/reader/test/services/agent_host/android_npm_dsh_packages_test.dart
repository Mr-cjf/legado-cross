import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/agent_host/agent_host_errors.dart';
import 'package:legado_cross/services/agent_host/agent_host_layout.dart';
import 'package:legado_cross/services/agent_host/agent_runtime.dart';
import 'package:legado_cross/services/agent_host/android_dsh_catalog.dart';
import 'package:legado_cross/services/agent_host/android_dsh_tree.dart';
import 'package:legado_cross/services/agent_host/android_npm_dsh_packages.dart';
import 'package:legado_cross/services/agent_host/runtime_release_catalog.dart';

const String _baselineVersion = '0.3.0-rc.3';
const String _nextVersion = '0.3.0-rc.4';

final String _baselineIntegrity =
    AndroidDshPackage.computeIntegrity(utf8.encode('baseline-tarball'));
final String _nextIntegrity =
    AndroidDshPackage.computeIntegrity(utf8.encode('next-tarball'));

const String _officialUriPrefix = 'https://registry.npmjs.org/@deepseek-ai/dsh/-/';

RuntimeRelease _release(String version, String integrity, {int unpackedBytes = 1024}) =>
    RuntimeRelease.androidNpm(
      version: version,
      integrity: integrity,
      unpackedBytes: unpackedBytes,
    );

AndroidDshPackage _package({
  required String version,
  required String integrity,
  int unpackedSize = 1024,
  Uri? uri,
}) =>
    AndroidDshPackage(
      version: version,
      uri: uri ?? Uri.parse('${_officialUriPrefix}dsh-$version.tgz'),
      integrity: integrity,
      dependencies: const <String, String>{
        '@deepseek-ai/dsh-base': '0.3.0-rc.4',
      },
      optionalDependencies: const <String, String>{},
      bin: const <String, String>{'dsh': 'lib/bin.js'},
      enginesNode: '^24.22.3 || >=26.13.1',
      unpackedSize: unpackedSize,
      fileCount: 10,
      metadata: const <String, Object?>{},
    );

String _local(String path) =>
    path.replaceAll('/', Platform.pathSeparator).replaceAll('\\', Platform.pathSeparator);

String _join(String directory, String relative) {
  final base = directory.replaceAll('\\', '/');
  final trimmed =
      base.length > 1 && base.endsWith('/') ? base.substring(0, base.length - 1) : base;
  return '$trimmed/$relative'.replaceAll('/', Platform.pathSeparator);
}

Future<void> _writeFile(String directory, String relative, String content) async {
  final file = File(_join(directory, relative));
  await file.parent.create(recursive: true);
  await file.writeAsString(content);
}

Matcher _throwsCode(AgentHostErrorCode code) => throwsA(
      isA<AgentHostException>().having((e) => e.code, 'code', code),
    );

final class _FakeLock implements AndroidDshLockView {
  _FakeLock({
    required this.baseline,
    required this.packages,
  });

  @override
  RuntimeRelease baseline;

  @override
  List<dynamic> packages;

  @override
  String lockHash = 'lock-hash-v1';

  @override
  String entry = 'lib/bin.js';

  bool Function(AndroidDshPackage package)? compatible;

  @override
  bool isCompatible(AndroidDshPackage package) =>
      compatible?.call(package) ?? true;

  @override
  void validatePackageJson(Map<String, dynamic> json, RuntimeRelease release) {
    if (json['name'] != '@deepseek-ai/dsh') {
      throw const FormatException('unexpected package name');
    }
    if (json['version'] != release.runtimeVersion) {
      throw const FormatException('unexpected package version');
    }
  }
}

final class _FakeCatalog {
  final List<String> checkCalls = <String>[];
  final List<String> getVersionCalls = <String>[];
  AndroidDshPackage? checkResult;
  Object? checkError;
  AndroidDshPackage? versionResult;
  Object? versionError;

  Future<AndroidDshPackage?> check(String currentVersion) async {
    checkCalls.add(currentVersion);
    final error = checkError;
    if (error != null) throw error;
    return checkResult;
  }

  Future<AndroidDshPackage> getVersion(String version) async {
    getVersionCalls.add(version);
    final error = versionError;
    if (error != null) throw error;
    final result = versionResult;
    if (result == null) {
      throw StateError('versionResult not configured');
    }
    return result;
  }
}

final class _FakeUpgrade {
  final List<Map<String, Object?>> calls = <Map<String, Object?>>[];
  List<dynamic>? result;
  Object? error;

  Future<List<dynamic>> resolve({
    required List<dynamic> packages,
    required String baselineVersion,
    required String version,
    void Function(int completed, int total)? onProgress,
  }) async {
    calls.add(<String, Object?>{
      'packages': List<dynamic>.from(packages),
      'baselineVersion': baselineVersion,
      'version': version,
    });
    final failure = error;
    if (failure != null) throw failure;
    onProgress?.call(1, 2);
    onProgress?.call(2, 2);
    return result ?? packages;
  }
}

final class _FakeDependencies {
  final List<Map<String, Object?>> calls = <Map<String, Object?>>[];
  Object? error;
  Future<void> Function(Directory root)? afterInstall;

  Future<void> install({
    required Directory root,
    required List<dynamic> packages,
    void Function(int completed, int total)? onProgress,
  }) async {
    calls.add(<String, Object?>{
      'root': root.path,
      'packages': List<dynamic>.from(packages),
    });
    final failure = error;
    if (failure != null) throw failure;
    for (var i = 0; i < packages.length; i++) {
      await _writeFile(
        _join(root.path, 'node_modules/dep-$i'),
        'package.json',
        '{"name":"dep-$i"}',
      );
      onProgress?.call(i + 1, packages.length);
    }
    final hook = afterInstall;
    if (hook != null) await hook(root);
  }
}

final class _FakeArchive {
  final List<Map<String, Object?>> calls = <Map<String, Object?>>[];
  Object? error;
  Duration? delay;
  Future<void> Function(Directory destination)? afterInstall;

  Future<void> install({
    required String packageName,
    required String version,
    required Uri uri,
    required String integrity,
    required Directory destination,
    void Function(int received, int? total)? onProgress,
  }) async {
    calls.add(<String, Object?>{
      'packageName': packageName,
      'version': version,
      'uri': uri.toString(),
      'integrity': integrity,
      'destination': destination.path,
    });
    final wait = delay;
    if (wait != null) await Future<void>.delayed(wait);
    final failure = error;
    if (failure != null) throw failure;
    if (await destination.exists()) {
      throw StateError('destination already exists');
    }
    if (!await destination.parent.exists()) {
      throw StateError('destination parent missing');
    }
    await destination.create();
    final root = destination.path;
    await _writeFile(
      root,
      'package.json',
      jsonEncode(<String, Object?>{
        'name': packageName,
        'version': version,
        'license': 'MIT',
        'bin': <String, Object?>{'dsh': 'lib/bin.js'},
      }),
    );
    await _writeFile(root, 'LICENSE', 'MIT License\n');
    await _writeFile(root, 'lib/bin.js', 'console.log("dsh");\n');
    await _writeFile(root, 'lib/profile-boot.js', 'export {};\n');
    onProgress?.call(10, 100);
    onProgress?.call(100, 100);
    final hook = afterInstall;
    if (hook != null) await hook(destination);
  }
}

final class _Fixture {
  _Fixture({
    required this.directory,
    required this.layout,
    required this.packages,
    required this.lock,
    required this.catalog,
    required this.upgrade,
    required this.dependencies,
    required this.archive,
    required this.baseline,
    required this.nextRelease,
  });

  final Directory directory;
  final AgentHostLayout layout;
  final AndroidNpmDshPackages packages;
  final _FakeLock lock;
  final _FakeCatalog catalog;
  final _FakeUpgrade upgrade;
  final _FakeDependencies dependencies;
  final _FakeArchive archive;
  final RuntimeRelease baseline;
  final RuntimeRelease nextRelease;
  final List<AgentRuntimeInstallProgress> progress =
      <AgentRuntimeInstallProgress>[];

  String targetPath(String version) => _local(
        layout.runtimeDirectory('android', 'js', version),
      );

  String runtimesParent(String version) => Directory(targetPath(version)).parent.path;

  List<String> entries(String directoryPath) {
    final dir = Directory(directoryPath);
    if (!dir.existsSync()) return <String>[];
    return dir
        .listSync()
        .map(
          (e) => e.path
              .replaceAll('\\', '/')
              .split('/')
              .where((segment) => segment.isNotEmpty)
              .last,
        )
        .toList()
      ..sort();
  }

  Future<ResolvedRuntime> install(RuntimeRelease release) =>
      packages.install(release, onProgress: progress.add);

  Future<void> dispose() async {
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  }
}

Future<_Fixture> _createFixture({AndroidDshTreeHasher? treeHasher}) async {
  final directory =
      await Directory.systemTemp.createTemp('android_npm_dsh_packages_');
  final layout = AgentHostLayout('${directory.path}/agent_host');
  final baseline = _release(_baselineVersion, _baselineIntegrity);
  final nextRelease = _release(_nextVersion, _nextIntegrity);
  final lock = _FakeLock(
    baseline: baseline,
    packages: <dynamic>['dep-a', 'dep-b'],
  );
  final catalog = _FakeCatalog();
  final upgrade = _FakeUpgrade();
  final dependencies = _FakeDependencies();
  final archive = _FakeArchive();
  final packages = AndroidNpmDshPackages(
    layout: layout,
    lockLoader: () async => lock,
    catalogCheck: catalog.check,
    catalogGetVersion: catalog.getVersion,
    upgradeResolver: upgrade.resolve,
    dependenciesInstaller: dependencies.install,
    archiveInstaller: archive.install,
    treeHasher: treeHasher,
  );
  return _Fixture(
    directory: directory,
    layout: layout,
    packages: packages,
    lock: lock,
    catalog: catalog,
    upgrade: upgrade,
    dependencies: dependencies,
    archive: archive,
    baseline: baseline,
    nextRelease: nextRelease,
  );
}

void main() {
  late _Fixture fixture;

  setUp(() async {
    fixture = await _createFixture();
  });

  tearDown(() async {
    await fixture.dispose();
  });

  group('baseline', () {
    test('返回锁文件基线且不访问 catalog 与安装组件', () async {
      final release = await fixture.packages.baseline();
      expect(release, fixture.baseline);
      expect(release.isAndroidNpm, isTrue);
      expect(fixture.catalog.checkCalls, isEmpty);
      expect(fixture.catalog.getVersionCalls, isEmpty);
      expect(fixture.archive.calls, isEmpty);
      expect(fixture.dependencies.calls, isEmpty);
    });

    test('基线 release 非法时拒绝', () async {
      fixture.lock.baseline = _release('bad-version', _baselineIntegrity);
      await expectLater(
        fixture.packages.baseline(),
        _throwsCode(AgentHostErrorCode.runtimeVerificationFailed),
      );
    });
  });

  group('latest', () {
    test('兼容候选返回 RuntimeRelease.androidNpm 并过滤当前版本', () async {
      fixture.catalog.checkResult = _package(
        version: _nextVersion,
        integrity: _nextIntegrity,
      );
      final release = await fixture.packages.latest(_baselineVersion);
      expect(release, isNotNull);
      expect(release!.runtimeVersion, _nextVersion);
      expect(release.distributionVersion, _nextVersion);
      expect(release.npmIntegrity, _nextIntegrity);
      expect(release.unpackedBytes, 1024);
      expect(release.isAndroidNpm, isTrue);
      expect(release.uri.toString(), '${_officialUriPrefix}dsh-$_nextVersion.tgz');
      expect(fixture.catalog.checkCalls, <String>[_baselineVersion]);
      expect(fixture.catalog.getVersionCalls, isEmpty);
    });

    test('无候选返回 null', () async {
      expect(await fixture.packages.latest(_baselineVersion), isNull);
      expect(fixture.catalog.checkCalls, <String>[_baselineVersion]);
    });

    test('不兼容候选返回 null', () async {
      fixture.catalog.checkResult = _package(
        version: _nextVersion,
        integrity: _nextIntegrity,
      );
      fixture.lock.compatible = (AndroidDshPackage package) => false;
      expect(await fixture.packages.latest(_baselineVersion), isNull);
    });

    test('不高于当前版本的候选返回 null', () async {
      fixture.catalog.checkResult = _package(
        version: _baselineVersion,
        integrity: _baselineIntegrity,
      );
      expect(await fixture.packages.latest(_baselineVersion), isNull);
    });

    test('非法 currentVersion 拒绝且不调用 catalog', () async {
      await expectLater(
        fixture.packages.latest('../0.3.0'),
        _throwsCode(AgentHostErrorCode.invalidArgument),
      );
      expect(fixture.catalog.checkCalls, isEmpty);
    });

    test('候选包完整性值非法时按校验失败拒绝', () async {
      fixture.catalog.checkResult = _package(
        version: _nextVersion,
        integrity: 'not-a-sri',
      );
      await expectLater(
        fixture.packages.latest(_baselineVersion),
        _throwsCode(AgentHostErrorCode.runtimeVerificationFailed),
      );
    });

    test('catalog 抛 FormatException 转为参数错误', () async {
      fixture.catalog.checkError = const FormatException('bad current version');
      await expectLater(
        fixture.packages.latest(_baselineVersion),
        _throwsCode(AgentHostErrorCode.invalidArgument),
      );
    });
  });

  group('install 基线版本', () {
    test('只依赖锁文件完成安装并写入 metadata', () async {
      final runtime = await fixture.install(fixture.baseline);

      expect(fixture.catalog.getVersionCalls, isEmpty);
      expect(fixture.catalog.checkCalls, isEmpty);
      expect(fixture.upgrade.calls, isEmpty);

      final target = fixture.targetPath(_baselineVersion);
      final packageRoot =
          _join(target, 'payload/node_modules/@deepseek-ai/dsh');

      expect(fixture.archive.calls, hasLength(1));
      final archiveCall = fixture.archive.calls.single;
      expect(archiveCall['packageName'], '@deepseek-ai/dsh');
      expect(archiveCall['version'], _baselineVersion);
      expect(archiveCall['uri'], fixture.baseline.uri.toString());
      expect(archiveCall['integrity'], _baselineIntegrity);
      final archiveDestination = archiveCall['destination'] as String;
      expect(
        archiveDestination,
        startsWith(
          '${fixture.runtimesParent(_baselineVersion)}'
          '${Platform.pathSeparator}.dsh-install-$_baselineVersion-',
        ),
      );
      expect(
        archiveDestination,
        endsWith(_local('payload/node_modules/@deepseek-ai/dsh')),
      );
      final stagingPath =
          Directory(archiveDestination).parent.parent.parent.parent.path;

      expect(fixture.dependencies.calls, hasLength(1));
      final dependenciesCall = fixture.dependencies.calls.single;
      expect(dependenciesCall['root'], _join(stagingPath, 'payload'));
      expect(dependenciesCall['packages'], <dynamic>['dep-a', 'dep-b']);

      expect(runtime.platform, 'android');
      expect(runtime.arch, 'js');
      expect(runtime.source, AgentRuntimeSource.downloaded);
      expect(runtime.verification, AgentRuntimeVerification.verified);
      expect(runtime.version, _baselineVersion);
      expect(runtime.distributionVersion, _baselineVersion);
      expect(runtime.executablePath, _join(packageRoot, 'lib/bin.js'));

      final metadataFile = File(_join(target, 'metadata.json'));
      expect(await metadataFile.exists(), isTrue);
      final metadata =
          jsonDecode(await metadataFile.readAsString()) as Map<String, dynamic>;
      expect(metadata['schemaVersion'], 1);
      expect(metadata['lockHash'], fixture.lock.lockHash);
      expect(metadata['release'], fixture.baseline.toJson());
      expect(
        metadata['payloadTreeHash'],
        await androidDshTreeHash(Directory(_join(target, 'payload'))),
      );

      expect(fixture.entries(fixture.runtimesParent(_baselineVersion)),
          <String>[_baselineVersion]);
    });

    test('进度中文可读且依赖进度不冒充字节数', () async {
      await fixture.install(fixture.baseline);

      expect(fixture.progress, isNotEmpty);
      final chinese = RegExp(r'[\u4e00-\u9fff]');
      for (final progress in fixture.progress) {
        final message = progress.message;
        expect(message, isNotNull);
        expect(message!.contains(chinese), isTrue, reason: '非中文进度: $message');
      }

      final downloading = fixture.progress
          .where((p) => p.phase == AgentRuntimeInstallPhase.downloading)
          .toList();
      expect(
        downloading.any((p) => p.receivedBytes == 10 && p.totalBytes == 100),
        isTrue,
      );
      expect(
        downloading.any((p) => p.receivedBytes == 100 && p.totalBytes == 100),
        isTrue,
      );

      final extracting = fixture.progress
          .where((p) => p.phase == AgentRuntimeInstallPhase.extracting)
          .toList();
      expect(extracting.map((p) => p.message), contains('准备依赖 1/2'));
      expect(extracting.map((p) => p.message), contains('准备依赖 2/2'));
      for (final progress in extracting) {
        expect(progress.receivedBytes, isNull);
        expect(progress.totalBytes, isNull);
      }

      final phases = fixture.progress.map((p) => p.phase).toSet();
      expect(phases, contains(AgentRuntimeInstallPhase.downloading));
      expect(phases, contains(AgentRuntimeInstallPhase.extracting));
      expect(phases, contains(AgentRuntimeInstallPhase.verifyingPayload));
      expect(phases, contains(AgentRuntimeInstallPhase.completed));
    });

    test('已安装且校验通过时直接复用，不重新下载', () async {
      final first = await fixture.install(fixture.baseline);
      final progressCount = fixture.progress.length;
      final second = await fixture.install(fixture.baseline);

      expect(second, first);
      expect(fixture.archive.calls, hasLength(1));
      expect(fixture.dependencies.calls, hasLength(1));
      expect(fixture.progress.length, progressCount + 1);
      expect(
        fixture.progress.last.phase,
        AgentRuntimeInstallPhase.completed,
      );
    });

    test('findInstalled 纯离线返回已安装运行时', () async {
      final installed = await fixture.install(fixture.baseline);
      final found = await fixture.packages.findInstalled(fixture.baseline);
      expect(found, installed);
      expect(fixture.catalog.checkCalls, isEmpty);
      expect(fixture.catalog.getVersionCalls, isEmpty);
    });
  });

  group('install 非基线版本', () {
    test('按版本重新比对官方元数据并解析子包', () async {
      fixture.catalog.versionResult = _package(
        version: _nextVersion,
        integrity: _nextIntegrity,
      );
      fixture.upgrade.result = <dynamic>['dep-next'];

      final runtime = await fixture.install(fixture.nextRelease);

      expect(fixture.catalog.getVersionCalls, <String>[_nextVersion]);
      expect(fixture.catalog.checkCalls, isEmpty);
      expect(fixture.upgrade.calls, hasLength(1));
      final upgradeCall = fixture.upgrade.calls.single;
      expect(upgradeCall['packages'], <dynamic>['dep-a', 'dep-b']);
      expect(upgradeCall['baselineVersion'], _baselineVersion);
      expect(upgradeCall['version'], _nextVersion);

      expect(fixture.dependencies.calls, hasLength(1));
      expect(
        fixture.dependencies.calls.single['packages'],
        <dynamic>['dep-next'],
      );
      expect(fixture.archive.calls.single['integrity'], _nextIntegrity);
      expect(runtime.version, _nextVersion);
      expect(runtime.distributionVersion, _nextVersion);
      expect(
        runtime.executablePath,
        _join(
          fixture.targetPath(_nextVersion),
          'payload/node_modules/@deepseek-ai/dsh/lib/bin.js',
        ),
      );

      final metadata = jsonDecode(
        await File(_join(fixture.targetPath(_nextVersion), 'metadata.json'))
            .readAsString(),
      ) as Map<String, dynamic>;
      expect(metadata['release'], fixture.nextRelease.toJson());
    });

    test('完整性值与官方元数据不一致时拒绝且不下载', () async {
      fixture.catalog.versionResult = _package(
        version: _nextVersion,
        integrity: _baselineIntegrity,
      );
      await expectLater(
        fixture.install(fixture.nextRelease),
        _throwsCode(AgentHostErrorCode.runtimeVerificationFailed),
      );
      expect(fixture.archive.calls, isEmpty);
      expect(fixture.upgrade.calls, isEmpty);
      expect(fixture.dependencies.calls, isEmpty);
      expect(Directory(fixture.targetPath(_nextVersion)).existsSync(), isFalse);
      expect(fixture.entries(fixture.runtimesParent(_nextVersion)), isEmpty);
    });

    test('官方元数据来源地址不一致时拒绝', () async {
      fixture.catalog.versionResult = _package(
        version: _nextVersion,
        integrity: _nextIntegrity,
        uri: Uri.parse('https://registry.npmjs.org/@deepseek-ai/dsh/-/dsh-0.3.0-rc.4.tgz?x=1'),
      );
      await expectLater(
        fixture.install(fixture.nextRelease),
        _throwsCode(AgentHostErrorCode.runtimeVerificationFailed),
      );
      expect(fixture.archive.calls, isEmpty);
    });

    test('未知来源包（非官方地址）时拒绝', () async {
      fixture.catalog.versionResult = _package(
        version: _nextVersion,
        integrity: _nextIntegrity,
        uri: Uri.parse('https://evil.example/dsh-0.3.0-rc.4.tgz'),
      );
      await expectLater(
        fixture.install(fixture.nextRelease),
        _throwsCode(AgentHostErrorCode.runtimeVerificationFailed),
      );
      expect(fixture.archive.calls, isEmpty);
    });

    test('与当前锁文件不兼容时拒绝', () async {
      fixture.catalog.versionResult = _package(
        version: _nextVersion,
        integrity: _nextIntegrity,
      );
      fixture.lock.compatible = (AndroidDshPackage package) => false;
      await expectLater(
        fixture.install(fixture.nextRelease),
        _throwsCode(AgentHostErrorCode.runtimeVerificationFailed),
      );
      expect(fixture.archive.calls, isEmpty);
    });

    test('解包大小与官方元数据不一致时拒绝', () async {
      fixture.catalog.versionResult = _package(
        version: _nextVersion,
        integrity: _nextIntegrity,
        unpackedSize: 2048,
      );
      await expectLater(
        fixture.install(fixture.nextRelease),
        _throwsCode(AgentHostErrorCode.runtimeVerificationFailed),
      );
      expect(fixture.archive.calls, isEmpty);
    });

    test('与基线同版本但内容不一致的请求被拒绝且不联网', () async {
      final mismatched = _release(_baselineVersion, _nextIntegrity);
      await expectLater(
        fixture.install(mismatched),
        _throwsCode(AgentHostErrorCode.runtimeVerificationFailed),
      );
      expect(fixture.catalog.getVersionCalls, isEmpty);
      expect(fixture.archive.calls, isEmpty);
    });

    test('非 Android JS release 被拒绝', () async {
      final release = RuntimeRelease(
        runtimeVersion: '0.3.0',
        distributionVersion: '0.3.0',
        platform: 'win',
        arch: 'x64',
        uri: Uri(),
        sizeBytes: 0,
        sha256: '',
      );
      await expectLater(
        fixture.packages.install(release),
        _throwsCode(AgentHostErrorCode.runtimeVerificationFailed),
      );
      await expectLater(
        fixture.packages.findInstalled(release),
        _throwsCode(AgentHostErrorCode.runtimeVerificationFailed),
      );
    });

    test('伪造来源地址的 release 被拒绝', () async {
      final forged = RuntimeRelease(
        runtimeVersion: _nextVersion,
        distributionVersion: _nextVersion,
        platform: 'android',
        arch: 'js',
        uri: Uri.parse('https://evil.example/dsh.tgz'),
        sizeBytes: 0,
        sha256: '',
        unpackedBytes: 1024,
        npmIntegrity: _nextIntegrity,
      );
      await expectLater(
        fixture.install(forged),
        _throwsCode(AgentHostErrorCode.runtimeVerificationFailed),
      );
      expect(fixture.archive.calls, isEmpty);
      expect(fixture.catalog.getVersionCalls, isEmpty);
    });

    test('catalog.getVersion 抛异常时按下载失败透传', () async {
      fixture.catalog.versionError = AgentRuntimeException(
        AgentHostErrorCode.runtimeDownloadFailed,
        'offline',
      );
      await expectLater(
        fixture.install(fixture.nextRelease),
        _throwsCode(AgentHostErrorCode.runtimeDownloadFailed),
      );
      expect(fixture.archive.calls, isEmpty);
    });
  });

  group('findInstalled 离线复查', () {
    test('未安装返回 null 且不调用 catalog', () async {
      expect(await fixture.packages.findInstalled(fixture.baseline), isNull);
      expect(fixture.catalog.checkCalls, isEmpty);
      expect(fixture.catalog.getVersionCalls, isEmpty);
    });

    test('payload 文件被篡改时返回 null', () async {
      await fixture.install(fixture.baseline);
      final binFile = File(_join(
        fixture.targetPath(_baselineVersion),
        'payload/node_modules/@deepseek-ai/dsh/lib/bin.js',
      ));
      await binFile.writeAsString('console.log("tampered");\n');
      expect(await fixture.packages.findInstalled(fixture.baseline), isNull);
      expect(fixture.catalog.checkCalls, isEmpty);
    });

    test('必需文件缺失时返回 null', () async {
      for (final relative in <String>[
        'LICENSE',
        'lib/profile-boot.js',
        'lib/bin.js',
        'package.json',
      ]) {
        final local = await _createFixture();
        try {
          await local.install(local.baseline);
          final file = File(_join(
            local.targetPath(_baselineVersion),
            'payload/node_modules/@deepseek-ai/dsh/$relative',
          ));
          await file.delete();
          expect(
            await local.packages.findInstalled(local.baseline),
            isNull,
            reason: '缺少 $relative 应校验失败',
          );
        } finally {
          await local.dispose();
        }
      }
    });

    test('lockHash 或 metadata release 变化时返回 null', () async {
      await fixture.install(fixture.baseline);
      final metadataFile =
          File(_join(fixture.targetPath(_baselineVersion), 'metadata.json'));
      final original = await metadataFile.readAsString();
      final metadata = jsonDecode(original) as Map<String, dynamic>;

      fixture.lock.lockHash = 'lock-hash-v2';
      expect(await fixture.packages.findInstalled(fixture.baseline), isNull);
      fixture.lock.lockHash = 'lock-hash-v1';

      final changed = Map<String, dynamic>.from(metadata)
        ..['release'] = fixture.nextRelease.toJson();
      await metadataFile.writeAsString(jsonEncode(changed));
      expect(await fixture.packages.findInstalled(fixture.baseline), isNull);
    });

    test('metadata 非法时返回 null', () async {
      await fixture.install(fixture.baseline);
      final metadataFile =
          File(_join(fixture.targetPath(_baselineVersion), 'metadata.json'));
      await metadataFile.writeAsString('not json');
      expect(await fixture.packages.findInstalled(fixture.baseline), isNull);
    });

    test('payload 含链接时返回 null（若平台允许创建链接）', () async {
      await fixture.install(fixture.baseline);
      final payloadPath = _join(fixture.targetPath(_baselineVersion), 'payload');
      final linkPath = _join(payloadPath, 'link-entry');
      try {
        await Link(linkPath).create(_join(payloadPath, 'dummy-target'));
      } on FileSystemException {
        return;
      }
      expect(await fixture.packages.findInstalled(fixture.baseline), isNull);
    });

    test('损坏后重新安装可修复并替换损坏目录', () async {
      final installed = await fixture.install(fixture.baseline);
      final binFile = File(_join(
        fixture.targetPath(_baselineVersion),
        'payload/node_modules/@deepseek-ai/dsh/lib/bin.js',
      ));
      await binFile.writeAsString('broken\n');
      expect(await fixture.packages.findInstalled(fixture.baseline), isNull);

      final repaired = await fixture.install(fixture.baseline);
      expect(repaired, installed);
      expect(fixture.archive.calls, hasLength(2));
      expect(
        await binFile.readAsString(),
        'console.log("dsh");\n',
      );
      expect(
        fixture.entries(fixture.runtimesParent(_baselineVersion)),
        <String>[_baselineVersion],
      );
    });

    test('目标路径被普通文件占用时拒绝替换且保留原文件', () async {
      final target = fixture.targetPath(_baselineVersion);
      await File(target).parent.create(recursive: true);
      await File(target).writeAsString('occupied');
      await expectLater(
        fixture.install(fixture.baseline),
        _throwsCode(AgentHostErrorCode.runtimeInstallFailed),
      );
      expect(await File(target).readAsString(), 'occupied');
      expect(
        fixture.entries(fixture.runtimesParent(_baselineVersion)),
        <String>[_baselineVersion],
      );
    });

    test('目标路径为链接时拒绝替换（若平台允许创建链接）', () async {
      final target = fixture.targetPath(_baselineVersion);
      final outside = _join(fixture.directory.path, 'outside-dir');
      await Directory(outside).create(recursive: true);
      await File(_join(outside, 'keep.txt')).writeAsString('keep');
      await Directory(target).parent.create(recursive: true);
      try {
        await Link(target).create(outside);
      } on FileSystemException {
        return;
      }
      await expectLater(
        fixture.install(fixture.baseline),
        _throwsCode(AgentHostErrorCode.runtimeInstallFailed),
      );
      expect(await File(_join(outside, 'keep.txt')).exists(), isTrue);
      expect(await fixture.packages.findInstalled(fixture.baseline), isNull);
    });
  });

  group('失败回收与隔离', () {
    test('下载异常时回收临时目录且不创建目标', () async {
      fixture.archive.error =
          AgentRuntimeException(AgentHostErrorCode.runtimeDownloadFailed, '网络失败');
      await expectLater(
        fixture.install(fixture.baseline),
        _throwsCode(AgentHostErrorCode.runtimeDownloadFailed),
      );
      expect(
        Directory(fixture.targetPath(_baselineVersion)).existsSync(),
        isFalse,
      );
      final leftovers = fixture
          .entries(fixture.runtimesParent(_baselineVersion))
          .where((name) => name.startsWith('.dsh-'))
          .toList();
      expect(leftovers, isEmpty);
    });

    test('依赖安装异常时回收临时目录', () async {
      fixture.dependencies.error = StateError('依赖安装失败');
      await expectLater(
        fixture.install(fixture.baseline),
        _throwsCode(AgentHostErrorCode.runtimeInstallFailed),
      );
      expect(
        Directory(fixture.targetPath(_baselineVersion)).existsSync(),
        isFalse,
      );
      final leftovers = fixture
          .entries(fixture.runtimesParent(_baselineVersion))
          .where((name) => name.startsWith('.dsh-'))
          .toList();
      expect(leftovers, isEmpty);
    });

    test('payload 指纹校验失败时回收临时目录', () async {
      final failing = await _createFixture(
        treeHasher: (Directory root) async =>
            throw const FormatException('坏指纹'),
      );
      try {
        await expectLater(
          failing.install(failing.baseline),
          _throwsCode(AgentHostErrorCode.runtimeVerificationFailed),
        );
        expect(
          Directory(failing.targetPath(_baselineVersion)).existsSync(),
          isFalse,
        );
        final leftovers = failing
            .entries(failing.runtimesParent(_baselineVersion))
            .where((name) => name.startsWith('.dsh-'))
            .toList();
        expect(leftovers, isEmpty);
      } finally {
        await failing.dispose();
      }
    });

    test('安装新版本不删除其他已安装版本', () async {
      final baselineRuntime = await fixture.install(fixture.baseline);

      fixture.catalog.versionResult = _package(
        version: _nextVersion,
        integrity: _nextIntegrity,
      );
      final nextRuntime = await fixture.install(fixture.nextRelease);

      expect(nextRuntime.version, _nextVersion);
      expect(
        await fixture.packages.findInstalled(fixture.baseline),
        baselineRuntime,
      );
      expect(
        await fixture.packages.findInstalled(fixture.nextRelease),
        nextRuntime,
      );
      expect(
        fixture.entries(fixture.runtimesParent(_baselineVersion)),
        <String>[_baselineVersion, _nextVersion]..sort(),
      );
    });

    test('并发安装同版本串行执行且只下载一次', () async {
      fixture.archive.delay = const Duration(milliseconds: 40);
      final results = await Future.wait(<Future<ResolvedRuntime>>[
        fixture.packages.install(fixture.baseline),
        fixture.packages.install(fixture.baseline),
      ]);
      expect(fixture.archive.calls, hasLength(1));
      expect(fixture.dependencies.calls, hasLength(1));
      expect(results[0], results[1]);
      expect(
        fixture.entries(fixture.runtimesParent(_baselineVersion)),
        <String>[_baselineVersion],
      );
    });

    test('并发安装不同版本互不干扰', () async {
      fixture.catalog.versionResult = _package(
        version: _nextVersion,
        integrity: _nextIntegrity,
      );
      fixture.archive.delay = const Duration(milliseconds: 30);
      final results = await Future.wait(<Future<ResolvedRuntime>>[
        fixture.packages.install(fixture.baseline),
        fixture.packages.install(fixture.nextRelease),
      ]);
      expect(results[0].version, _baselineVersion);
      expect(results[1].version, _nextVersion);
      expect(fixture.archive.calls, hasLength(2));
      expect(
        fixture.entries(fixture.runtimesParent(_baselineVersion)),
        <String>[_baselineVersion, _nextVersion]..sort(),
      );
    });
  });

  group('替换中断与提交后复验失败', () {
    String backupPathOf(_Fixture fixture, String version) => _join(
          fixture.runtimesParent(version),
          '.dsh-old-$version',
        );

    test('替换窗口中断后 findInstalled 按精确备份名恢复旧目录且不下载', () async {
      final installed = await fixture.install(fixture.baseline);
      final target = fixture.targetPath(_baselineVersion);
      final backup = backupPathOf(fixture, _baselineVersion);
      // 模拟崩溃：旧目录已移出为精确备份名，新目录尚未装入。
      await Directory(target).rename(backup);
      expect(Directory(target).existsSync(), isFalse);

      final found = await fixture.packages.findInstalled(fixture.baseline);
      expect(found, installed);
      expect(Directory(target).existsSync(), isTrue);
      expect(Directory(backup).existsSync(), isFalse);
      expect(fixture.archive.calls, hasLength(1));
      expect(fixture.catalog.getVersionCalls, isEmpty);
      expect(
        fixture.entries(fixture.runtimesParent(_baselineVersion)),
        <String>[_baselineVersion],
      );
    });

    test('替换窗口中断后 install 恢复旧目录并直接复用', () async {
      final installed = await fixture.install(fixture.baseline);
      final target = fixture.targetPath(_baselineVersion);
      final backup = backupPathOf(fixture, _baselineVersion);
      await Directory(target).rename(backup);

      final reused = await fixture.install(fixture.baseline);
      expect(reused, installed);
      expect(fixture.archive.calls, hasLength(1));
      expect(fixture.dependencies.calls, hasLength(1));
      expect(Directory(backup).existsSync(), isFalse);
      expect(
        fixture.entries(fixture.runtimesParent(_baselineVersion)),
        <String>[_baselineVersion],
      );
    });

    test('目标有效时清理残留的精确备份名', () async {
      await fixture.install(fixture.baseline);
      final backup = Directory(backupPathOf(fixture, _baselineVersion));
      await backup.create(recursive: true);
      await _writeFile(backup.path, 'stale.txt', 'stale');

      final found = await fixture.packages.findInstalled(fixture.baseline);
      expect(found, isNotNull);
      expect(backup.existsSync(), isFalse);
    });

    test('提交后最终复验失败时回滚到旧目录且不残留失败目标', () async {
      var failTargetVerification = false;
      final guarded = await _createFixture(
        treeHasher: (Directory root) async {
          if (failTargetVerification && !root.path.contains('.dsh-install-')) {
            throw const FormatException('模拟提交后复验失败');
          }
          return androidDshTreeHash(root);
        },
      );
      try {
        await guarded.install(guarded.baseline);
        final target = guarded.targetPath(_baselineVersion);
        final binFile = File(_join(
          target,
          'payload/node_modules/@deepseek-ai/dsh/lib/bin.js',
        ));
        // 让旧目录校验不通过（不可复用但内容可恢复）。
        final marker = File(_join(target, 'old-marker.txt'));
        await marker.writeAsString('old');
        await binFile.writeAsString('damaged\n');
        expect(await guarded.packages.findInstalled(guarded.baseline), isNull);

        failTargetVerification = true;
        await expectLater(
          guarded.install(guarded.baseline),
          _throwsCode(AgentHostErrorCode.runtimeVerificationFailed),
        );

        expect(await marker.readAsString(), 'old');
        expect(await binFile.readAsString(), 'damaged\n');
        expect(
          guarded
              .entries(guarded.runtimesParent(_baselineVersion))
              .where((name) => name.startsWith('.dsh-'))
              .toList(),
          isEmpty,
        );

        // 故障解除后仍可重装并恢复正常。
        failTargetVerification = false;
        final repaired = await guarded.install(guarded.baseline);
        expect(repaired.version, _baselineVersion);
        expect(marker.existsSync(), isFalse);
        expect(await binFile.readAsString(), 'console.log("dsh");\n');
        expect(
          guarded.entries(guarded.runtimesParent(_baselineVersion)),
          <String>[_baselineVersion],
        );
      } finally {
        await guarded.dispose();
      }
    });

    test('精确备份名是链接时不被恢复也不被跟随', () async {
      final target = fixture.targetPath(_baselineVersion);
      final backup = backupPathOf(fixture, _baselineVersion);
      final outside = _join(fixture.directory.path, 'outside-backup');
      await Directory(outside).create(recursive: true);
      await _writeFile(outside, 'payload/keep.txt', 'keep');
      await File(_join(outside, 'metadata.json')).writeAsString('{}');
      await Directory(target).parent.create(recursive: true);
      try {
        await Link(backup).create(outside);
      } on FileSystemException {
        return;
      }

      expect(await fixture.packages.findInstalled(fixture.baseline), isNull);
      expect(await File(_join(outside, 'payload/keep.txt')).exists(), isTrue);
      expect(await Link(backup).exists(), isTrue);
      expect(Directory(target).existsSync(), isFalse);
    });
  });
}
