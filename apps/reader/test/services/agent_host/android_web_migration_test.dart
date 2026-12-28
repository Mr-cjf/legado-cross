import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/agent_host/agent_host_errors.dart';
import 'package:legado_cross/services/agent_host/agent_host_layout.dart';
import 'package:legado_cross/services/agent_host/android_dsh_catalog.dart';
import 'package:legado_cross/services/agent_host/android_npm_dsh_packages.dart';
import 'package:legado_cross/services/agent_host/runtime_release_catalog.dart';

const String _version = '0.3.0-rc.3';
const String _officialUriPrefix =
    'https://registry.npmjs.org/@deepseek-ai/dsh/-/';

final String _baselineIntegrity =
    AndroidDshPackage.computeIntegrity(utf8.encode('baseline-tarball'));

RuntimeRelease _baselineRelease() => RuntimeRelease.androidNpm(
      version: _version,
      integrity: _baselineIntegrity,
      unpackedBytes: 1024,
    );

String _local(String path) => path
    .replaceAll('/', Platform.pathSeparator)
    .replaceAll('\\', Platform.pathSeparator);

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

final class _FakeLock implements AndroidDshLockView {
  _FakeLock({
    required this.baseline,
    required this.packages,
    required this.lockHash,
  });

  @override
  RuntimeRelease baseline;

  @override
  List<dynamic> packages;

  @override
  String lockHash;

  @override
  String entry = 'lib/bin.js';

  @override
  bool isCompatible(AndroidDshPackage package) => true;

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

final class _FakeDependencies {
  final List<Map<String, Object?>> calls = <Map<String, Object?>>[];

  Future<void> install({
    required Directory root,
    required List<dynamic> packages,
    void Function(int completed, int total)? onProgress,
  }) async {
    calls.add(<String, Object?>{
      'root': root.path,
      'packages': List<dynamic>.from(packages),
    });
    for (var i = 0; i < packages.length; i++) {
      await _writeFile(
        _join(root.path, 'node_modules/dep-$i'),
        'package.json',
        '{"name":"dep-$i"}',
      );
      onProgress?.call(i + 1, packages.length);
    }
  }
}

final class _FakeArchive {
  final List<Map<String, Object?>> calls = <Map<String, Object?>>[];
  Object? error;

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
  }
}

Future<List<dynamic>> _resolveUpgrade({
  required List<dynamic> packages,
  required String baselineVersion,
  required String version,
  void Function(int completed, int total)? onProgress,
}) async =>
    packages;

Future<AndroidDshPackage> _unusedGetVersion(String version) async {
  throw StateError('不应访问 catalog');
}

Future<AndroidDshPackage?> _noCatalogUpdate(String currentVersion) async => null;

final class _Fixture {
  _Fixture({
    required this.directory,
    required this.layout,
    required this.packages,
    required this.lock,
    required this.archive,
    required this.dependencies,
    required this.baseline,
  });

  final Directory directory;
  final AgentHostLayout layout;
  final AndroidNpmDshPackages packages;
  final _FakeLock lock;
  final _FakeArchive archive;
  final _FakeDependencies dependencies;
  final RuntimeRelease baseline;

  String targetPath(String version) =>
      _local(layout.runtimeDirectory('android', 'js', version));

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

  Future<void> dispose() async {
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  }
}

Future<_Fixture> _createFixture() async {
  final directory =
      await Directory.systemTemp.createTemp('android_web_migration_');
  final layout = AgentHostLayout('${directory.path}/agent_host');
  final baseline = _baselineRelease();
  final lock = _FakeLock(
    baseline: baseline,
    packages: <dynamic>[
      <String, Object?>{
        'name': '@deepseek-ai/dsh-base',
        'version': _version,
        'uri': '${_officialUriPrefix}dsh-base-$_version.tgz',
        'integrity': _baselineIntegrity,
      },
    ],
    lockHash: 'lock-hash-old',
  );
  final archive = _FakeArchive();
  final dependencies = _FakeDependencies();
  final packages = AndroidNpmDshPackages(
    layout: layout,
    lockLoader: () async => lock,
    catalogCheck: _noCatalogUpdate,
    catalogGetVersion: _unusedGetVersion,
    upgradeResolver: _resolveUpgrade,
    dependenciesInstaller: dependencies.install,
    archiveInstaller: archive.install,
  );
  return _Fixture(
    directory: directory,
    layout: layout,
    packages: packages,
    lock: lock,
    archive: archive,
    dependencies: dependencies,
    baseline: baseline,
  );
}

Matcher _throwsCode(AgentHostErrorCode code) => throwsA(
      isA<AgentHostException>().having((e) => e.code, 'code', code),
    );

void main() {
  test('同版本旧锁安装不被当作可用，下载失败保留旧库，恢复后自动安全重装', () async {
    final fixture = await _createFixture();
    try {
      final target = fixture.targetPath(_version);
      final metadataFile = File(_join(target, 'metadata.json'));
      final binFile = File(_join(
        target,
        'payload/node_modules/@deepseek-ai/dsh/lib/bin.js',
      ));

      // 1) 旧锁（0.3.0-rc.3，无 Web 包）安装成功且本身是合法安装。
      await fixture.packages.install(fixture.baseline);
      final oldMetadataText = await metadataFile.readAsString();
      final oldMetadata =
          jsonDecode(oldMetadataText) as Map<String, dynamic>;
      final oldBinText = await binFile.readAsString();

      expect(oldMetadata['lockHash'], 'lock-hash-old');
      expect(oldMetadata['release'], fixture.baseline.toJson());
      expect(oldBinText, 'console.log("dsh");\n');
      expect(
        await fixture.packages.findInstalled(fixture.baseline),
        isNotNull,
      );

      // 2) 当前锁仍是同一版本，但内含合法新增的官方 Web 包，导致 lockHash 变化。
      fixture.lock
        ..packages = <dynamic>[
          <String, Object?>{
            'name': '@deepseek-ai/dsh-base',
            'version': _version,
            'uri': '${_officialUriPrefix}dsh-base-$_version.tgz',
            'integrity': _baselineIntegrity,
          },
          <String, Object?>{
            'name': '@deepseek-ai/dsh-web-app',
            'version': _version,
            'uri': '${_officialUriPrefix}dsh-web-app-$_version.tgz',
            'integrity': _baselineIntegrity,
          },
        ]
        ..lockHash = 'lock-hash-web';

      // 旧锁安装不能被视为满足当前锁的可用运行时。
      expect(await fixture.packages.findInstalled(fixture.baseline), isNull);

      // 3) 按当前锁重装时下载失败：旧安装必须完整保留，且不残留临时/备份目录。
      fixture.archive.error = AgentRuntimeException(
        AgentHostErrorCode.runtimeDownloadFailed,
        '网络失败',
      );
      await expectLater(
        fixture.packages.install(fixture.baseline),
        _throwsCode(AgentHostErrorCode.runtimeDownloadFailed),
      );

      expect(await metadataFile.readAsString(), oldMetadataText);
      expect(await binFile.readAsString(), oldBinText);
      expect(
        fixture.entries(Directory(target).parent.path),
        <String>[_version],
      );
      expect(await fixture.packages.findInstalled(fixture.baseline), isNull);

      // 4) 下载恢复后自动安全重装，旧安装被新锁对应的运行时替换。
      fixture.archive.error = null;
      await fixture.packages.install(fixture.baseline);

      final newMetadata =
          jsonDecode(await metadataFile.readAsString()) as Map<String, dynamic>;
      expect(newMetadata['lockHash'], 'lock-hash-web');
      expect(
        await fixture.packages.findInstalled(fixture.baseline),
        isNotNull,
      );
      expect(fixture.archive.calls, hasLength(3));
      expect(fixture.dependencies.calls, hasLength(2));
      expect(
        fixture.entries(Directory(target).parent.path),
        <String>[_version],
      );
    } finally {
      await fixture.dispose();
    }
  });
}
