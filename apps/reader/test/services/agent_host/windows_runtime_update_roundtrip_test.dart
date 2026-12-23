import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/agent_host/agent_host_errors.dart';
import 'package:legado_cross/services/agent_host/agent_host_layout.dart';
import 'package:legado_cross/services/agent_host/agent_runtime.dart';
import 'package:legado_cross/services/agent_host/runtime_installer_impl.dart';
import 'package:legado_cross/services/agent_host/runtime_locator_impl.dart';
import 'package:legado_cross/services/agent_host/runtime_release_catalog.dart';
import 'package:legado_cross/services/agent_host/runtime_release_installer.dart';
import 'package:legado_cross/services/agent_host/runtime_version_store.dart';
import 'package:legado_cross/services/agent_host/windows_runtime_update_backend.dart';

import 'runtime_test_fixtures.dart';

/// 跨组件离线回归：真实 [WindowsRuntimeUpdateBackend] + 真实
/// [RuntimeVersionStore] + 真实 [RuntimeReleaseInstaller] + 真实
/// [DefaultAgentRuntimeInstaller] / [DefaultAgentRuntimeLocator]。
///
/// 只有 catalog、downloader 与两个版本的小 wheel 夹具是测试假数据；
/// 不联网、不触碰系统安装或真实用户数据目录。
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
const String _pypiIndexUrl =
    'https://pypi.org/pypi/deepseek-harness-runtime-bin/json';

void main() {
  late Directory tempRoot;
  late AgentHostLayout layout;
  late _Wheel baselineWheel;
  late _Wheel candidateWheel;
  late AgentRuntimeManifest baseline;
  late _FakeReleaseDownloader downloader;
  late _FakeCatalog catalog;

  setUp(() {
    tempRoot = Directory.systemTemp.createTempSync('win-update-roundtrip-');
    layout = AgentHostLayout(_join(tempRoot.path, 'agent_host'));
    baselineWheel = _Wheel(
      distributionVersion: '0.3.0rc2',
      runtimeVersion: '0.3.0-rc.2',
      seed: 1,
    );
    candidateWheel = _Wheel(
      distributionVersion: '0.3.0rc3',
      runtimeVersion: '0.3.0-rc.3',
      seed: 2,
    );
    baseline = _manifestFor(baselineWheel);
    downloader = _FakeReleaseDownloader()
      ..addWheel(baselineWheel)
      ..addWheel(candidateWheel);
    catalog = _FakeCatalog()..release = _releaseFor(candidateWheel);
  });

  tearDown(() {
    if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
  });

  String versionDir(String runtimeVersion) =>
      _localize(layout.runtimeDirectory('win', 'x64', runtimeVersion));

  String baselineExecutable() => _join(versionDir('0.3.0-rc.2'), _entryPath);

  String candidateExecutable() => _join(versionDir('0.3.0-rc.3'), _entryPath);

  _Stack newStack() => _Stack(
        layout: layout,
        baseline: baseline,
        downloader: downloader,
        catalog: catalog,
      );

  Future<void> installBaseline() async {
    final installer = DefaultAgentRuntimeInstaller(
      layout: layout,
      manifest: baseline,
      downloader: downloader,
    );
    await installer.install(baseline);
    expect(await installer.findInstalled(baseline), isNotNull);
    for (final entry in baselineWheel.files.entries) {
      expect(
        File(_join(versionDir('0.3.0-rc.2'), entry.key)).readAsBytesSync(),
        entry.value,
        reason: entry.key,
      );
    }
  }

  test('真实组件小 wheel 全链路：baseline 安装→升级→跨启动→previous→rollback→再升级', () async {
    await installBaseline();

    // 首次启动：定位到已安装的 baseline。
    var stack = newStack();
    final initial = await stack.backend.locate();
    expect(initial, isNotNull);
    expect(initial!.source, AgentRuntimeSource.downloaded);
    expect(initial.verification, AgentRuntimeVerification.verified);
    expect(initial.platform, 'win');
    expect(initial.arch, 'x64');
    expect(initial.version, '0.3.0-rc.2');
    expect(initial.distributionVersion, '0.3.0rc2');
    expect(initial.executablePath, baselineExecutable());
    expect(await stack.backend.previous(), isNull);
    expect(await stack.backend.rollback(), isNull);

    // check 只查询 catalog，不下载也不改状态。
    final downloadsBeforeCheck = downloader.downloadCount;
    final release = await stack.backend.check(initial);
    expect(release, isNotNull);
    expect(release!.runtimeVersion, '0.3.0-rc.3');
    expect(release.distributionVersion, '0.3.0rc3');
    expect(release.platform, 'win');
    expect(release.arch, 'x64');
    expect(catalog.calls, hasLength(1));
    expect(catalog.calls.single.platform, 'win');
    expect(catalog.calls.single.arch, 'x64');
    expect(catalog.calls.single.currentVersion, '0.3.0-rc.2');
    expect(downloader.downloadCount, downloadsBeforeCheck);
    expect(File(stack.store.stateFile).existsSync(), isFalse);

    // stage：真实下载/校验/解包落位到新版本目录，但不切换 active。
    final events = <AgentRuntimeInstallProgress>[];
    final candidate = await stack.backend.stage(
      release,
      onProgress: events.add,
    );
    expect(candidate.version, '0.3.0-rc.3');
    expect(candidate.distributionVersion, '0.3.0rc3');
    expect(candidate.source, AgentRuntimeSource.downloaded);
    expect(candidate.verification, AgentRuntimeVerification.verified);
    expect(candidate.platform, 'win');
    expect(candidate.arch, 'x64');
    expect(candidate.executablePath, candidateExecutable());
    for (final entry in candidateWheel.files.entries) {
      expect(
        File(_join(versionDir('0.3.0-rc.3'), entry.key)).readAsBytesSync(),
        entry.value,
        reason: entry.key,
      );
    }
    expect(events.last.phase, AgentRuntimeInstallPhase.completed);
    expect(downloader.downloadCount, downloadsBeforeCheck + 1);
    expect(downloader.uris.last, candidateWheel.uri);
    expect(File(stack.store.stateFile).existsSync(), isFalse);
    final locatedAfterStage = await stack.backend.locate();
    expect(locatedAfterStage, isNotNull);
    expect(locatedAfterStage!.version, '0.3.0-rc.2');
    expect(locatedAfterStage.executablePath, baselineExecutable());

    // activate：切换 active，previous 为 baseline。
    await stack.backend.activate(candidate);
    final active = await stack.backend.locate();
    expect(active, isNotNull);
    expect(active!.version, '0.3.0-rc.3');
    expect(active.distributionVersion, '0.3.0rc3');
    expect(active.executablePath, candidateExecutable());
    expect(File(stack.store.stateFile).existsSync(), isTrue);
    final previousAfterUpgrade = await stack.backend.previous();
    expect(previousAfterUpgrade, isNotNull);
    expect(previousAfterUpgrade!.version, '0.3.0-rc.2');
    expect(previousAfterUpgrade.executablePath, baselineExecutable());

    // 重建全部真实对象（模拟跨启动）。
    stack = newStack();
    final locatedAfterRestart = await stack.backend.locate();
    expect(locatedAfterRestart, isNotNull);
    expect(locatedAfterRestart!.version, '0.3.0-rc.3');
    expect(locatedAfterRestart.executablePath, candidateExecutable());
    expect((await stack.backend.previous())!.version, '0.3.0-rc.2');

    // rollback：回到 baseline。
    final rolledBack = await stack.backend.rollback();
    expect(rolledBack, isNotNull);
    expect(rolledBack!.version, '0.3.0-rc.2');
    expect(rolledBack.executablePath, baselineExecutable());
    final locatedAfterRollback = await stack.backend.locate();
    expect(locatedAfterRollback, isNotNull);
    expect(locatedAfterRollback!.version, '0.3.0-rc.2');
    expect(locatedAfterRollback.executablePath, baselineExecutable());

    // 再次重建：仍为 baseline。
    stack = newStack();
    final restored = await stack.backend.locate();
    expect(restored, isNotNull);
    expect(restored!.version, '0.3.0-rc.2');
    expect(restored.executablePath, baselineExecutable());

    // check 再次发现同一版本；重新 stage 同一版（目录已存在且完好）。
    catalog.calls.clear();
    final releaseAgain = await stack.backend.check(restored);
    expect(releaseAgain, isNotNull);
    expect(releaseAgain!.runtimeVersion, '0.3.0-rc.3');
    expect(catalog.calls.single.currentVersion, '0.3.0-rc.2');

    final snapshotBefore = _treeSnapshot(versionDir('0.3.0-rc.3'));
    final candidateAgain = await stack.backend.stage(releaseAgain);
    expect(candidateAgain.version, '0.3.0-rc.3');
    expect(candidateAgain.distributionVersion, '0.3.0rc3');
    expect(candidateAgain.executablePath, candidateExecutable());
    // 完好目录不得被覆盖或改写。
    expect(_treeSnapshot(versionDir('0.3.0-rc.3')), snapshotBefore);

    await stack.backend.activate(candidateAgain);
    final reactivated = await stack.backend.locate();
    expect(reactivated, isNotNull);
    expect(reactivated!.version, '0.3.0-rc.3');
    expect(reactivated.executablePath, candidateExecutable());
    expect((await stack.backend.previous())!.version, '0.3.0-rc.2');
  });

  test('候选已损坏时重试 stage 被拒绝且不覆盖目录，旧版仍可用', () async {
    await installBaseline();

    var stack = newStack();
    final baselineRuntime = await stack.backend.locate();
    expect(baselineRuntime, isNotNull);
    final release = await stack.backend.check(baselineRuntime!);
    expect(release, isNotNull);
    final candidate = await stack.backend.stage(release!);
    await stack.backend.activate(candidate);
    final activated = await stack.backend.locate();
    expect(activated, isNotNull);
    expect(activated!.version, '0.3.0-rc.3');

    // 损坏候选目录（改动 entry 文件内容）。
    final corrupted = File(candidateExecutable());
    final corruptedBytes = utf8.encode('corrupted candidate bytes');
    corrupted.writeAsBytesSync(corruptedBytes);
    final stateBefore = File(stack.store.stateFile).readAsBytesSync();

    // 重建对象（模拟跨启动）：当前候选损坏，应回退到仍完好的旧版 baseline。
    stack = newStack();
    final located = await stack.backend.locate();
    expect(located, isNotNull);
    expect(located!.version, '0.3.0-rc.2');
    expect(located.distributionVersion, '0.3.0rc2');
    expect(located.source, AgentRuntimeSource.downloaded);
    expect(located.verification, AgentRuntimeVerification.verified);
    expect(located.executablePath, baselineExecutable());

    // check 仍能发现同一版候选。
    final retryRelease = await stack.backend.check(located);
    expect(retryRelease, isNotNull);
    expect(retryRelease!.runtimeVersion, '0.3.0-rc.3');

    final throwsCorruptedExisting = throwsA(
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
              contains('0.3.0-rc.3'),
              contains('existing runtime directory'),
              contains('remove'),
              contains('retry'),
            ),
          ),
    );

    // 第一次重试：拒绝，不覆盖、不删除损坏目录，不改状态，旧版仍可用。
    await expectLater(
      stack.backend.stage(retryRelease),
      throwsCorruptedExisting,
    );
    expect(corrupted.readAsBytesSync(), corruptedBytes);
    expect(
      File(_join(versionDir('0.3.0-rc.3'), _initPath)).existsSync(),
      isTrue,
    );
    expect(File(stack.store.stateFile).readAsBytesSync(), stateBefore);
    final afterFirstRetry = await stack.backend.locate();
    expect(afterFirstRetry, isNotNull);
    expect(afterFirstRetry!.version, '0.3.0-rc.2');
    expect(afterFirstRetry.executablePath, baselineExecutable());

    // 第二次重试：同样拒绝，不覆盖，不改变 active。
    await expectLater(
      stack.backend.stage(retryRelease),
      throwsCorruptedExisting,
    );
    expect(corrupted.readAsBytesSync(), corruptedBytes);
    expect(corrupted.existsSync(), isTrue);
    expect(File(stack.store.stateFile).readAsBytesSync(), stateBefore);
    final afterSecondRetry = await stack.backend.locate();
    expect(afterSecondRetry, isNotNull);
    expect(afterSecondRetry!.version, '0.3.0-rc.2');
    expect(afterSecondRetry.executablePath, baselineExecutable());
    // 实际运行版本已回退到基线（版本下限），不存在更低且不低于基线的回退目标。
    expect(await stack.backend.previous(), isNull);
    expect(await stack.backend.rollback(), isNull);
    final afterFailedRollback = await stack.backend.locate();
    expect(afterFailedRollback, isNotNull);
    expect(afterFailedRollback!.version, '0.3.0-rc.2');
    expect(afterFailedRollback.executablePath, baselineExecutable());
    expect(File(stack.store.stateFile).readAsBytesSync(), stateBefore);
  });
}

/// 每次构造一套全新的真实组件（模拟一次新的 App 启动）。
final class _Stack {
  _Stack({
    required AgentHostLayout layout,
    required AgentRuntimeManifest baseline,
    required AgentRuntimeDownloader downloader,
    required RuntimeReleaseCatalog catalog,
  }) {
    installer = DefaultAgentRuntimeInstaller(
      layout: layout,
      manifest: baseline,
      downloader: downloader,
    );
    fallback = DefaultAgentRuntimeLocator(
      manifest: baseline,
      installer: installer,
      platform: 'win',
      arch: 'x64',
      environment: const <String, String>{},
      resolvedPathDsh: null,
    );
    store = RuntimeVersionStore(
      layout: layout,
      baseline: baseline,
      installer: installer,
      fallback: fallback,
      environment: const <String, String>{},
      platform: 'win',
      arch: 'x64',
    );
    releaseInstaller = RuntimeReleaseInstaller(
      layout: layout,
      baseline: baseline,
      downloader: downloader,
    );
    backend = WindowsRuntimeUpdateBackend(
      layout: layout,
      baseline: baseline,
      installer: installer,
      fallback: fallback,
      catalog: catalog,
      store: store,
      releaseInstaller: releaseInstaller,
    );
  }

  late final DefaultAgentRuntimeInstaller installer;
  late final DefaultAgentRuntimeLocator fallback;
  late final RuntimeVersionStore store;
  late final RuntimeReleaseInstaller releaseInstaller;
  late final WindowsRuntimeUpdateBackend backend;
}

final class _FakeCatalog implements RuntimeReleaseCatalog {
  RuntimeRelease? release;
  final List<({String platform, String arch, String currentVersion})> calls =
      <({String platform, String arch, String currentVersion})>[];

  @override
  Future<RuntimeRelease?> latest({
    required String platform,
    required String arch,
    required String currentVersion,
  }) async {
    calls.add((platform: platform, arch: arch, currentVersion: currentVersion));
    return release;
  }
}

final class _FakeReleaseDownloader implements AgentRuntimeDownloader {
  final Map<String, List<int>> sources = <String, List<int>>{};
  final List<Uri> uris = <Uri>[];
  int downloadCount = 0;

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
    final bytes = sources[uri.pathSegments.last];
    if (bytes == null) {
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeDownloadFailed,
        'no fake source for $uri',
      );
    }
    File(destinationFilePath).writeAsBytesSync(bytes);
    onProgress?.call(0, expectedSizeBytes);
    onProgress?.call(bytes.length, expectedSizeBytes);
  }
}

/// 小尺寸合法 wheel 夹具（结构同 runtime_release_installer_test）。
final class _Wheel {
  _Wheel({
    required this.distributionVersion,
    required this.runtimeVersion,
    this.seed = 1,
  }) {
    distInfo = '$_distName-$distributionVersion.dist-info';
    files = <String, List<int>>{
      _entryPath: _patternBytes(2048, seed),
      _companionPath: _patternBytes(512, seed + 1),
      _downloadsPath:
          utf8.encode('{"version":"$distributionVersion","seed":$seed}'),
      '$distInfo/licenses/LICENSE': utf8.encode('MIT License\n\nCopyright\n'),
      '$distInfo/licenses/THIRD_PARTY_NOTICES.md':
          utf8.encode('Third party notices for $distributionVersion\n'),
      '$distInfo/METADATA': utf8.encode(_metadataText(distributionVersion)),
      _initPath: utf8.encode('# init $distributionVersion seed $seed\n'),
      _resourcesPath: utf8.encode('# resources $distributionVersion\n'),
      _runtimeJsonPath:
          utf8.encode('{"distributionVersion":"$distributionVersion"}\n'),
    };
    zipBytes = buildTestZip(<TestZipEntry>[
      for (final entry in files.entries) TestZipEntry(entry.key, entry.value),
      TestZipEntry('$distInfo/RECORD', utf8.encode('record')),
      TestZipEntry('$distInfo/WHEEL', utf8.encode('Wheel-Version: 1.0\n')),
      TestZipEntry(
        'deepseek_harness_runtime/extra.py',
        utf8.encode('# unknown code\n'),
      ),
    ]);
    sha256Hex = _sha256Hex(zipBytes);
  }

  final String distributionVersion;
  final String runtimeVersion;
  final int seed;
  late final String distInfo;
  late final Map<String, List<int>> files;
  late final Uint8List zipBytes;
  late final String sha256Hex;

  String get fileName =>
      '$_distName-$distributionVersion-py3-none-win_amd64.whl';

  Uri get uri => _officialUri(fileName);
}

AgentRuntimeManifest _manifestFor(_Wheel wheel) {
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
    'runtimeVersion': wheel.runtimeVersion,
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
      'totalBytes': payloadOrder.fold<int>(
        0,
        (sum, path) => sum + wheel.files[path]!.length,
      ),
      'fileCount': payloadOrder.length,
    },
    'licenses': <String, Object?>{
      'expression': 'MIT',
      'licensePath': '$distInfo/licenses/LICENSE',
      'thirdPartyNoticesPath': '$distInfo/licenses/THIRD_PARTY_NOTICES.md',
    },
    'source': <String, Object?>{
      'registry': 'pypi',
      'indexUrl': _pypiIndexUrl,
      'uploadedAt': '2026-12-15T14:54:30Z',
    },
    'devFallback': <String, Object?>{
      'package': 'dsh',
      'version': '0.3.0-rc.3',
      'profile': 'sdk',
    },
  });
}

RuntimeRelease _releaseFor(_Wheel wheel) {
  return RuntimeRelease(
    runtimeVersion: wheel.runtimeVersion,
    distributionVersion: wheel.distributionVersion,
    platform: 'win',
    arch: 'x64',
    uri: wheel.uri,
    sizeBytes: wheel.zipBytes.length,
    sha256: wheel.sha256Hex,
  );
}

String _metadataText(String distributionVersion) {
  final lines = <String>[
    'Name: $_packageName',
    'Version: $distributionVersion',
    'License-Expression: MIT',
    'License: MIT',
    'Classifier: License :: OSI Approved :: MIT License',
    'Summary: Fake runtime',
  ];
  return '${lines.join('\n')}\n\nDescription body.\n';
}

Uri _officialUri(String fileName) {
  return Uri.parse(
    'https://files.pythonhosted.org/packages/ab/cd/'
    '${'0123456789abcdef' * 3}0123456789ab/$fileName',
  );
}

List<int> _patternBytes(int length, int seed) {
  return List<int>.generate(
    length,
    (index) => ((index * 13 + seed * 7) % 251) + 1,
  );
}

String _sha256Hex(List<int> bytes) => sha256.convert(bytes).toString();

String _join(String base, String relative) =>
    '$base${Platform.pathSeparator}'
    '${relative.replaceAll('/', Platform.pathSeparator)}';

String _localize(String slashPath) =>
    slashPath.replaceAll('/', Platform.pathSeparator);

/// 记录目录树的相对路径 → 内容 sha256 + 修改时间，用于确认完好目录未被覆盖。
Map<String, String> _treeSnapshot(String root) {
  final directory = Directory(root);
  final files = directory
      .listSync(recursive: true)
      .whereType<File>()
      .toList()
    ..sort((a, b) => a.path.compareTo(b.path));
  return <String, String>{
    for (final file in files)
      file.path.substring(directory.path.length + 1):
          '${_sha256Hex(file.readAsBytesSync())}'
              '@${file.lastModifiedSync().microsecondsSinceEpoch}',
  };
}
