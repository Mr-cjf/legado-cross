import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/agent_host/agent_host.dart';
import 'package:legado_cross/services/agent_host/runtime_release_catalog.dart';
import 'package:legado_cross/services/agent_host/runtime_update_backend.dart';
import 'package:legado_cross/services/agent_host/runtime_version_store.dart';
import 'package:legado_cross/services/agent_host/windows_runtime_update_backend.dart';

const String _baselineManifestPath = 'assets/dsh/runtime-manifest.json';
final String _defaultSha = List<String>.filled(64, 'a').join();

late final AgentRuntimeManifest _baseline;
late final Map<String, dynamic> _baselineJson;

// ---------------------------------------------------------------------------
// 错误匹配器
// ---------------------------------------------------------------------------

Matcher _errorCode(AgentHostErrorCode code) => throwsA(
      isA<AgentHostException>().having((error) => error.code, 'code', code),
    );

Matcher get _invalidArgument => _errorCode(AgentHostErrorCode.invalidArgument);
Matcher get _runtimeInstallFailed =>
    _errorCode(AgentHostErrorCode.runtimeInstallFailed);
Matcher get _runtimeVerificationFailed =>
    _errorCode(AgentHostErrorCode.runtimeVerificationFailed);

// ---------------------------------------------------------------------------
// fixture 构造
// ---------------------------------------------------------------------------

String _wheelFileName(String distribution, String platform, String arch) {
  final tag = switch ((platform, arch)) {
    ('win', 'x64') => 'win_amd64',
    ('linux', 'x64') => 'manylinux_2_28_x86_64',
    ('linux', 'arm64') => 'manylinux_2_28_aarch64',
    // 无官方 wheel 映射的 platform/arch：无权被 validate，仅需占位文件名。
    _ => 'unsupported-$platform-$arch',
  };
  return 'deepseek_harness_runtime_bin-$distribution-py3-none-$tag.whl';
}

RuntimeRelease _release(
  String runtimeVersion, {
  String? distributionVersion,
  String platform = 'win',
  String arch = 'x64',
}) {
  final distribution = distributionVersion ?? runtimeVersion;
  final fileName = _wheelFileName(distribution, platform, arch);
  return RuntimeRelease(
    runtimeVersion: runtimeVersion,
    distributionVersion: distribution,
    platform: platform,
    arch: arch,
    uri: Uri.parse('https://files.pythonhosted.org/packages/ab/cd/$fileName'),
    sizeBytes: 1024,
    sha256: _defaultSha,
  );
}

/// 以真实基线为模板，生成 `platform`/`arch`/版本替换后的 manifest。
///
/// 除版本（含 payload/licenses 的 dist-info 目录名）与 artifact 外，其余字段
/// 与基线保持一致，因此能和 [RuntimeVersionStore] 的基线校验对上。
AgentRuntimeManifest _manifestFor(
  RuntimeRelease release, {
  String? artifactFileName,
  String? artifactUrl,
}) {
  final json = (jsonDecode(jsonEncode(_baselineJson)) as Map<String, dynamic>)
      .cast<String, Object?>();
  json['runtimeVersion'] = release.runtimeVersion;
  json['distributionVersion'] = release.distributionVersion;
  json['platform'] = release.platform;
  json['arch'] = release.arch;

  final artifact = Map<String, Object?>.from(json['artifact'] as Map);
  artifact['version'] = release.distributionVersion;
  artifact['fileName'] = artifactFileName ?? release.fileName;
  artifact['url'] = artifactUrl ?? release.uri.toString();
  artifact['sizeBytes'] = release.sizeBytes;
  artifact['sha256'] = release.sha256;
  json['artifact'] = artifact;

  final from = '-${_baseline.distributionVersion}.dist-info';
  final to = '-${release.distributionVersion}.dist-info';
  final payload = <Map<String, Object?>>[
    for (final file in (json['payload'] as List).cast<Map>())
      Map<String, Object?>.from(file),
  ];
  for (final file in payload) {
    file['path'] = (file['path'] as String).replaceAll(from, to);
  }
  json['payload'] = payload;

  final licenses = Map<String, Object?>.from(json['licenses'] as Map);
  licenses['licensePath'] =
      (licenses['licensePath'] as String).replaceAll(from, to);
  licenses['thirdPartyNoticesPath'] =
      (licenses['thirdPartyNoticesPath'] as String).replaceAll(from, to);
  json['licenses'] = licenses;

  return AgentRuntimeManifest.fromJson(json);
}

/// 按 `AgentHostLayout.runtimeDirectory` + `entry.path` 推导期望的本地可执行路径。
String _expectedExecutablePath(
  AgentHostLayout layout,
  AgentRuntimeManifest manifest,
) {
  final separator = Platform.pathSeparator;
  String localize(String path) =>
      path.replaceAll('/', separator).replaceAll(r'\', separator);
  var base = localize(
    layout.runtimeDirectory(
      manifest.platform,
      manifest.arch,
      manifest.runtimeVersion,
    ),
  );
  while (base.length > 1 && base.endsWith(separator)) {
    base = base.substring(0, base.length - separator.length);
  }
  return '$base$separator${localize(manifest.entry.path)}';
}

// ---------------------------------------------------------------------------
// 测试替身
// ---------------------------------------------------------------------------

final class _FakeInstaller implements AgentRuntimeInstaller {
  _FakeInstaller(this.layout);

  final AgentHostLayout layout;
  final Map<String, ResolvedRuntime> installed = <String, ResolvedRuntime>{};
  final List<String> findLog = <String>[];
  int installCalls = 0;

  ResolvedRuntime register(
    AgentRuntimeManifest manifest, {
    AgentRuntimeSource source = AgentRuntimeSource.downloaded,
    AgentRuntimeVerification verification = AgentRuntimeVerification.verified,
    String? platform,
    String? arch,
    String? executablePath,
  }) {
    final runtime = ResolvedRuntime(
      source: source,
      platform: platform ?? manifest.platform,
      arch: arch ?? manifest.arch,
      executablePath: executablePath ?? _expectedExecutablePath(layout, manifest),
      version: manifest.runtimeVersion,
      distributionVersion: manifest.distributionVersion,
      verification: verification,
    );
    installed[manifest.runtimeVersion] = runtime;
    return runtime;
  }

  @override
  Future<ResolvedRuntime?> findInstalled(AgentRuntimeManifest manifest) async {
    findLog.add(manifest.runtimeVersion);
    return installed[manifest.runtimeVersion];
  }

  @override
  Future<void> install(
    AgentRuntimeManifest manifest, {
    void Function(AgentRuntimeInstallProgress progress)? onProgress,
  }) async {
    installCalls++;
    throw UnimplementedError('fake installer does not download');
  }
}

final class _FakeCatalog implements RuntimeReleaseCatalog {
  RuntimeRelease? Function(String platform, String arch, String currentVersion)?
      handler;
  final List<({String platform, String arch, String currentVersion})> calls =
      <({String platform, String arch, String currentVersion})>[];

  @override
  Future<RuntimeRelease?> latest({
    required String platform,
    required String arch,
    required String currentVersion,
  }) async {
    calls.add((platform: platform, arch: arch, currentVersion: currentVersion));
    return handler?.call(platform, arch, currentVersion);
  }
}

final class _StaticLocator implements AgentRuntimeLocator {
  _StaticLocator(this.runtime);

  final ResolvedRuntime? runtime;

  @override
  Future<ResolvedRuntime?> locate() async => runtime;
}

/// 模拟 `DefaultAgentRuntimeLocator` 的「已安装基线」分支：只返回 installer
/// 中已验证的基线 runtime，未注册时返回 null。
final class _InstalledFallback implements AgentRuntimeLocator {
  _InstalledFallback(this.installer, this.version);

  final _FakeInstaller installer;
  final String version;

  @override
  Future<ResolvedRuntime?> locate() async => installer.installed[version];
}

/// 写操作与只读操作共用的测试环境。
final class _Harness {
  _Harness({
    bool baselineInstalled = false,
    AgentRuntimeLocator? fallbackOverride,
    _FakeCatalog? catalog,
  }) : catalog = catalog ?? _FakeCatalog() {
    directory = Directory.systemTemp.createTempSync('legado-win-update-');
    layout = AgentHostLayout(directory.path);
    installer = _FakeInstaller(layout);
    if (baselineInstalled) installer.register(_baseline);
    environment = <String, String>{};
    fallback = fallbackOverride ??
        _InstalledFallback(installer, _baseline.runtimeVersion);
    store = RuntimeVersionStore(
      layout: layout,
      baseline: _baseline,
      installer: installer,
      fallback: fallback,
      environment: environment,
      platform: 'win',
      arch: 'x64',
    );
    backend = WindowsRuntimeUpdateBackend(
      layout: layout,
      baseline: _baseline,
      installer: installer,
      fallback: fallback,
      catalog: this.catalog,
      store: store,
      stageRelease: _stage,
      environment: environment,
    );
  }

  final _FakeCatalog catalog;
  RuntimeReleaseStager? stageOverride;

  late final Directory directory;
  late final AgentHostLayout layout;
  late final _FakeInstaller installer;
  late final Map<String, String> environment;
  late final AgentRuntimeLocator fallback;
  late final RuntimeVersionStore store;
  late final WindowsRuntimeUpdateBackend backend;

  final List<RuntimeRelease> stageCalls = <RuntimeRelease>[];

  String get stateFile => store.stateFile;

  ResolvedRuntime baselineRuntime() =>
      installer.installed[_baseline.runtimeVersion]!;

  Future<AgentRuntimeManifest> _stage(
    RuntimeRelease release, {
    void Function(AgentRuntimeInstallProgress progress)? onProgress,
  }) async {
    stageCalls.add(release);
    final override = stageOverride;
    if (override != null) return override(release, onProgress: onProgress);
    onProgress?.call(
      const AgentRuntimeInstallProgress(
        phase: AgentRuntimeInstallPhase.downloading,
        receivedBytes: 5,
        totalBytes: 10,
      ),
    );
    final manifest = _manifestFor(release);
    installer.register(manifest);
    return manifest;
  }

  void dispose() {
    if (directory.existsSync()) directory.deleteSync(recursive: true);
  }
}

ResolvedRuntime _runtime({
  required AgentRuntimeSource source,
  required AgentRuntimeVerification verification,
  String platform = 'win',
  String arch = 'x64',
  String version = '0.9.0',
  String executablePath = 'C:/runtime/dsh.exe',
}) =>
    ResolvedRuntime(
      source: source,
      platform: platform,
      arch: arch,
      executablePath: executablePath,
      version: version,
      distributionVersion: version == 'unknown' ? null : version,
      verification: verification,
    );

void main() {
  setUpAll(() {
    final raw = File(_baselineManifestPath).readAsStringSync();
    _baselineJson = jsonDecode(raw) as Map<String, dynamic>;
    _baseline = AgentRuntimeManifest.fromJson(
      _baselineJson.cast<String, Object?>(),
    );
  });

  group('check', () {
    test('托管 baseline 有更新时返回 release：只查 catalog，不下载、不改状态', () async {
      final h = _Harness(baselineInstalled: true);
      addTearDown(h.dispose);
      final release = _release('0.4.0');
      h.catalog.handler = (_, _, _) => release;

      final current = await h.backend.locate();
      expect(current, h.baselineRuntime());
      final result = await h.backend.check(current!);
      expect(result, release);

      expect(h.catalog.calls, hasLength(1));
      expect(h.catalog.calls.single.platform, 'win');
      expect(h.catalog.calls.single.arch, 'x64');
      expect(h.catalog.calls.single.currentVersion, _baseline.runtimeVersion);
      expect(h.stageCalls, isEmpty);
      expect(h.installer.findLog, isEmpty);
      expect(File(h.stateFile).existsSync(), isFalse);
      expect(await h.backend.locate(), h.baselineRuntime());
    });

    test('catalog 无更新、同版、更旧或非 win/x64 时返回 null', () async {
      final h = _Harness(baselineInstalled: true);
      addTearDown(h.dispose);
      final current = (await h.backend.locate())!;

      // handler 为 null（无可用更新）。
      expect(await h.backend.check(current), isNull);

      // 同版（runtime/distribution 按 0.3.0-rc.2 / 0.3.0rc2 对应）。
      h.catalog.handler =
          (_, _, _) => _release('0.3.0-rc.2', distributionVersion: '0.3.0rc2');
      expect(await h.backend.check(current), isNull);

      // 更旧。
      h.catalog.handler = (_, _, _) => _release('0.2.0');
      expect(await h.backend.check(current), isNull);

      // 跨平台（linux/x64 不在 Windows 后端受理范围）。
      h.catalog.handler =
          (_, _, _) => _release('0.4.0', platform: 'linux', arch: 'x64');
      expect(await h.backend.check(current), isNull);

      expect(h.catalog.calls, hasLength(4));
      expect(h.stageCalls, isEmpty);
      expect(await h.backend.locate(), h.baselineRuntime());
    });

    test('非托管 current 返回 null 且不查询 catalog', () async {
      final h = _Harness(baselineInstalled: true);
      addTearDown(h.dispose);
      final runtimes = <ResolvedRuntime>[
        _runtime(
          source: AgentRuntimeSource.pathDev,
          verification: AgentRuntimeVerification.unverified,
          version: 'unknown',
        ),
        _runtime(
          source: AgentRuntimeSource.env,
          verification: AgentRuntimeVerification.unverified,
        ),
        _runtime(
          source: AgentRuntimeSource.downloaded,
          verification: AgentRuntimeVerification.unverified,
        ),
        _runtime(
          source: AgentRuntimeSource.downloaded,
          verification: AgentRuntimeVerification.verified,
          platform: 'linux',
        ),
        _runtime(
          source: AgentRuntimeSource.downloaded,
          verification: AgentRuntimeVerification.verified,
          arch: 'arm64',
        ),
      ];
      for (final runtime in runtimes) {
        expect(
          await h.backend.check(runtime),
          isNull,
          reason: '${runtime.source.name}/${runtime.platform}/${runtime.arch}',
        );
      }
      expect(h.catalog.calls, isEmpty);
      expect(h.stageCalls, isEmpty);
    });

    test('check 遇到已过期的 stage 会将其清除', () async {
      final h = _Harness(baselineInstalled: true);
      addTearDown(h.dispose);
      final staged = await h.backend.stage(_release('0.4.0'));

      // 外部把 active 推进到比 staged 更高的 0.5.0。
      final newerManifest = _manifestFor(_release('0.5.0'));
      h.installer.register(newerManifest);
      await h.store.activate(newerManifest);
      final active = (await h.backend.locate())!;
      expect(active.version, '0.5.0');

      final release = _release('0.6.0');
      h.catalog.handler = (_, _, _) => release;
      expect(await h.backend.check(active), release);

      // stage 已被清除：旧候选无法激活。
      await expectLater(h.backend.activate(staged), _invalidArgument);
    });

    test('check 遇到非托管 current 时清除 stage', () async {
      final h = _Harness(baselineInstalled: true);
      addTearDown(h.dispose);
      final staged = await h.backend.stage(_release('0.4.0'));
      final envRuntime = _runtime(
        source: AgentRuntimeSource.env,
        verification: AgentRuntimeVerification.unverified,
      );

      expect(await h.backend.check(envRuntime), isNull);
      await expectLater(h.backend.activate(staged), _invalidArgument);
      expect(File(h.stateFile).existsSync(), isFalse);
    });
  });

  group('stage', () {
    test('stage 更高版本：返回已安装 candidate，记住 stage 但不切换 active', () async {
      final h = _Harness(baselineInstalled: true);
      addTearDown(h.dispose);
      final progress = <AgentRuntimeInstallProgress>[];

      final candidate = await h.backend.stage(
        _release('0.4.0'),
        onProgress: progress.add,
      );

      final manifest = _manifestFor(_release('0.4.0'));
      expect(candidate.source, AgentRuntimeSource.downloaded);
      expect(candidate.verification, AgentRuntimeVerification.verified);
      expect(candidate.platform, 'win');
      expect(candidate.arch, 'x64');
      expect(candidate.version, '0.4.0');
      expect(candidate.distributionVersion, '0.4.0');
      expect(candidate.executablePath, _expectedExecutablePath(h.layout, manifest));
      expect(progress, [
        const AgentRuntimeInstallProgress(
          phase: AgentRuntimeInstallPhase.downloading,
          receivedBytes: 5,
          totalBytes: 10,
        ),
      ]);
      expect(h.stageCalls, hasLength(1));
      expect(h.stageCalls.single.runtimeVersion, '0.4.0');

      // stage 不切换 active。
      expect(File(h.stateFile).existsSync(), isFalse);
      expect(await h.backend.locate(), h.baselineRuntime());
      expect(await h.backend.previous(), isNull);
    });

    test('拒绝非 win/x64 的 release，且不调用 stage', () async {
      final h = _Harness(baselineInstalled: true);
      addTearDown(h.dispose);
      await expectLater(
        h.backend.stage(_release('0.4.0', platform: 'linux', arch: 'x64')),
        _runtimeInstallFailed,
      );
      await expectLater(
        h.backend.stage(_release('0.4.0', arch: 'arm64')),
        _runtimeInstallFailed,
      );
      expect(h.stageCalls, isEmpty);
      expect(File(h.stateFile).existsSync(), isFalse);
    });

    test('拒绝不高于基线的版本（不降级、不同版重装）', () async {
      final h = _Harness(baselineInstalled: true);
      addTearDown(h.dispose);
      await expectLater(
        h.backend.stage(
          _release('0.3.0-rc.2', distributionVersion: '0.3.0rc2'),
        ),
        _runtimeInstallFailed,
      );
      await expectLater(
        h.backend.stage(_release('0.2.0')),
        _runtimeInstallFailed,
      );
      expect(h.stageCalls, isEmpty);
    });

    test('当前已激活更高版本时不接受同版/更旧的 release', () async {
      final h = _Harness(baselineInstalled: true);
      addTearDown(h.dispose);
      final candidate = await h.backend.stage(_release('0.4.0'));
      await h.backend.activate(candidate);
      expect(await h.backend.locate(), candidate);

      await expectLater(
        h.backend.stage(_release('0.4.0')),
        _runtimeInstallFailed,
      );
      await expectLater(
        h.backend.stage(_release('0.3.5')),
        _runtimeInstallFailed,
      );
      expect(h.stageCalls, hasLength(1));
    });

    test('env 来源不允许 stage', () async {
      final h = _Harness(baselineInstalled: true);
      addTearDown(h.dispose);
      final envFile = File(
        '${h.directory.path}${Platform.pathSeparator}dsh.exe',
      )..writeAsStringSync('stub');
      h.environment['LEGADO_DSH_PATH'] = envFile.path;

      await expectLater(
        h.backend.stage(_release('0.4.0')),
        _runtimeInstallFailed,
      );
      expect(h.stageCalls, isEmpty);

      h.environment.remove('LEGADO_DSH_PATH');
      expect(await h.backend.locate(), h.baselineRuntime());
    });

    test('pathDev 来源（经 fallback 定位）不允许 stage', () async {
      const pathDev = ResolvedRuntime(
        source: AgentRuntimeSource.pathDev,
        platform: 'win',
        arch: 'x64',
        executablePath: 'C:/dev/dsh.exe',
        version: 'unknown',
        verification: AgentRuntimeVerification.unverified,
      );
      final h = _Harness(fallbackOverride: _StaticLocator(pathDev));
      addTearDown(h.dispose);
      expect(await h.backend.locate(), pathDev);

      await expectLater(
        h.backend.stage(_release('0.4.0')),
        _runtimeInstallFailed,
      );
      expect(h.stageCalls, isEmpty);
    });

    test('stage 返回的 manifest 与 release 不一致：失败且不保留 stage', () async {
      final h = _Harness(baselineInstalled: true);
      addTearDown(h.dispose);
      h.stageOverride = (release, {onProgress}) async {
        final manifest = _manifestFor(_release('0.4.1'));
        h.installer.register(manifest);
        return manifest;
      };

      await expectLater(
        h.backend.stage(_release('0.4.0')),
        _runtimeVerificationFailed,
      );
      // 未记录 stage。
      await expectLater(
        h.backend.activate(h.baselineRuntime()),
        _invalidArgument,
      );
      expect(File(h.stateFile).existsSync(), isFalse);
    });

    test('stage 后 findInstalled 找不到或非托管：失败且不保留 stage', () async {
      final h = _Harness(baselineInstalled: true);
      addTearDown(h.dispose);

      // 找不到已安装 runtime。
      h.stageOverride = (release, {onProgress}) async => _manifestFor(release);
      await expectLater(
        h.backend.stage(_release('0.4.0')),
        _runtimeVerificationFailed,
      );
      await expectLater(
        h.backend.activate(h.baselineRuntime()),
        _invalidArgument,
      );

      // 安装器返回未验证 runtime。
      h.stageOverride = (release, {onProgress}) async {
        final manifest = _manifestFor(release);
        h.installer.register(
          manifest,
          verification: AgentRuntimeVerification.unverified,
        );
        return manifest;
      };
      await expectLater(
        h.backend.stage(_release('0.4.0')),
        _runtimeVerificationFailed,
      );
      await expectLater(
        h.backend.activate(h.installer.installed['0.4.0']!),
        _invalidArgument,
      );
      expect(File(h.stateFile).existsSync(), isFalse);
    });
  });

  group('activate', () {
    test('candidate 必须与已 stage 一致；成功后切换 active 并清除 stage', () async {
      final h = _Harness(baselineInstalled: true);
      addTearDown(h.dispose);
      final candidate = await h.backend.stage(_release('0.4.0'));

      final stranger = ResolvedRuntime(
        source: candidate.source,
        platform: candidate.platform,
        arch: candidate.arch,
        executablePath: '${candidate.executablePath}.other',
        version: candidate.version,
        distributionVersion: candidate.distributionVersion,
        verification: candidate.verification,
      );
      await expectLater(h.backend.activate(stranger), _invalidArgument);
      expect(await h.backend.locate(), h.baselineRuntime());
      expect(File(h.stateFile).existsSync(), isFalse);

      // 不匹配的 activate 不清除 stage，原 candidate 仍可激活。
      await h.backend.activate(candidate);
      expect(await h.backend.locate(), candidate);
      expect(await h.backend.previous(), h.baselineRuntime());
      // previous 不改变 active。
      expect(await h.backend.locate(), candidate);

      // 成功后 stage 已清除，再次 activate 失败。
      await expectLater(h.backend.activate(candidate), _invalidArgument);
    });

    test('activate 时 findInstalled 复验失败：清除 stage 且 active 不变', () async {
      final h = _Harness(baselineInstalled: true);
      addTearDown(h.dispose);
      final candidate = await h.backend.stage(_release('0.4.0'));

      // 安装物被移除。
      h.installer.installed.remove('0.4.0');
      await expectLater(
        h.backend.activate(candidate),
        _runtimeVerificationFailed,
      );
      expect(await h.backend.locate(), h.baselineRuntime());
      expect(File(h.stateFile).existsSync(), isFalse);

      // stage 已被清除：重新注册后也不能直接激活旧 candidate。
      h.installer.register(_manifestFor(_release('0.4.0')));
      await expectLater(h.backend.activate(candidate), _invalidArgument);
    });

    test('activate 时安装器返回的 runtime 与 candidate 不一致会被拒绝', () async {
      final h = _Harness(baselineInstalled: true);
      addTearDown(h.dispose);
      final candidate = await h.backend.stage(_release('0.4.0'));

      h.installer.register(
        _manifestFor(_release('0.4.0')),
        executablePath: '${candidate.executablePath}.replaced',
      );
      await expectLater(
        h.backend.activate(candidate),
        _runtimeVerificationFailed,
      );
      expect(await h.backend.locate(), h.baselineRuntime());
      expect(File(h.stateFile).existsSync(), isFalse);
    });

    test('store.activate 拒绝候选时：异常为 runtimeVerificationFailed，active 不变', () async {
      final h = _Harness(baselineInstalled: true);
      addTearDown(h.dispose);
      final release = _release('0.4.0');
      // manifest 本身合法（manifest.validate 通过），但与 release 的官方
      // 制品约束不一致（fileName/url 不匹配），store.activate 的基线校验会拒绝。
      h.stageOverride = (r, {onProgress}) async {
        final manifest = _manifestFor(
          release,
          artifactFileName: 'unexpected.whl',
          artifactUrl: 'https://example.com/${release.fileName}',
        );
        h.installer.register(manifest);
        return manifest;
      };

      final candidate = await h.backend.stage(release);
      await expectLater(
        h.backend.activate(candidate),
        _runtimeVerificationFailed,
      );
      expect(await h.backend.locate(), h.baselineRuntime());
      expect(File(h.stateFile).existsSync(), isFalse);
    });

    test('active 已被外部推进到更高版本：旧 stage 过期，activate 拒绝并清除', () async {
      final h = _Harness(baselineInstalled: true);
      addTearDown(h.dispose);
      final candidate = await h.backend.stage(_release('0.4.0'));

      final newerManifest = _manifestFor(_release('0.5.0'));
      h.installer.register(newerManifest);
      await h.store.activate(newerManifest);
      expect((await h.backend.locate())!.version, '0.5.0');

      await expectLater(h.backend.activate(candidate), _invalidArgument);
      expect((await h.backend.locate())!.version, '0.5.0');
      // stage 已清除。
      await expectLater(h.backend.activate(candidate), _invalidArgument);
    });

    test('stage 后来源变为 env：activate 拒绝并清除 stage', () async {
      final h = _Harness(baselineInstalled: true);
      addTearDown(h.dispose);
      final candidate = await h.backend.stage(_release('0.4.0'));

      final envFile = File(
        '${h.directory.path}${Platform.pathSeparator}dsh.exe',
      )..writeAsStringSync('stub');
      h.environment['LEGADO_DSH_PATH'] = envFile.path;

      await expectLater(h.backend.activate(candidate), _invalidArgument);
      expect(File(h.stateFile).existsSync(), isFalse);

      h.environment.remove('LEGADO_DSH_PATH');
      expect(await h.backend.locate(), h.baselineRuntime());
      await expectLater(h.backend.activate(candidate), _invalidArgument);
    });

    test('再次 stage 会替换旧 stage，旧 candidate 不可激活', () async {
      final h = _Harness(baselineInstalled: true);
      addTearDown(h.dispose);
      final c4 = await h.backend.stage(_release('0.4.0'));
      final c5 = await h.backend.stage(_release('0.5.0'));
      expect(
        h.stageCalls.map((release) => release.runtimeVersion).toList(),
        <String>['0.4.0', '0.5.0'],
      );

      await expectLater(h.backend.activate(c4), _invalidArgument);
      expect(File(h.stateFile).existsSync(), isFalse);

      // 旧 candidate 被拒不清除新 stage。
      await h.backend.activate(c5);
      expect(await h.backend.locate(), c5);
      expect(await h.backend.previous(), h.baselineRuntime());
    });
  });

  group('previous / rollback / locate', () {
    test('基线已安装但无状态：locate 基线，previous/rollback 为 null', () async {
      final h = _Harness(baselineInstalled: true);
      addTearDown(h.dispose);
      expect(await h.backend.locate(), h.baselineRuntime());
      expect(await h.backend.previous(), isNull);
      expect(await h.backend.rollback(), isNull);
      expect(File(h.stateFile).existsSync(), isFalse);
    });

    test('激活 0.4.0 后 previous 为 baseline；激活 0.5.0 后 rollback 回 baseline 并清 stage', () async {
      final h = _Harness(baselineInstalled: true);
      addTearDown(h.dispose);
      final c4 = await h.backend.stage(_release('0.4.0'));
      await h.backend.activate(c4);
      expect(await h.backend.locate(), c4);
      expect(await h.backend.previous(), h.baselineRuntime());
      // previous 不改变 active。
      expect(await h.backend.locate(), c4);

      final c5 = await h.backend.stage(_release('0.5.0'));
      expect(await h.backend.rollback(), h.baselineRuntime());
      expect(await h.backend.locate(), h.baselineRuntime());
      expect(await h.backend.previous(), isNull);

      // rollback 清除了 stage。
      await expectLater(h.backend.activate(c5), _invalidArgument);
    });

    test('env 来源下 previous/rollback 返回 null 且不改动持久状态', () async {
      final h = _Harness(baselineInstalled: true);
      addTearDown(h.dispose);
      final c4 = await h.backend.stage(_release('0.4.0'));
      await h.backend.activate(c4);
      expect(await h.backend.previous(), h.baselineRuntime());
      final stateBefore = File(h.stateFile).readAsStringSync();

      final envFile = File(
        '${h.directory.path}${Platform.pathSeparator}dsh.exe',
      )..writeAsStringSync('stub');
      h.environment['LEGADO_DSH_PATH'] = envFile.path;
      final envRuntime = await h.backend.locate();
      expect(envRuntime!.source, AgentRuntimeSource.env);

      expect(await h.backend.previous(), isNull);
      expect(await h.backend.rollback(), isNull);
      expect(File(h.stateFile).readAsStringSync(), stateBefore);

      h.environment.remove('LEGADO_DSH_PATH');
      expect(await h.backend.locate(), c4);
    });

    test('LEGADO_DSH_PATH 无效时 previous/rollback 返回 null 且不改动持久状态', () async {
      final h = _Harness(baselineInstalled: true);
      addTearDown(h.dispose);
      final c4 = await h.backend.stage(_release('0.4.0'));
      await h.backend.activate(c4);
      final stateBefore = File(h.stateFile).readAsStringSync();

      h.environment['LEGADO_DSH_PATH'] =
          '${h.directory.path}${Platform.pathSeparator}missing.exe';
      await expectLater(
        h.backend.locate(),
        _errorCode(AgentHostErrorCode.runtimeEnvironmentPathInvalid),
      );
      expect(await h.backend.previous(), isNull);
      expect(await h.backend.rollback(), isNull);
      expect(File(h.stateFile).readAsStringSync(), stateBefore);

      h.environment.remove('LEGADO_DSH_PATH');
      expect(await h.backend.locate(), c4);
    });

    test('pathDev 来源下 previous/rollback 返回 null 且不产生状态', () async {
      const pathDev = ResolvedRuntime(
        source: AgentRuntimeSource.pathDev,
        platform: 'win',
        arch: 'x64',
        executablePath: 'C:/dev/dsh.exe',
        version: 'unknown',
        verification: AgentRuntimeVerification.unverified,
      );
      final h = _Harness(
        baselineInstalled: true,
        fallbackOverride: _StaticLocator(pathDev),
      );
      addTearDown(h.dispose);
      expect(await h.backend.locate(), pathDev);

      expect(await h.backend.previous(), isNull);
      expect(await h.backend.rollback(), isNull);
      expect(File(h.stateFile).existsSync(), isFalse);
    });

    test('未注入 store 时默认 store 强制 win/x64 且使用注入的 environment', () async {
      final directory = Directory.systemTemp.createTempSync(
        'legado-win-update-default-',
      );
      addTearDown(() {
        if (directory.existsSync()) directory.deleteSync(recursive: true);
      });
      final layout = AgentHostLayout(directory.path);
      final installer = _FakeInstaller(layout);
      final baselineRuntime = installer.register(_baseline);
      final fallback = _InstalledFallback(installer, _baseline.runtimeVersion);
      Future<AgentRuntimeManifest> unusedStager(
        RuntimeRelease release, {
        void Function(AgentRuntimeInstallProgress progress)? onProgress,
      }) async => throw StateError('unused');

      final backend = WindowsRuntimeUpdateBackend(
        layout: layout,
        baseline: _baseline,
        installer: installer,
        fallback: fallback,
        catalog: _FakeCatalog(),
        stageRelease: unusedStager,
        environment: const <String, String>{},
      );
      expect(backend, isA<RuntimeUpdateBackend>());
      expect(backend, isA<AgentRuntimeLocator>());
      expect(backend.isMobile, isFalse);
      expect(await backend.locate(), baselineRuntime);
      expect(await backend.previous(), isNull);
      expect(await backend.rollback(), isNull);

      // environment 注入生效：env 优先于 fallback。
      final envFile = File(
        '${directory.path}${Platform.pathSeparator}dsh.exe',
      )..writeAsStringSync('stub');
      final envBackend = WindowsRuntimeUpdateBackend(
        layout: layout,
        baseline: _baseline,
        installer: installer,
        fallback: fallback,
        catalog: _FakeCatalog(),
        stageRelease: unusedStager,
        environment: <String, String>{'LEGADO_DSH_PATH': envFile.path},
      );
      final located = await envBackend.locate();
      expect(located, isNotNull);
      expect(located!.source, AgentRuntimeSource.env);
      expect(located.executablePath, envFile.path);
    });
  });
}
