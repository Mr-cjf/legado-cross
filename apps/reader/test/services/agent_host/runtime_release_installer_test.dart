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
import 'package:legado_cross/services/agent_host/runtime_release_catalog.dart';
import 'package:legado_cross/services/agent_host/runtime_release_installer.dart';

import 'runtime_test_fixtures.dart';

const String _entryPath =
    'deepseek_harness_runtime/runtime/deepseek-harness-sdk-runtime-win-x64.exe';
const String _companionPath =
    'deepseek_harness_runtime/runtime/deepseek-harness-sdk-runtime-win-x64-rg.exe';
const String _downloadsPath =
    'deepseek_harness_runtime/runtime/win-x64/downloads.json';
const String _initPath = 'deepseek_harness_runtime/__init__.py';
const String _resourcesPath = 'deepseek_harness_runtime/_resources.py';
const String _runtimeJsonPath =
    'deepseek_harness_runtime/deepseek-harness-runtime.json';
const String _packageName = 'deepseek-harness-runtime-bin';
const String _distName = 'deepseek_harness_runtime_bin';
const String _baselineDistributionVersion = '0.3.0rc2';
const String _baselineRuntimeVersion = '0.3.0-rc.2';

void main() {
  group('RuntimeReleaseInstaller', () {
    late Directory tempRoot;
    late AgentHostLayout layout;
    late _Wheel baselineWheel;
    late AgentRuntimeManifest baseline;
    late _FakeReleaseDownloader downloader;

    setUp(() {
      tempRoot = Directory.systemTemp.createTempSync('runtime-release-test-');
      layout = AgentHostLayout(_join(tempRoot.path, 'agent_host'));
      baselineWheel = _Wheel(
        distributionVersion: _baselineDistributionVersion,
        runtimeVersion: _baselineRuntimeVersion,
        seed: 1,
      );
      baseline = _manifestFor(baselineWheel);
      downloader = _FakeReleaseDownloader();
    });

    tearDown(() {
      if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
    });

    Matcher throwsRuntimeError(AgentHostErrorCode code) => throwsA(
          isA<AgentRuntimeException>().having(
            (error) => error.runtimeCode,
            'runtimeCode',
            code,
          ),
        );

    RuntimeReleaseInstaller newInstaller({
      _FakeReleaseDownloader? withDownloader,
      AgentRuntimeManifest? withBaseline,
      Duration downloadTimeout = const Duration(minutes: 10),
      int? maxUnpackedBytes,
    }) {
      return RuntimeReleaseInstaller(
        layout: layout,
        baseline: withBaseline ?? baseline,
        downloader: withDownloader ?? downloader,
        downloadTimeout: downloadTimeout,
        maxUnpackedBytes: maxUnpackedBytes,
      );
    }

    String oldVersionDirectory() =>
        _localize(layout.runtimeDirectory('win', 'x64', _baselineRuntimeVersion));

    String versionDirectory(String runtimeVersion) =>
        _localize(layout.runtimeDirectory('win', 'x64', runtimeVersion));

    String runtimeParentDirectory() =>
        _join(_localize(layout.runtimesDirectory), 'win-x64');

    void seedOldVersion() {
      final directory = Directory(oldVersionDirectory())
        ..createSync(recursive: true);
      File(_join(directory.path, 'OLD_MARKER.txt')).writeAsStringSync('keep-old');
      File(_join(directory.path, 'old-runtime.exe')).writeAsStringSync('v2');
    }

    void expectOldVersionIntact() {
      final directory = oldVersionDirectory();
      expect(File(_join(directory, 'OLD_MARKER.txt')).readAsStringSync(), 'keep-old');
      expect(File(_join(directory, 'old-runtime.exe')).readAsStringSync(), 'v2');
    }

    void seedWheelDirectory(String target, _Wheel wheel) {
      final directory = Directory(target)..createSync(recursive: true);
      for (final entry in wheel.files.entries) {
        final file = File(_join(directory.path, entry.key));
        file.parent.createSync(recursive: true);
        file.writeAsBytesSync(entry.value);
      }
    }

    Matcher throwsExistingDirectoryError(String runtimeVersion) => throwsA(
          isA<AgentRuntimeException>()
              .having(
                (error) => error.runtimeCode,
                'runtimeCode',
                AgentHostErrorCode.runtimeVerificationFailed,
              )
              .having(
                (error) => error.message,
                'message',
                allOf(
                  contains(runtimeVersion),
                  contains('remove'),
                  contains('retry'),
                ),
              ),
        );

    Future<ResolvedRuntime?> findInstalled(
      AgentRuntimeManifest manifest, {
      _FakeReleaseDownloader? withDownloader,
    }) {
      return DefaultAgentRuntimeInstaller(
        layout: layout,
        manifest: baseline,
        downloader: withDownloader ?? downloader,
      ).findInstalled(manifest);
    }

    test('新版 wheel 安装到独立版本目录并返回可 findInstalled 校验的 manifest', () async {
      final wheel = _Wheel(
        distributionVersion: '0.3.0rc3',
        runtimeVersion: '0.3.0-rc.3',
        seed: 10,
      );
      downloader.addWheel(wheel);
      seedOldVersion();
      final events = <AgentRuntimeInstallProgress>[];
      final installer = newInstaller();

      final manifest = await installer.stage(
        _releaseFor(wheel, runtimeVersion: '0.3.0-rc.3'),
        onProgress: events.add,
      );

      expect(manifest.schemaVersion, 1);
      expect(manifest.runtimeVersion, '0.3.0-rc.3');
      expect(manifest.distributionVersion, '0.3.0rc3');
      expect(manifest.platform, 'win');
      expect(manifest.arch, 'x64');
      expect(manifest.artifact.kind, 'pypi-wheel');
      expect(manifest.artifact.packageName, _packageName);
      expect(manifest.artifact.version, '0.3.0rc3');
      expect(manifest.artifact.fileName, wheel.fileName);
      expect(manifest.artifact.url, wheel.uri.toString());
      expect(manifest.artifact.sizeBytes, wheel.zipBytes.length);
      expect(manifest.artifact.sha256, wheel.sha256Hex);
      expect(manifest.entry.path, _entryPath);
      expect(manifest.entry.sizeBytes, wheel.files[_entryPath]!.length);
      expect(manifest.entry.sha256, _sha256Hex(wheel.files[_entryPath]!));
      expect(manifest.companions, hasLength(1));
      expect(manifest.companions.single.path, _companionPath);
      expect(manifest.companions.single.sha256, _sha256Hex(wheel.files[_companionPath]!));

      final newDistInfo = wheel.distInfo;
      expect(manifest.licenses.expression, 'MIT');
      expect(manifest.licenses.licensePath, '$newDistInfo/licenses/LICENSE');
      expect(
        manifest.licenses.thirdPartyNoticesPath,
        '$newDistInfo/licenses/THIRD_PARTY_NOTICES.md',
      );
      expect(manifest.source.registry, baseline.source.registry);
      expect(manifest.source.indexUrl, baseline.source.indexUrl);
      final payloadPaths = manifest.payload.map((file) => file.path).toSet();
      expect(payloadPaths, wheel.files.keys.toSet());
      expect(payloadPaths, contains('$newDistInfo/METADATA'));
      expect(payloadPaths, isNot(contains('deepseek_harness_runtime/extra.py')));
      for (final file in manifest.payload) {
        expect(file.sizeBytes, wheel.files[file.path]!.length, reason: file.path);
        expect(file.sha256, _sha256Hex(wheel.files[file.path]!), reason: file.path);
      }
      expect(manifest.unpackedFileCount, wheel.files.length);
      expect(
        manifest.unpackedTotalBytes,
        wheel.files.values.fold<int>(0, (sum, data) => sum + data.length),
      );
      expect(AgentRuntimeManifest.fromJson(manifest.toJson()), manifest);

      final target = versionDirectory('0.3.0-rc.3');
      for (final entry in wheel.files.entries) {
        expect(
          File(_join(target, entry.key)).readAsBytesSync(),
          entry.value,
          reason: entry.key,
        );
      }
      // 未列入固定结构的归档条目不被解压。
      expect(File(_join(target, '$newDistInfo/RECORD')).existsSync(), isFalse);
      expect(File(_join(target, '$newDistInfo/WHEEL')).existsSync(), isFalse);
      expect(
        File(_join(target, 'deepseek_harness_runtime/extra.py')).existsSync(),
        isFalse,
      );

      expectOldVersionIntact();
      expect(_baseNames(layout.downloadsDirectory), isEmpty);
      expect(_baseNames(runtimeParentDirectory()), ['0.3.0-rc.2', '0.3.0-rc.3']);
      expect(_baseNames(layout.runtimesDirectory), ['win-x64']);

      final resolved = await findInstalled(manifest);
      expect(
        resolved,
        ResolvedRuntime(
          source: AgentRuntimeSource.downloaded,
          platform: 'win',
          arch: 'x64',
          executablePath: _join(target, _entryPath),
          version: '0.3.0-rc.3',
          distributionVersion: '0.3.0rc3',
          verification: AgentRuntimeVerification.verified,
        ),
      );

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
          .where((event) => event.phase == AgentRuntimeInstallPhase.downloading)
          .toList();
      expect(downloadingEvents.first.receivedBytes, 0);
      expect(downloadingEvents.last.receivedBytes, wheel.zipBytes.length);
      expect(downloadingEvents.last.totalBytes, wheel.zipBytes.length);
      expect(events.last.phase, AgentRuntimeInstallPhase.completed);
      expect(events.last.fraction, closeTo(1.0, 1e-9));

      expect(downloader.downloadCount, 1);
      expect(downloader.uris.single, wheel.uri);
      expect(downloader.expectedSizes.single, wheel.zipBytes.length);
    });

    test('两个不同新版并发 stage 不复用 future，各自生成独立 manifest 与目录', () async {
      final wheel3 = _Wheel(
        distributionVersion: '0.3.0rc3',
        runtimeVersion: '0.3.0-rc.3',
        seed: 11,
      );
      final wheel4 = _Wheel(
        distributionVersion: '0.3.0rc4',
        runtimeVersion: '0.3.0-rc.4',
        seed: 22,
      );
      downloader
        ..addWheel(wheel3)
        ..addWheel(wheel4)
        ..gate = Completer<void>();
      seedOldVersion();
      final installer = newInstaller();

      final future3 = installer.stage(
        _releaseFor(wheel3, runtimeVersion: '0.3.0-rc.3'),
      );
      final future4 = installer.stage(
        _releaseFor(wheel4, runtimeVersion: '0.3.0-rc.4'),
      );
      expect(identical(future3, future4), isFalse);
      downloader.gate!.complete();
      final results = await Future.wait([future3, future4]);

      expect(downloader.downloadCount, 2);
      expect(results[0].runtimeVersion, '0.3.0-rc.3');
      expect(results[1].runtimeVersion, '0.3.0-rc.4');
      expect(results[0].entry.sha256, isNot(results[1].entry.sha256));
      expectOldVersionIntact();
      expect(Directory(versionDirectory('0.3.0-rc.3')).existsSync(), isTrue);
      expect(Directory(versionDirectory('0.3.0-rc.4')).existsSync(), isTrue);
      expect(
        _baseNames(runtimeParentDirectory()),
        ['0.3.0-rc.2', '0.3.0-rc.3', '0.3.0-rc.4'],
      );
      expect(await findInstalled(results[0]), isNotNull);
      expect(await findInstalled(results[1]), isNotNull);
      expect(_baseNames(layout.downloadsDirectory), isEmpty);
    });

    test('同一 release 并发 stage 复用同一 future 且只下载一次', () async {
      final wheel = _Wheel(
        distributionVersion: '0.3.0rc3',
        runtimeVersion: '0.3.0-rc.3',
        seed: 12,
      );
      downloader
        ..addWheel(wheel)
        ..gate = Completer<void>();
      final installer = newInstaller();
      final release = _releaseFor(wheel, runtimeVersion: '0.3.0-rc.3');

      final first = installer.stage(release);
      final second = installer.stage(release);
      expect(identical(first, second), isTrue);
      downloader.gate!.complete();
      final results = await Future.wait([first, second]);

      expect(results[0], results[1]);
      expect(downloader.downloadCount, 1);
      expect(await findInstalled(results[0]), isNotNull);
    });

    test('目标版本目录已存在且整树完全一致时复用：保留目录、清理 staging、完成进度', () async {
      final wheel = _Wheel(
        distributionVersion: '0.3.0rc3',
        runtimeVersion: '0.3.0-rc.3',
        seed: 13,
      );
      downloader.addWheel(wheel);
      seedOldVersion();
      final target = versionDirectory('0.3.0-rc.3');
      seedWheelDirectory(target, wheel);
      final entryFile = File(_join(target, _entryPath));
      final modifiedBefore = entryFile.lastModifiedSync();
      final events = <AgentRuntimeInstallProgress>[];

      final manifest = await newInstaller().stage(
        _releaseFor(wheel, runtimeVersion: '0.3.0-rc.3'),
        onProgress: events.add,
      );

      expect(manifest.runtimeVersion, '0.3.0-rc.3');
      expect(await findInstalled(manifest), isNotNull);
      // 未覆盖/重建既有目录：文件内容与修改时间保持不变。
      expect(entryFile.lastModifiedSync(), modifiedBefore);
      for (final entry in wheel.files.entries) {
        expect(
          File(_join(target, entry.key)).readAsBytesSync(),
          entry.value,
          reason: entry.key,
        );
      }
      expectOldVersionIntact();
      expect(downloader.downloadCount, 1);
      expect(_baseNames(layout.downloadsDirectory), isEmpty);
      expect(_baseNames(runtimeParentDirectory()), ['0.3.0-rc.2', '0.3.0-rc.3']);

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
      expect(events.last.phase, AgentRuntimeInstallPhase.completed);
      expect(events.last.fraction, closeTo(1.0, 1e-9));
    });

    test('同版本已存在但内容不同：保留目录并提示清理该版本后重试，不以已有目录推导 hash', () async {
      final wheel = _Wheel(
        distributionVersion: '0.3.0rc3',
        runtimeVersion: '0.3.0-rc.3',
        seed: 13,
      );
      final existingWheel = _Wheel(
        distributionVersion: '0.3.0rc3',
        runtimeVersion: '0.3.0-rc.3',
        seed: 91,
      );
      downloader.addWheel(wheel);
      seedOldVersion();
      final target = versionDirectory('0.3.0-rc.3');
      seedWheelDirectory(target, existingWheel);

      await expectLater(
        newInstaller().stage(_releaseFor(wheel, runtimeVersion: '0.3.0-rc.3')),
        throwsExistingDirectoryError('0.3.0-rc.3'),
      );

      // 既有目录原样保留（包括与本次 wheel 不同的内容）。
      for (final entry in existingWheel.files.entries) {
        expect(
          File(_join(target, entry.key)).readAsBytesSync(),
          entry.value,
          reason: entry.key,
        );
      }
      expectOldVersionIntact();
      // 必须先下载并按本次 release 校验 wheel，不能从既有目录推导 hash。
      expect(downloader.downloadCount, 1);
      expect(downloader.uris.single, wheel.uri);
      expect(_baseNames(layout.downloadsDirectory), isEmpty);
      expect(_baseNames(runtimeParentDirectory()), ['0.3.0-rc.2', '0.3.0-rc.3']);
    });

    test('已存在目录文件被篡改：保留篡改内容并提示清理该版本后重试', () async {
      final wheel = _Wheel(
        distributionVersion: '0.3.0rc3',
        runtimeVersion: '0.3.0-rc.3',
        seed: 14,
      );
      downloader.addWheel(wheel);
      seedOldVersion();
      final target = versionDirectory('0.3.0-rc.3');
      seedWheelDirectory(target, wheel);
      final entryFile = File(_join(target, _entryPath));
      final tampered = Uint8List.fromList(entryFile.readAsBytesSync());
      tampered[0] ^= 0xFF;
      entryFile.writeAsBytesSync(tampered);

      await expectLater(
        newInstaller().stage(_releaseFor(wheel, runtimeVersion: '0.3.0-rc.3')),
        throwsExistingDirectoryError('0.3.0-rc.3'),
      );

      expect(entryFile.readAsBytesSync(), tampered);
      expect(
        File(_join(target, _resourcesPath)).readAsBytesSync(),
        wheel.files[_resourcesPath],
      );
      expectOldVersionIntact();
      expect(_baseNames(layout.downloadsDirectory), isEmpty);
      expect(_baseNames(runtimeParentDirectory()), ['0.3.0-rc.2', '0.3.0-rc.3']);
    });

    test('已存在目录出现多余文件：保留全部内容并提示清理该版本后重试', () async {
      final wheel = _Wheel(
        distributionVersion: '0.3.0rc3',
        runtimeVersion: '0.3.0-rc.3',
        seed: 15,
      );
      downloader.addWheel(wheel);
      seedOldVersion();
      final target = versionDirectory('0.3.0-rc.3');
      seedWheelDirectory(target, wheel);
      final extra = File(_join(target, 'deepseek_harness_runtime/EXTRA.dll'))
        ..writeAsStringSync('extra');

      await expectLater(
        newInstaller().stage(_releaseFor(wheel, runtimeVersion: '0.3.0-rc.3')),
        throwsExistingDirectoryError('0.3.0-rc.3'),
      );

      expect(extra.readAsStringSync(), 'extra');
      expect(
        File(_join(target, _entryPath)).readAsBytesSync(),
        wheel.files[_entryPath],
      );
      expectOldVersionIntact();
      expect(_baseNames(layout.downloadsDirectory), isEmpty);
      expect(_baseNames(runtimeParentDirectory()), ['0.3.0-rc.2', '0.3.0-rc.3']);
    });

    test('已存在目录缺少文件：保留剩余内容并提示清理该版本后重试', () async {
      final wheel = _Wheel(
        distributionVersion: '0.3.0rc3',
        runtimeVersion: '0.3.0-rc.3',
        seed: 16,
      );
      downloader.addWheel(wheel);
      seedOldVersion();
      final target = versionDirectory('0.3.0-rc.3');
      seedWheelDirectory(target, wheel);
      final missing = File(_join(target, _resourcesPath))..deleteSync();

      await expectLater(
        newInstaller().stage(_releaseFor(wheel, runtimeVersion: '0.3.0-rc.3')),
        throwsExistingDirectoryError('0.3.0-rc.3'),
      );

      expect(missing.existsSync(), isFalse);
      expect(
        File(_join(target, _entryPath)).readAsBytesSync(),
        wheel.files[_entryPath],
      );
      expectOldVersionIntact();
      expect(_baseNames(layout.downloadsDirectory), isEmpty);
      expect(_baseNames(runtimeParentDirectory()), ['0.3.0-rc.2', '0.3.0-rc.3']);
    });

    test('目标版本位置是链接或普通文件：保留并提示清理该版本后重试', () async {
      final wheel = _Wheel(
        distributionVersion: '0.3.0rc3',
        runtimeVersion: '0.3.0-rc.3',
        seed: 17,
      );
      downloader.addWheel(wheel);
      seedOldVersion();
      final parent = Directory(runtimeParentDirectory())..createSync(recursive: true);
      final link = Link(versionDirectory('0.3.0-rc.3'));
      final linkTarget = Directory(_join(parent.path, 'linked-runtime'))
        ..createSync(recursive: true);
      File(_join(linkTarget.path, 'KEEP.txt')).writeAsStringSync('keep-linked');
      link.createSync(linkTarget.path);

      await expectLater(
        newInstaller().stage(_releaseFor(wheel, runtimeVersion: '0.3.0-rc.3')),
        throwsExistingDirectoryError('0.3.0-rc.3'),
      );
      expect(
        FileSystemEntity.typeSync(link.path, followLinks: false),
        FileSystemEntityType.link,
      );
      expect(File(_join(linkTarget.path, 'KEEP.txt')).readAsStringSync(), 'keep-linked');
      link.deleteSync();
      linkTarget.deleteSync(recursive: true);

      // 普通文件占据目标版本位置同样保留。
      final plainFile = File(link.path)..writeAsStringSync('existing-file');
      await expectLater(
        newInstaller().stage(_releaseFor(wheel, runtimeVersion: '0.3.0-rc.3')),
        throwsExistingDirectoryError('0.3.0-rc.3'),
      );
      expect(FileSystemEntity.typeSync(plainFile.path, followLinks: false),
          FileSystemEntityType.file);
      expect(plainFile.readAsStringSync(), 'existing-file');
      expectOldVersionIntact();
      expect(_baseNames(layout.downloadsDirectory), isEmpty);
      expect(_baseNames(runtimeParentDirectory()), ['0.3.0-rc.2', '0.3.0-rc.3']);
    });

    test('上一次 stage 后丢失内存信息重试同一新版：复用已校验目录并完成进度', () async {
      final wheel = _Wheel(
        distributionVersion: '0.3.0rc3',
        runtimeVersion: '0.3.0-rc.3',
        seed: 18,
      );
      downloader.addWheel(wheel);
      seedOldVersion();
      final release = _releaseFor(wheel, runtimeVersion: '0.3.0-rc.3');
      final first = await newInstaller().stage(release);
      final target = versionDirectory('0.3.0-rc.3');
      final entryFile = File(_join(target, _entryPath));
      final modifiedBefore = entryFile.lastModifiedSync();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final events = <AgentRuntimeInstallProgress>[];

      // 新构造的 installer 模拟重启/丢失内存中的 in-flight 信息。
      final second = await newInstaller().stage(release, onProgress: events.add);

      expect(second, first);
      expect(await findInstalled(second), isNotNull);
      expect(entryFile.lastModifiedSync(), modifiedBefore);
      expect(downloader.downloadCount, 2);
      expectOldVersionIntact();
      expect(_baseNames(layout.downloadsDirectory), isEmpty);
      expect(_baseNames(runtimeParentDirectory()), ['0.3.0-rc.2', '0.3.0-rc.3']);
      expect(events.last.phase, AgentRuntimeInstallPhase.completed);
      expect(events.last.fraction, closeTo(1.0, 1e-9));
      expect(
        events.map((event) => event.phase).toSet(),
        containsAll(<AgentRuntimeInstallPhase>[
          AgentRuntimeInstallPhase.downloading,
          AgentRuntimeInstallPhase.verifyingArtifact,
          AgentRuntimeInstallPhase.extracting,
          AgentRuntimeInstallPhase.verifyingPayload,
          AgentRuntimeInstallPhase.completed,
        ]),
      );
    });

    test('生成的 manifest.source.registry/indexUrl 与打包基线保持一致（适配 RuntimeVersionStore）', () async {
      const customIndexUrl =
          'https://pypi.org/pypi/deepseek-harness-runtime-bin/json?channel=stable';
      final customBaseline = _manifestFor(
        baselineWheel,
        indexUrl: customIndexUrl,
      );
      expect(customBaseline.source.indexUrl, isNot(baseline.source.indexUrl));
      final wheel = _Wheel(
        distributionVersion: '0.3.0rc3',
        runtimeVersion: '0.3.0-rc.3',
        seed: 19,
      );
      downloader.addWheel(wheel);
      seedOldVersion();

      final manifest = await newInstaller(withBaseline: customBaseline).stage(
        _releaseFor(wheel, runtimeVersion: '0.3.0-rc.3'),
      );

      expect(manifest.source.registry, customBaseline.source.registry);
      expect(manifest.source.indexUrl, customBaseline.source.indexUrl);
      expect(manifest.source.indexUrl, customIndexUrl);
      expect(await findInstalled(manifest), isNotNull);
    });

    test('拒绝回退/同版本/非 win-x64/非法版本段的 release（不下载）', () async {
      final wheel = _Wheel(
        distributionVersion: '0.3.0rc3',
        runtimeVersion: '0.3.0-rc.3',
        seed: 14,
      );
      downloader.addWheel(wheel);
      seedOldVersion();
      final installer = newInstaller();
      final cases = <String, RuntimeRelease>{
        'same-runtime-version': _releaseFor(wheel, runtimeVersion: '0.3.0-rc.2'),
        'older-runtime-version': _releaseFor(wheel, runtimeVersion: '0.3.0-rc.1'),
        'linux': _releaseFor(wheel, platform: 'linux'),
        'arm64': _releaseFor(wheel, arch: 'arm64'),
        'unsafe-version': _releaseFor(wheel, runtimeVersion: '../escape'),
        'slash-version': _releaseFor(wheel, runtimeVersion: '0.3.0/rc.3'),
        'empty-version': _releaseFor(wheel, runtimeVersion: ''),
      };
      for (final entry in cases.entries) {
        await expectLater(
          installer.stage(entry.value),
          throwsRuntimeError(AgentHostErrorCode.runtimeVerificationFailed),
          reason: entry.key,
        );
      }

      expect(downloader.downloadCount, 0);
      expectOldVersionIntact();
      expect(_baseNames(runtimeParentDirectory()), ['0.3.0-rc.2']);
      expect(Directory(_join(tempRoot.path, 'escape')).existsSync(), isFalse);
      expect(
        Directory(_join(layout.runtimesDirectory, 'win-x64/escape')).existsSync(),
        isFalse,
      );
    });

    test('拒绝非严格官方 URL、wheel 文件名不匹配或清单字段非法的 release（不下载）', () async {
      final wheel = _Wheel(
        distributionVersion: '0.3.0rc3',
        runtimeVersion: '0.3.0-rc.3',
        seed: 15,
      );
      final fileName = wheel.fileName;
      final digestSegment = 'a' * 60;
      final shortDigestSegment = 'a' * 32;
      final longDigestSegment = 'a' * 64;
      Uri official(String pathSuffix) =>
          Uri.parse('https://files.pythonhosted.org$pathSuffix');
      final cases = <String, RuntimeRelease>{
        'http': _releaseFor(
          wheel,
          uri: Uri.parse(
            'http://files.pythonhosted.org/packages/ab/cd/$digestSegment/$fileName',
          ),
        ),
        'other-host': _releaseFor(
          wheel,
          uri: Uri.parse(
            'https://example.com/packages/ab/cd/$digestSegment/$fileName',
          ),
        ),
        'short-path': _releaseFor(
          wheel,
          uri: official('/simple/$fileName'),
        ),
        'short-digest': _releaseFor(
          wheel,
          uri: official('/packages/ab/cd/$shortDigestSegment/$fileName'),
        ),
        'long-digest-64': _releaseFor(
          wheel,
          uri: official('/packages/ab/cd/$longDigestSegment/$fileName'),
        ),
        'userinfo': _releaseFor(
          wheel,
          uri: Uri.parse(
            'https://user:pass@files.pythonhosted.org/packages/ab/cd/$digestSegment/$fileName',
          ),
        ),
        'query': _releaseFor(
          wheel,
          uri: official(
            '/packages/ab/cd/$digestSegment/$fileName?download=1',
          ),
        ),
        'fragment': _releaseFor(
          wheel,
          uri: official('/packages/ab/cd/$digestSegment/$fileName#frag'),
        ),
        'wrong-wheel-version': _releaseFor(
          wheel,
          uri: official(
            '/packages/ab/cd/$digestSegment/$_distName-0.3.0rc9-py3-none-win_amd64.whl',
          ),
        ),
        'wrong-wheel-tag': _releaseFor(
          wheel,
          uri: official(
            '/packages/ab/cd/$digestSegment/$_distName-0.3.0rc3-py3-none-any.whl',
          ),
        ),
        'uppercase-sha': _releaseFor(wheel, sha256: wheel.sha256Hex.toUpperCase()),
        'zero-size': _releaseFor(wheel, sizeBytes: 0),
      };
      final installer = newInstaller();
      for (final entry in cases.entries) {
        await expectLater(
          installer.stage(entry.value),
          throwsRuntimeError(AgentHostErrorCode.runtimeVerificationFailed),
          reason: entry.key,
        );
      }
      expect(downloader.downloadCount, 0);
      expect(_baseNames(layout.runtimesDirectory), isEmpty);
    });

    test('制品 sha256 不符 → runtimeVerificationFailed，无落位/无残留且旧版保留', () async {
      final wheel = _Wheel(
        distributionVersion: '0.3.0rc3',
        runtimeVersion: '0.3.0-rc.3',
        seed: 16,
      );
      downloader.addWheel(wheel);
      seedOldVersion();

      await expectLater(
        newInstaller().stage(
          _releaseFor(wheel, runtimeVersion: '0.3.0-rc.3', sha256: '0' * 64),
        ),
        throwsRuntimeError(AgentHostErrorCode.runtimeVerificationFailed),
      );

      expect(downloader.downloadCount, 1);
      expect(Directory(versionDirectory('0.3.0-rc.3')).existsSync(), isFalse);
      expectOldVersionIntact();
      expect(_baseNames(layout.downloadsDirectory), isEmpty);
      expect(_baseNames(runtimeParentDirectory()), ['0.3.0-rc.2']);
    });

    test('制品尺寸不符 → runtimeVerificationFailed，无落位/无残留且旧版保留', () async {
      final wheel = _Wheel(
        distributionVersion: '0.3.0rc3',
        runtimeVersion: '0.3.0-rc.3',
        seed: 17,
      );
      downloader.addWheel(wheel);
      seedOldVersion();

      await expectLater(
        newInstaller().stage(
          _releaseFor(
            wheel,
            runtimeVersion: '0.3.0-rc.3',
            sizeBytes: wheel.zipBytes.length - 3,
          ),
        ),
        throwsRuntimeError(AgentHostErrorCode.runtimeVerificationFailed),
      );

      expect(Directory(versionDirectory('0.3.0-rc.3')).existsSync(), isFalse);
      expectOldVersionIntact();
      expect(_baseNames(layout.downloadsDirectory), isEmpty);
      expect(_baseNames(runtimeParentDirectory()), ['0.3.0-rc.2']);
    });

    test('wheel 缺少必需文件 → runtimeVerificationFailed 且清理产物、保留旧版', () async {
      seedOldVersion();
      for (final omitKey in <String>[
        'entry',
        'companion',
        'metadata',
        'license',
        'notices',
        'downloads',
        'init',
        'resources',
        'runtimeJson',
      ]) {
        final wheel = _Wheel(
          distributionVersion: '0.3.0rc3',
          runtimeVersion: '0.3.0-rc.3',
          seed: 18,
          omitKeys: <String>{omitKey},
        );
        final fake = _FakeReleaseDownloader()..addWheel(wheel);
        final installer = newInstaller(withDownloader: fake);
        await expectLater(
          installer.stage(_releaseFor(wheel, runtimeVersion: '0.3.0-rc.3')),
          throwsRuntimeError(AgentHostErrorCode.runtimeVerificationFailed),
          reason: omitKey,
        );
        expect(fake.downloadCount, 1, reason: omitKey);
        expect(
          Directory(versionDirectory('0.3.0-rc.3')).existsSync(),
          isFalse,
          reason: omitKey,
        );
        expectOldVersionIntact();
        expect(_baseNames(layout.downloadsDirectory), isEmpty, reason: omitKey);
        expect(_baseNames(runtimeParentDirectory()), ['0.3.0-rc.2'], reason: omitKey);
      }
    });

    test('METADATA 无效（Name/Version/license/格式）→ runtimeVerificationFailed 且清理产物', () async {
      seedOldVersion();
      String metadataFor({
        String name = _packageName,
        String? version,
        String? licenseExpression = 'MIT',
        String? license = 'MIT',
        List<String> classifiers = const <String>[
          'License :: OSI Approved :: MIT License',
        ],
        bool includeName = true,
        bool includeVersion = true,
      }) =>
          _metadataText(
            '0.3.0rc3',
            name: name,
            version: version,
            licenseExpression: licenseExpression,
            license: license,
            classifiers: classifiers,
            includeName: includeName,
            includeVersion: includeVersion,
          );
      final cases = <String, String>{
        'wrong-name': metadataFor(name: 'other-package'),
        'wrong-version': metadataFor(version: '0.3.0rc9'),
        'missing-name': metadataFor(includeName: false),
        'missing-version': metadataFor(includeVersion: false),
        'apache-expression': metadataFor(
          licenseExpression: 'Apache-2.0',
          license: 'Apache-2.0',
          classifiers: const <String>[
            'License :: OSI Approved :: Apache Software License',
          ],
        ),
        'apache-classifier': metadataFor(
          licenseExpression: null,
          license: null,
          classifiers: const <String>[
            'License :: OSI Approved :: Apache Software License',
          ],
        ),
        'missing-license': metadataFor(
          licenseExpression: null,
          license: null,
          classifiers: const <String>[],
        ),
        'malformed-header': 'Name: $_packageName\nnot-a-header\n'
            'Version: 0.3.0rc3\nLicense-Expression: MIT\n\nbody\n',
        'not-utf8': '',
      };
      for (final entry in cases.entries) {
        final wheel = _Wheel(
          distributionVersion: '0.3.0rc3',
          runtimeVersion: '0.3.0-rc.3',
          seed: 19,
          metadataBytes: entry.key == 'not-utf8'
              ? Uint8List.fromList(<int>[0xC3, 0x28, 0x0A])
              : null,
          metadata: entry.key == 'not-utf8' ? null : entry.value,
        );
        final fake = _FakeReleaseDownloader()..addWheel(wheel);
        final installer = newInstaller(withDownloader: fake);
        await expectLater(
          installer.stage(_releaseFor(wheel, runtimeVersion: '0.3.0-rc.3')),
          throwsRuntimeError(AgentHostErrorCode.runtimeVerificationFailed),
          reason: entry.key,
        );
        expect(
          Directory(versionDirectory('0.3.0-rc.3')).existsSync(),
          isFalse,
          reason: entry.key,
        );
        expectOldVersionIntact();
        expect(_baseNames(layout.downloadsDirectory), isEmpty, reason: entry.key);
        expect(_baseNames(runtimeParentDirectory()), ['0.3.0-rc.2'], reason: entry.key);
      }
    });

    test('适度适配官方 METADATA 格式（CRLF/折行/规范化 Name 与 Version/license 变体）', () async {
      final wheel3 = _Wheel(
        distributionVersion: '0.3.0rc3',
        runtimeVersion: '0.3.0-rc.3',
        seed: 20,
        metadata: _metadataText(
          '0.3.0rc3',
          name: 'DeepSeek_Harness-Runtime.Bin',
          version: '0.3.0-rc.3',
          licenseExpression: 'MIT',
          license: null,
          classifiers: const <String>[],
          crlf: true,
        ),
      );
      final wheel4 = _Wheel(
        distributionVersion: '0.3.0rc4',
        runtimeVersion: '0.3.0-rc.4',
        seed: 21,
        metadata: _metadataText(
          '0.3.0rc4',
          version: ' 0.3.0rc4 ',
          licenseExpression: null,
          license: null,
          classifiers: const <String>[
            'License :: OSI Approved :: MIT License',
          ],
          crlf: true,
        ),
      );
      downloader
        ..addWheel(wheel3)
        ..addWheel(wheel4);
      seedOldVersion();
      final installer = newInstaller();

      final manifest3 = await installer
          .stage(_releaseFor(wheel3, runtimeVersion: '0.3.0-rc.3'));
      final manifest4 = await installer
          .stage(_releaseFor(wheel4, runtimeVersion: '0.3.0-rc.4'));

      expect(manifest3.distributionVersion, '0.3.0rc3');
      expect(manifest4.distributionVersion, '0.3.0rc4');
      expect(await findInstalled(manifest3), isNotNull);
      expect(await findInstalled(manifest4), isNotNull);
      expectOldVersionIntact();
      expect(
        _baseNames(runtimeParentDirectory()),
        ['0.3.0-rc.2', '0.3.0-rc.3', '0.3.0-rc.4'],
      );
    });

    test('折叠续行的 METADATA 头可被正确解析', () async {
      final wheel = _Wheel(
        distributionVersion: '0.3.0rc3',
        runtimeVersion: '0.3.0-rc.3',
        seed: 23,
        metadata: 'Name: $_packageName\r\n'
            'Version: 0.3.0rc3\r\n'
            'Classifier: License :: OSI Approved ::\r\n'
            ' MIT License\r\n'
            '\r\n'
            'body\r\n',
      );
      downloader.addWheel(wheel);
      final manifest = await newInstaller()
          .stage(_releaseFor(wheel, runtimeVersion: '0.3.0-rc.3'));
      expect(await findInstalled(manifest), isNotNull);
    });

    test('归档含目录穿越/绝对路径/symlink 条目 → runtimeVerificationFailed 且不写出目标外文件', () async {
      seedOldVersion();
      final variants = <String, List<TestZipEntry>>{
        'traversal': <TestZipEntry>[
          TestZipEntry('../evil.txt', utf8.encode('evil')),
        ],
        'nested-traversal': <TestZipEntry>[
          TestZipEntry('deepseek_harness_runtime/../../evil.txt', utf8.encode('evil')),
        ],
        'absolute': <TestZipEntry>[
          TestZipEntry('/evil-abs.txt', utf8.encode('evil')),
        ],
        'backslash-traversal': <TestZipEntry>[
          TestZipEntry('..\\evil-back.txt', utf8.encode('evil')),
        ],
        'symlink': <TestZipEntry>[
          TestZipEntry('deepseek_harness_runtime/link', utf8.encode('target'), symlink: true),
        ],
      };
      for (final variant in variants.entries) {
        final wheel = _Wheel(
          distributionVersion: '0.3.0rc3',
          runtimeVersion: '0.3.0-rc.3',
          seed: 24,
          extraZipEntries: variant.value,
        );
        final fake = _FakeReleaseDownloader()..addWheel(wheel);
        final installer = newInstaller(withDownloader: fake);
        await expectLater(
          installer.stage(_releaseFor(wheel, runtimeVersion: '0.3.0-rc.3')),
          throwsRuntimeError(AgentHostErrorCode.runtimeVerificationFailed),
          reason: variant.key,
        );
        expect(Directory(versionDirectory('0.3.0-rc.3')).existsSync(), isFalse);
        expect(File(_join(runtimeParentDirectory(), 'evil.txt')).existsSync(), isFalse);
        expect(File(_join(tempRoot.path, 'evil.txt')).existsSync(), isFalse);
        expect(File(_join(_localize(layout.runtimesDirectory), 'evil.txt')).existsSync(), isFalse);
        expect(File(_join(tempRoot.path, 'evil-abs.txt')).existsSync(), isFalse);
        expect(File(_join(tempRoot.path, 'evil-back.txt')).existsSync(), isFalse);
        expectOldVersionIntact();
        expect(_baseNames(layout.downloadsDirectory), isEmpty);
        expect(_baseNames(runtimeParentDirectory()), ['0.3.0-rc.2']);
      }
    });

    test('解包体积超过限制 → runtimeVerificationFailed 且清理产物', () async {
      final wheel = _Wheel(
        distributionVersion: '0.3.0rc3',
        runtimeVersion: '0.3.0-rc.3',
        seed: 25,
      );
      downloader.addWheel(wheel);
      final installer = newInstaller(maxUnpackedBytes: 128);
      await expectLater(
        installer.stage(_releaseFor(wheel, runtimeVersion: '0.3.0-rc.3')),
        throwsRuntimeError(AgentHostErrorCode.runtimeVerificationFailed),
      );
      expect(Directory(versionDirectory('0.3.0-rc.3')).existsSync(), isFalse);
      expect(_baseNames(layout.downloadsDirectory), isEmpty);
      expect(_baseNames(layout.runtimesDirectory), isEmpty);
    });

    test('下载失败包装为 runtimeDownloadFailed、清理残留、保留旧版，之后可重试成功', () async {
      final wheel = _Wheel(
        distributionVersion: '0.3.0rc3',
        runtimeVersion: '0.3.0-rc.3',
        seed: 26,
      );
      downloader.addWheel(wheel);
      seedOldVersion();
      final installer = newInstaller();
      final release = _releaseFor(wheel, runtimeVersion: '0.3.0-rc.3');

      downloader.failWith = AgentRuntimeException(
        AgentHostErrorCode.runtimeDownloadFailed,
        'simulated download failure',
      );
      await expectLater(
        installer.stage(release),
        throwsRuntimeError(AgentHostErrorCode.runtimeDownloadFailed),
      );
      downloader.failWith = StateError('network blip');
      await expectLater(
        installer.stage(release),
        throwsRuntimeError(AgentHostErrorCode.runtimeDownloadFailed),
      );
      expectOldVersionIntact();
      expect(Directory(versionDirectory('0.3.0-rc.3')).existsSync(), isFalse);
      expect(_baseNames(layout.downloadsDirectory), isEmpty);

      downloader.failWith = null;
      final manifest = await installer.stage(release);
      expect(downloader.downloadCount, 3);
      expect(await findInstalled(manifest), isNotNull);
      expectOldVersionIntact();
    });

    test('下载超时 → runtimeDownloadFailed，清理残留且保留旧版', () async {
      final wheel = _Wheel(
        distributionVersion: '0.3.0rc3',
        runtimeVersion: '0.3.0-rc.3',
        seed: 27,
      );
      downloader
        ..addWheel(wheel)
        ..gate = Completer<void>();
      seedOldVersion();
      final installer = newInstaller(
        downloadTimeout: const Duration(milliseconds: 40),
      );

      await expectLater(
        installer.stage(_releaseFor(wheel, runtimeVersion: '0.3.0-rc.3')),
        throwsRuntimeError(AgentHostErrorCode.runtimeDownloadFailed),
      );

      expectOldVersionIntact();
      expect(Directory(versionDirectory('0.3.0-rc.3')).existsSync(), isFalse);
      expect(_baseNames(layout.downloadsDirectory), isEmpty);
      expect(_baseNames(runtimeParentDirectory()), ['0.3.0-rc.2']);
    });

    test('落位后篡改文件或出现额外文件时返回的 manifest 校验失败（文件校验）', () async {
      final wheel = _Wheel(
        distributionVersion: '0.3.0rc3',
        runtimeVersion: '0.3.0-rc.3',
        seed: 28,
      );
      downloader.addWheel(wheel);
      seedOldVersion();
      final manifest = await newInstaller()
          .stage(_releaseFor(wheel, runtimeVersion: '0.3.0-rc.3'));
      expect(await findInstalled(manifest), isNotNull);
      final target = versionDirectory('0.3.0-rc.3');
      final entryFile = File(_join(target, _entryPath));

      final original = entryFile.readAsBytesSync();
      final tampered = Uint8List.fromList(original);
      tampered[0] ^= 0xFF;
      entryFile.writeAsBytesSync(tampered);
      expect(await findInstalled(manifest), isNull);

      entryFile.writeAsBytesSync(original);
      expect(await findInstalled(manifest), isNotNull);

      final extra = File(_join(target, 'deepseek_harness_runtime/evil.dll'))
        ..writeAsStringSync('evil');
      expect(await findInstalled(manifest), isNull);
      extra.deleteSync();
      expect(await findInstalled(manifest), isNotNull);
      expectOldVersionIntact();
    });

    test('真实打包 manifest 的 PyPI URL（2/2/60hex）通过校验并进入下载逻辑（不联网）', () async {
      final packaged = AgentRuntimeManifest.fromJson(
        jsonDecode(File('assets/dsh/runtime-manifest.json').readAsStringSync())
            as Map<String, Object?>,
      );
      final realUri = Uri.parse(packaged.artifact.url);
      expect(realUri.host, 'files.pythonhosted.org');
      expect(realUri.pathSegments, hasLength(5));
      expect(realUri.pathSegments[0], 'packages');
      expect(realUri.pathSegments[1], hasLength(2));
      expect(realUri.pathSegments[2], hasLength(2));
      expect(realUri.pathSegments[3], hasLength(60));
      expect(realUri.pathSegments[4], packaged.artifact.fileName);

      // 仅测试内使用比真实 URL 对应版本（0.3.0rc2）更低的临时基线。
      final lowerBaseline = _manifestFor(
        _Wheel(
          distributionVersion: '0.3.0rc1',
          runtimeVersion: '0.3.0-rc.1',
          seed: 37,
        ),
      );
      final wheel = _Wheel(
        distributionVersion: packaged.distributionVersion,
        runtimeVersion: packaged.runtimeVersion,
        seed: 38,
      );
      expect(wheel.fileName, packaged.artifact.fileName);
      final fake = _FakeReleaseDownloader()..addWheel(wheel);
      final installer = newInstaller(
        withDownloader: fake,
        withBaseline: lowerBaseline,
      );

      final manifest = await installer.stage(
        RuntimeRelease(
          runtimeVersion: packaged.runtimeVersion,
          distributionVersion: packaged.distributionVersion,
          platform: packaged.platform,
          arch: packaged.arch,
          uri: realUri,
          sizeBytes: wheel.zipBytes.length,
          sha256: wheel.sha256Hex,
        ),
      );

      expect(fake.downloadCount, 1);
      expect(fake.uris, [realUri]);
      expect(fake.expectedSizes, [wheel.zipBytes.length]);
      expect(manifest.artifact.url, realUri.toString());
      expect(manifest.runtimeVersion, packaged.runtimeVersion);
      expect(manifest.distributionVersion, packaged.distributionVersion);
      expect(await findInstalled(manifest), isNotNull);
    });

    test('运行时根目录为 junction/符号链接时 findInstalled 拒绝（followLinks:false）', () async {
      final wheel = _Wheel(
        distributionVersion: '0.3.0rc3',
        runtimeVersion: '0.3.0-rc.3',
        seed: 39,
      );
      downloader.addWheel(wheel);
      final manifest = await newInstaller()
          .stage(_releaseFor(wheel, runtimeVersion: '0.3.0-rc.3'));
      final realRoot = versionDirectory('0.3.0-rc.3');
      final linkRoot = versionDirectory('0.3.0-rc.4');
      expect(
        _createDirectoryLink(linkRoot, realRoot),
        isTrue,
        reason: '测试环境需要能够创建目录 junction/符号链接',
      );
      try {
        final linkedManifest = _manifestFor(wheel, runtimeVersion: '0.3.0-rc.4');
        expect(await findInstalled(linkedManifest), isNull);
        // 链接目标目录本身仍可正常校验。
        expect(await findInstalled(manifest), isNotNull);
      } finally {
        _deleteDirectoryLink(linkRoot);
      }
    });

    test('不在清单预期目录前缀中的额外空目录 → findInstalled 与再次 stage 均拒绝并保留已有目录', () async {
      final wheel = _Wheel(
        distributionVersion: '0.3.0rc3',
        runtimeVersion: '0.3.0-rc.3',
        seed: 40,
      );
      downloader.addWheel(wheel);
      seedOldVersion();
      final manifest = await newInstaller()
          .stage(_releaseFor(wheel, runtimeVersion: '0.3.0-rc.3'));
      expect(await findInstalled(manifest), isNotNull);

      for (final relative in <String>[
        'empty-extra',
        'deepseek_harness_runtime/empty-sub',
      ]) {
        final extraDir = Directory(_join(versionDirectory('0.3.0-rc.3'), relative))
          ..createSync(recursive: true);
        expect(await findInstalled(manifest), isNull, reason: relative);
        extraDir.deleteSync();
        expect(await findInstalled(manifest), isNotNull, reason: relative);
      }

      final extraDir =
          Directory(_join(versionDirectory('0.3.0-rc.3'), 'empty-extra'))
            ..createSync(recursive: true);
      await expectLater(
        newInstaller().stage(_releaseFor(wheel, runtimeVersion: '0.3.0-rc.3')),
        throwsRuntimeError(AgentHostErrorCode.runtimeVerificationFailed),
      );
      expect(extraDir.existsSync(), isTrue);
      expect(
        File(_join(versionDirectory('0.3.0-rc.3'), _entryPath)).existsSync(),
        isTrue,
      );
      expectOldVersionIntact();
      expect(_baseNames(runtimeParentDirectory()), ['0.3.0-rc.2', '0.3.0-rc.3']);
      expect(_baseNames(layout.downloadsDirectory), isEmpty);

      extraDir.deleteSync();
      expect(await findInstalled(manifest), isNotNull);
    });

    test('许可文件在 payload 中有尺寸/哈希时同长度篡改也会校验失败', () async {
      final wheel = _Wheel(
        distributionVersion: '0.3.0rc3',
        runtimeVersion: '0.3.0-rc.3',
        seed: 41,
      );
      downloader.addWheel(wheel);
      final manifest = await newInstaller()
          .stage(_releaseFor(wheel, runtimeVersion: '0.3.0-rc.3'));
      expect(await findInstalled(manifest), isNotNull);

      for (final licensePath in <String>[
        manifest.licenses.licensePath,
        manifest.licenses.thirdPartyNoticesPath,
      ]) {
        final payloadEntry = manifest.payload
            .where((file) => file.path == licensePath)
            .single;
        expect(payloadEntry.sizeBytes, isNotNull, reason: licensePath);
        expect(payloadEntry.sha256, isNotNull, reason: licensePath);
        final file = File(_join(versionDirectory('0.3.0-rc.3'), licensePath));
        final original = file.readAsBytesSync();
        final tampered = Uint8List.fromList(original);
        tampered[0] ^= 0xFF;
        expect(tampered.length, original.length);
        file.writeAsBytesSync(tampered);
        expect(await findInstalled(manifest), isNull, reason: licensePath);
        file.writeAsBytesSync(original);
        expect(await findInstalled(manifest), isNotNull, reason: licensePath);
      }
    });

    test('大文件（超过 isolate 哈希阈值）正例与同长度篡改反例', () async {
      const entrySize = 1024 * 1024 + 64;
      final wheel = _Wheel(
        distributionVersion: '0.3.0rc3',
        runtimeVersion: '0.3.0-rc.3',
        seed: 42,
        entrySizeBytes: entrySize,
      );
      downloader.addWheel(wheel);
      final manifest = await newInstaller()
          .stage(_releaseFor(wheel, runtimeVersion: '0.3.0-rc.3'));
      expect(manifest.entry.sizeBytes, entrySize);
      expect(await findInstalled(manifest), isNotNull);

      final entryFile =
          File(_join(versionDirectory('0.3.0-rc.3'), _entryPath));
      final bytes = entryFile.readAsBytesSync();
      bytes[bytes.length - 1] ^= 0xFF;
      entryFile.writeAsBytesSync(bytes);
      expect(await findInstalled(manifest), isNull);
    });
  });

  group('DefaultAgentRuntimeInstaller 并发保护修复', () {
    late Directory tempRoot;
    late AgentHostLayout layout;
    late _FakeReleaseDownloader downloader;

    setUp(() {
      tempRoot = Directory.systemTemp.createTempSync('installer-inflight-test-');
      layout = AgentHostLayout(_join(tempRoot.path, 'agent_host'));
      downloader = _FakeReleaseDownloader();
    });

    tearDown(() {
      if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
    });

    test('同一实例不同 manifest 不复用同一 future，各自完成安装', () async {
      final wheel = _Wheel(
        distributionVersion: _baselineDistributionVersion,
        runtimeVersion: _baselineRuntimeVersion,
        seed: 30,
      );
      final manifestA = _manifestFor(wheel);
      final manifestB = _manifestFor(wheel, runtimeVersion: '0.3.0-rc.3');
      downloader
        ..addWheel(wheel)
        ..gate = Completer<void>();
      final installer = DefaultAgentRuntimeInstaller(
        layout: layout,
        manifest: manifestA,
        downloader: downloader,
      );

      final futureA = installer.install(manifestA);
      final futureB = installer.install(manifestB);
      expect(identical(futureA, futureB), isFalse);
      downloader.gate!.complete();
      await Future.wait([futureA, futureB]);

      expect(downloader.downloadCount, 2);
      expect(await installer.findInstalled(manifestA), isNotNull);
      expect(await installer.findInstalled(manifestB), isNotNull);
      expect(
        _baseNames(_join(_localize(layout.runtimesDirectory), 'win-x64')),
        ['0.3.0-rc.2', '0.3.0-rc.3'],
      );
    });

    test('同一 manifest 实例并发 install 复用同一 future 且只下载一次', () async {
      final wheel = _Wheel(
        distributionVersion: _baselineDistributionVersion,
        runtimeVersion: _baselineRuntimeVersion,
        seed: 31,
      );
      final manifest = _manifestFor(wheel);
      downloader
        ..addWheel(wheel)
        ..gate = Completer<void>();
      final installer = DefaultAgentRuntimeInstaller(
        layout: layout,
        manifest: manifest,
        downloader: downloader,
      );

      final first = installer.install(manifest);
      final second = installer.install(manifest);
      expect(identical(first, second), isTrue);
      downloader.gate!.complete();
      await Future.wait([first, second]);

      expect(downloader.downloadCount, 1);
      expect(await installer.findInstalled(manifest), isNotNull);
    });

    test('内容相同但不同 manifest 实例不共用 future（Map 按实例隔离）', () async {
      final wheel = _Wheel(
        distributionVersion: _baselineDistributionVersion,
        runtimeVersion: _baselineRuntimeVersion,
        seed: 32,
      );
      final manifestA = _manifestFor(wheel);
      final manifestB = _manifestFor(wheel);
      expect(manifestA, equals(manifestB));
      expect(identical(manifestA, manifestB), isFalse);
      downloader
        ..addWheel(wheel)
        ..gate = Completer<void>();
      final installer = DefaultAgentRuntimeInstaller(
        layout: layout,
        manifest: manifestA,
        downloader: downloader,
      );

      final first = installer.install(manifestA);
      final second = installer.install(manifestB);
      expect(identical(first, second), isFalse);
      downloader.gate!.complete();
      final outcomes = await Future.wait<Object?>([
        first.then<Object?>((_) => null, onError: (Object error) => error),
        second.then<Object?>((_) => null, onError: (Object error) => error),
      ]);

      expect(outcomes.where((outcome) => outcome == null), isNotEmpty);
      expect(downloader.downloadCount, 2);
      expect(await installer.findInstalled(manifestA), isNotNull);
    });
  });

  group('HttpAgentRuntimeDownloader 新增安全参数', () {
    late Directory tempRoot;

    setUp(() {
      tempRoot = Directory.systemTemp.createTempSync('http-downloader-safe-test-');
    });

    tearDown(() {
      if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
    });

    Matcher throwsRuntimeError(AgentHostErrorCode code) => throwsA(
          isA<AgentRuntimeException>().having(
            (error) => error.runtimeCode,
            'runtimeCode',
            code,
          ),
        );

    test('redirectAllowed 拒绝跨主机重定向，不写目标文件', () async {
      final payload = List<int>.filled(64, 7);
      var requestedFile = false;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        if (request.uri.path == '/start') {
          request.response.statusCode = HttpStatus.found;
          request.response.headers.set(
            HttpHeaders.locationHeader,
            'http://localhost:${server.port}/file',
          );
        } else {
          requestedFile = true;
          request.response.add(payload);
        }
        await request.response.close();
      }, onError: (_) {});

      final destination = _join(tempRoot.path, 'redirected.whl');
      final downloader = HttpAgentRuntimeDownloader(
        redirectAllowed: (uri) => uri.host == '127.0.0.1',
      );
      await expectLater(
        downloader.download(
          Uri.parse('http://127.0.0.1:${server.port}/start'),
          destination,
          expectedSizeBytes: payload.length,
        ),
        throwsRuntimeError(AgentHostErrorCode.runtimeDownloadFailed),
      );
      expect(requestedFile, isFalse);
      expect(File(destination).existsSync(), isFalse);
    });

    test('totalTimeout 超时中止下载并包装为 runtimeDownloadFailed', () async {
      final releaseGate = Completer<void>();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        if (!releaseGate.isCompleted) releaseGate.complete();
        await server.close(force: true);
      });
      server.listen((request) async {
        await releaseGate.future;
        try {
          request.response.add(List<int>.filled(16, 1));
          await request.response.close();
        } catch (_) {}
      }, onError: (_) {});

      final destination = _join(tempRoot.path, 'timeout.whl');
      final downloader = HttpAgentRuntimeDownloader(
        totalTimeout: const Duration(milliseconds: 80),
        connectTimeout: const Duration(seconds: 2),
      );
      await expectLater(
        downloader.download(
          Uri.parse('http://127.0.0.1:${server.port}/slow'),
          destination,
          expectedSizeBytes: 16,
        ),
        throwsRuntimeError(AgentHostErrorCode.runtimeDownloadFailed),
      );
      expect(File(destination).existsSync(), isFalse);
    });
  });
}

final class _Wheel {
  _Wheel({
    required this.distributionVersion,
    required this.runtimeVersion,
    this.seed = 1,
    this.entrySizeBytes = 2048,
    String? metadata,
    List<int>? metadataBytes,
    Set<String> omitKeys = const <String>{},
    List<TestZipEntry> extraZipEntries = const <TestZipEntry>[],
    bool includeUnlisted = true,
  }) {
    distInfo = '$_distName-$distributionVersion.dist-info';
    final allFiles = <String, List<int>>{
      _entryPath: _patternBytes(entrySizeBytes, seed),
      _companionPath: _patternBytes(512, seed + 1),
      _downloadsPath: utf8.encode('{"version":"$distributionVersion","seed":$seed}'),
      '$distInfo/licenses/LICENSE': utf8.encode('MIT License\n\nCopyright\n'),
      '$distInfo/licenses/THIRD_PARTY_NOTICES.md':
          utf8.encode('Third party notices for $distributionVersion\n'),
      '$distInfo/METADATA': metadataBytes ??
          utf8.encode(metadata ?? _metadataText(distributionVersion)),
      _initPath: utf8.encode('# init $distributionVersion seed $seed\n'),
      _resourcesPath: utf8.encode('# resources $distributionVersion\n'),
      _runtimeJsonPath:
          utf8.encode('{"distributionVersion":"$distributionVersion"}\n'),
    };
    final omitPaths = <String>{
      for (final key in omitKeys) _keyToPath(key),
    };
    files = <String, List<int>>{
      for (final entry in allFiles.entries)
        if (!omitPaths.contains(entry.key)) entry.key: entry.value,
    };
    zipBytes = buildTestZip(<TestZipEntry>[
      for (final entry in files.entries) TestZipEntry(entry.key, entry.value),
      if (includeUnlisted) ...<TestZipEntry>[
        TestZipEntry('$distInfo/RECORD', utf8.encode('record')),
        TestZipEntry('$distInfo/WHEEL', utf8.encode('Wheel-Version: 1.0\n')),
        TestZipEntry(
          'deepseek_harness_runtime/extra.py',
          utf8.encode('# unknown code\n'),
        ),
      ],
      ...extraZipEntries,
    ]);
    sha256Hex = _sha256Hex(zipBytes);
  }

  final String distributionVersion;
  final String runtimeVersion;
  final int seed;
  final int entrySizeBytes;
  late final String distInfo;
  late final Map<String, List<int>> files;
  late final Uint8List zipBytes;
  late final String sha256Hex;

  String get fileName => '$_distName-$distributionVersion-py3-none-win_amd64.whl';

  Uri get uri => _officialUri(fileName);

  String _keyToPath(String key) {
    switch (key) {
      case 'entry':
        return _entryPath;
      case 'companion':
        return _companionPath;
      case 'downloads':
        return _downloadsPath;
      case 'license':
        return '$distInfo/licenses/LICENSE';
      case 'notices':
        return '$distInfo/licenses/THIRD_PARTY_NOTICES.md';
      case 'metadata':
        return '$distInfo/METADATA';
      case 'init':
        return _initPath;
      case 'resources':
        return _resourcesPath;
      case 'runtimeJson':
        return _runtimeJsonPath;
      default:
        throw ArgumentError('unknown omit key: $key');
    }
  }
}

AgentRuntimeManifest _manifestFor(
  _Wheel wheel, {
  String? runtimeVersion,
  String registry = 'pypi',
  String indexUrl = 'https://pypi.org/pypi/deepseek-harness-runtime-bin/json',
}) {
  final distInfo = wheel.distInfo;
  final payloadOrder = <String>[
    _entryPath,
    _companionPath,
    _downloadsPath,
    '$distInfo/licenses/LICENSE',
    '$distInfo/licenses/THIRD_PARTY_NOTICES.md',
    '$distInfo/METADATA',
    _initPath,
    _resourcesPath,
    _runtimeJsonPath,
  ];
  String shaOf(String path) => _sha256Hex(wheel.files[path]!);
  return AgentRuntimeManifest.fromJson(<String, Object?>{
    'schemaVersion': 1,
    'distributionVersion': wheel.distributionVersion,
    'runtimeVersion': runtimeVersion ?? wheel.runtimeVersion,
    'platform': 'win',
    'arch': 'x64',
    'artifact': <String, Object?>{
      'kind': 'pypi-wheel',
      'packageName': _packageName,
      'version': wheel.distributionVersion,
      'fileName': wheel.fileName,
      'url': wheel.uri.toString(),
      'sizeBytes': wheel.zipBytes.length,
      'sha256': wheel.sha256Hex,
    },
    'entry': <String, Object?>{
      'path': _entryPath,
      'sizeBytes': wheel.files[_entryPath]!.length,
      'sha256': shaOf(_entryPath),
    },
    'companions': <Object?>[
      <String, Object?>{
        'path': _companionPath,
        'sizeBytes': wheel.files[_companionPath]!.length,
        'sha256': shaOf(_companionPath),
      },
    ],
    'payload': <Object?>[
      for (final path in payloadOrder)
        <String, Object?>{
          'path': path,
          'sizeBytes': wheel.files[path]!.length,
          'sha256': shaOf(path),
        },
    ],
    'unpacked': <String, Object?>{
      'totalBytes':
          payloadOrder.fold<int>(0, (sum, path) => sum + wheel.files[path]!.length),
      'fileCount': payloadOrder.length,
    },
    'licenses': <String, Object?>{
      'expression': 'MIT',
      'licensePath': '$distInfo/licenses/LICENSE',
      'thirdPartyNoticesPath': '$distInfo/licenses/THIRD_PARTY_NOTICES.md',
    },
    'source': <String, Object?>{
      'registry': registry,
      'indexUrl': indexUrl,
      'uploadedAt': '2026-12-15T14:54:30Z',
    },
    'devFallback': <String, Object?>{
      'package': 'dsh',
      'version': '0.3.0-rc.3',
      'profile': 'sdk',
    },
  });
}

RuntimeRelease _releaseFor(
  _Wheel wheel, {
  String? runtimeVersion,
  String? platform,
  String? arch,
  Uri? uri,
  int? sizeBytes,
  String? sha256,
}) {
  return RuntimeRelease(
    runtimeVersion: runtimeVersion ?? wheel.runtimeVersion,
    distributionVersion: wheel.distributionVersion,
    platform: platform ?? 'win',
    arch: arch ?? 'x64',
    uri: uri ?? wheel.uri,
    sizeBytes: sizeBytes ?? wheel.zipBytes.length,
    sha256: sha256 ?? wheel.sha256Hex,
  );
}

String _metadataText(
  String distributionVersion, {
  String name = _packageName,
  String? version,
  String? licenseExpression = 'MIT',
  String? license = 'MIT',
  List<String> classifiers = const <String>['License :: OSI Approved :: MIT License'],
  bool includeName = true,
  bool includeVersion = true,
  bool crlf = false,
}) {
  final lines = <String>[
    if (includeName) 'Name: $name',
    if (includeVersion) 'Version: ${version ?? distributionVersion}',
    if (licenseExpression != null) 'License-Expression: $licenseExpression',
    if (license != null) 'License: $license',
    for (final classifier in classifiers) 'Classifier: $classifier',
    'Summary: Fake runtime',
  ];
  final separator = crlf ? '\r\n' : '\n';
  return '${lines.join(separator)}$separator${separator}Description body.$separator';
}

Uri _officialUri(String fileName) {
  // 真实 files.pythonhosted.org 路径格式：/packages/<2hex>/<2hex>/<60hex>/<file>。
  final digestSegment = '${'0123456789abcdef' * 3}0123456789ab';
  return Uri.parse(
    'https://files.pythonhosted.org/packages/ab/cd/$digestSegment/$fileName',
  );
}

final class _FakeReleaseDownloader implements AgentRuntimeDownloader {
  final Map<String, List<int>> sources = <String, List<int>>{};
  final List<Uri> uris = <Uri>[];
  final List<int> expectedSizes = <int>[];
  int downloadCount = 0;
  Object? failWith;
  Completer<void>? gate;

  void addWheel(_Wheel wheel) {
    sources[wheel.fileName] = wheel.zipBytes;
  }

  @override
  Future<void> download(
    Uri uri,
    String destinationFilePath, {
    required int expectedSizeBytes,
    void Function(int received, int totalBytes)? onProgress,
  }) async {
    downloadCount++;
    uris.add(uri);
    expectedSizes.add(expectedSizeBytes);
    final pending = gate;
    if (pending != null) await pending.future;
    final failure = failWith;
    if (failure != null) throw failure;
    final bytes = sources[uri.pathSegments.last];
    if (bytes == null) {
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeDownloadFailed,
        'no fake source for $uri',
      );
    }
    File(destinationFilePath).writeAsBytesSync(bytes);
    onProgress?.call(0, expectedSizeBytes);
    onProgress?.call(bytes.length ~/ 2, expectedSizeBytes);
    onProgress?.call(bytes.length, expectedSizeBytes);
  }
}

List<int> _patternBytes(int length, int seed) {
  return List<int>.generate(length, (index) => ((index * 13 + seed * 7) % 251) + 1);
}

String _sha256Hex(List<int> bytes) => sha256.convert(bytes).toString();

bool _createDirectoryLink(String linkPath, String targetPath) {
  if (Platform.isWindows) {
    // Windows 下创建 junction 不需要管理员/开发者模式权限。
    final result = Process.runSync(
      'cmd',
      <String>['/c', 'mklink', '/J', linkPath, targetPath],
    );
    return result.exitCode == 0;
  }
  try {
    Link(linkPath).createSync(targetPath);
    return true;
  } catch (_) {
    return false;
  }
}

void _deleteDirectoryLink(String linkPath) {
  if (Platform.isWindows) {
    // rmdir 只移除 junction 重解析点，不会删除目标目录内容。
    Process.runSync('cmd', <String>['/c', 'rmdir', linkPath]);
    return;
  }
  try {
    Link(linkPath).deleteSync();
  } catch (_) {
    // 清理失败不影响测试结论。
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
