import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/agent_host/agent_host.dart';
import 'package:legado_cross/services/agent_host/android_dsh_state.dart';
import 'package:legado_cross/services/agent_host/android_embedded_runtime_backend.dart';
import 'package:legado_cross/services/agent_host/runtime_update_backend.dart';

final String _integrityA = 'sha512-${base64Encode(List<int>.filled(64, 1))}';
final String _integrityB = 'sha512-${base64Encode(List<int>.filled(64, 2))}';

RuntimeRelease _release(String version, {String? integrity}) =>
    RuntimeRelease.androidNpm(version: version, integrity: integrity ?? _integrityA);

RuntimeRelease _foreignRelease() => RuntimeRelease(
  runtimeVersion: '0.5.0',
  distributionVersion: '0.5.0',
  platform: 'ios',
  arch: 'js',
  uri: Uri.parse('https://example.com/dsh-0.5.0.tgz'),
  sizeBytes: 0,
  sha256: '',
  unpackedBytes: 0,
  npmIntegrity: _integrityA,
);

/// 假的官方 JS 包管理：用真实临时目录里的入口文件模拟已安装/损坏，pin 含 integrity。
final class _FakeAndroidDshPackages implements AndroidDshPackages {
  _FakeAndroidDshPackages(this.layout);

  final AgentHostLayout layout;

  RuntimeRelease baselineRelease = _release('0.4.0');
  RuntimeRelease? latestRelease;
  Object? baselineError;
  Object? latestError;
  Object? installError;
  bool findThrows = false;
  int findThrowCount = 0;
  bool findReturnsNull = false;
  ResolvedRuntime Function(RuntimeRelease release)? installResult;
  Completer<void>? installGate;

  int baselineCalls = 0;
  final List<String> latestCurrentVersions = <String>[];
  final List<RuntimeRelease> installCalls = <RuntimeRelease>[];
  final List<AgentRuntimeInstallPhase> installProgress =
      <AgentRuntimeInstallPhase>[];
  final Map<String, RuntimeRelease> installedPins = <String, RuntimeRelease>{};
  final Set<String> brokenVersions = <String>{};

  String entryPath(RuntimeRelease release) =>
      '${layout.runtimeDirectory('android', 'js', release.runtimeVersion)}/bin/dsh.js';

  ResolvedRuntime resolvedFor(RuntimeRelease release) => ResolvedRuntime(
    source: AgentRuntimeSource.downloaded,
    platform: 'android',
    arch: 'js',
    executablePath: entryPath(release),
    version: release.runtimeVersion,
    distributionVersion: release.distributionVersion,
    verification: AgentRuntimeVerification.verified,
  );

  @override
  Future<RuntimeRelease> baseline() async {
    baselineCalls++;
    final error = baselineError;
    if (error != null) throw error;
    return baselineRelease;
  }

  @override
  Future<RuntimeRelease?> latest(String currentVersion) async {
    latestCurrentVersions.add(currentVersion);
    final error = latestError;
    if (error != null) throw error;
    return latestRelease;
  }

  @override
  Future<ResolvedRuntime?> findInstalled(RuntimeRelease release) async {
    if (findThrows) throw StateError('findInstalled failed');
    if (findThrowCount > 0) {
      findThrowCount--;
      throw StateError('findInstalled failed');
    }
    if (findReturnsNull) return null;
    if (brokenVersions.contains(release.runtimeVersion)) return null;
    if (installedPins[release.runtimeVersion] != release) return null;
    if (!File(entryPath(release)).existsSync()) return null;
    return resolvedFor(release);
  }

  @override
  Future<ResolvedRuntime> install(
    RuntimeRelease release, {
    void Function(AgentRuntimeInstallProgress progress)? onProgress,
  }) async {
    installCalls.add(release);
    onProgress?.call(
      const AgentRuntimeInstallProgress(
        phase: AgentRuntimeInstallPhase.downloading,
        receivedBytes: 0,
        totalBytes: 16,
      ),
    );
    installProgress.add(AgentRuntimeInstallPhase.downloading);
    final gate = installGate;
    if (gate != null) await gate.future;
    final error = installError;
    if (error != null) throw error;
    final entry = File(entryPath(release));
    entry.parent.createSync(recursive: true);
    entry.writeAsStringSync('// dsh ${release.runtimeVersion}\n');
    installedPins[release.runtimeVersion] = release;
    brokenVersions.remove(release.runtimeVersion);
    installProgress.add(AgentRuntimeInstallPhase.completed);
    onProgress?.call(
      const AgentRuntimeInstallProgress(
        phase: AgentRuntimeInstallPhase.completed,
      ),
    );
    final override = installResult;
    return override == null ? resolvedFor(release) : override(release);
  }
}

final class _Harness {
  _Harness() {
    root = Directory.systemTemp.createTempSync('android_dsh_backend_test_');
    layout = AgentHostLayout(root.path);
    packages = _FakeAndroidDshPackages(layout);
  }

  late final Directory root;
  late final AgentHostLayout layout;
  late final _FakeAndroidDshPackages packages;

  void dispose() {
    try {
      root.deleteSync(recursive: true);
    } on FileSystemException {
      // 测试清理尽力而为。
    }
  }

  AndroidDshStateStore store({void Function(String phase)? onWritePhase}) =>
      AndroidDshStateStore(layout: layout, onWritePhase: onWritePhase);

  AndroidEmbeddedRuntimeBackend backend({
    void Function(String phase)? onWritePhase,
  }) => AndroidEmbeddedRuntimeBackend(
    layout: layout,
    packages: packages,
    stateStore: store(onWritePhase: onWritePhase),
  );

  String get stateFile => '${layout.runtimesDirectory}/android-js/active.json';

  String get backupFile => '$stateFile.bak';

  Future<AndroidDshState> readState() => store().read();

  Future<void> writeState(
    AndroidDshState state, {
    bool mirrorBackup = false,
  }) => store().write(state, operation: 'test', mirrorBackup: mirrorBackup);

  ResolvedRuntime resolved(
    RuntimeRelease release, {
    AgentRuntimeSource source = AgentRuntimeSource.downloaded,
    AgentRuntimeVerification verification = AgentRuntimeVerification.verified,
    String platform = 'android',
    String arch = 'js',
    String? executablePath,
    String? version,
    String? distributionVersion,
  }) => ResolvedRuntime(
    source: source,
    platform: platform,
    arch: arch,
    executablePath: executablePath ?? packages.entryPath(release),
    version: version ?? release.runtimeVersion,
    distributionVersion: distributionVersion ?? release.distributionVersion,
    verification: verification,
  );

  List<FileSystemEntity> leftovers() {
    final directory = Directory('${layout.runtimesDirectory}/android-js');
    if (!directory.existsSync()) return const <FileSystemEntity>[];
    return directory
        .listSync()
        .where((entity) => entity.path.endsWith('.tmp') || entity.path.endsWith('.old'))
        .toList();
  }
}

Matcher _throwsCode(AgentHostErrorCode code) =>
    throwsA(isA<AgentHostException>().having((e) => e.code, 'code', code));

void main() {
  group('AndroidEmbeddedRuntimeBackend 接口', () {
    test('实现 EmbeddedAndroidRuntime、不实现 MobileRuntimeBackend 且 isMobile 为 true', () {
      final h = _Harness();
      addTearDown(h.dispose);
      final backend = h.backend();
      expect(backend, isA<EmbeddedAndroidRuntime>());
      expect(backend, isA<RuntimeUpdateBackend>());
      expect(backend, isNot(isA<MobileRuntimeBackend>()));
      expect(backend.isMobile, isTrue);
    });

    test('locate 与 ensureInstalled 等价且不触碰配对文件', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final backend = h.backend();
      final first = await backend.locate();
      final second = await backend.ensureInstalled();
      expect(first, isNotNull);
      expect(second, first);
      expect(
        File('${h.layout.rootDirectory}/mobile-pairing.v1.json').existsSync(),
        isFalse,
      );
      expect(h.packages.installCalls, hasLength(1));
    });
  });

  group('空状态首装与离线重开', () {
    test('locate 空状态安装基线并写入 active.json，带进度回调', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final backend = h.backend();
      final progress = <AgentRuntimeInstallPhase>[];
      final runtime = await backend.ensureInstalled(
        onProgress: (p) => progress.add(p.phase),
      );
      final baseline = _release('0.4.0');
      expect(runtime.version, '0.4.0');
      expect(runtime.distributionVersion, '0.4.0');
      expect(runtime.source, AgentRuntimeSource.downloaded);
      expect(runtime.verification, AgentRuntimeVerification.verified);
      expect(runtime.platform, 'android');
      expect(runtime.arch, 'js');
      expect(runtime.executablePath, h.packages.entryPath(baseline));
      expect(progress, [
        AgentRuntimeInstallPhase.downloading,
        AgentRuntimeInstallPhase.completed,
      ]);
      expect(h.packages.installCalls, [baseline]);
      expect(h.packages.baselineCalls, 1);
      expect(h.packages.latestCurrentVersions, isEmpty);

      final state = await h.readState();
      expect(state.current, baseline);
      expect(state.previous, isNull);
      expect(File(h.stateFile).existsSync(), isTrue);
      expect(h.leftovers(), isEmpty);
      final directory = Directory('${h.layout.runtimesDirectory}/android-js');
      expect(
        directory
            .listSync()
            .map((e) => e.path.split(Platform.pathSeparator).last)
            .toSet(),
        containsAll(<String>['active.json', 'active.json.bak', '0.4.0']),
      );
      expect(
        File(h.backupFile).readAsStringSync(),
        File(h.stateFile).readAsStringSync(),
      );

      final again = await backend.locate();
      expect(again, runtime);
      expect(h.packages.installCalls, hasLength(1));
      expect(h.packages.baselineCalls, 1);
    });

    test('离线重开：新实例直接复用已装基线，不再查询 baseline/latest', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final first = await h.backend().locate();
      final stateBytes = File(h.stateFile).readAsStringSync();
      final reopened = AndroidEmbeddedRuntimeBackend(
        layout: h.layout,
        packages: h.packages,
      );
      final runtime = await reopened.locate();
      expect(runtime, first);
      expect(h.packages.installCalls, hasLength(1));
      expect(h.packages.baselineCalls, 1);
      expect(h.packages.latestCurrentVersions, isEmpty);
      expect(File(h.stateFile).readAsStringSync(), stateBytes);
      expect(File(h.backupFile).readAsStringSync(), stateBytes);
    });

    test('空状态但基线已安装：只补写状态不重装', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      await h.packages.install(_release('0.4.0'));
      h.packages.installCalls.clear();
      final runtime = await h.backend().locate();
      expect(runtime!.version, '0.4.0');
      expect(h.packages.installCalls, isEmpty);
      expect((await h.readState()).current, _release('0.4.0'));
    });

    test('首装失败不写状态，可重试；非 AgentHost 异常包装为 runtimeInstallFailed', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final backend = h.backend();
      h.packages.installError = AgentRuntimeException(
        AgentHostErrorCode.runtimeDownloadFailed,
        'download failed',
      );
      await expectLater(
        backend.locate(),
        _throwsCode(AgentHostErrorCode.runtimeDownloadFailed),
      );
      expect(File(h.stateFile).existsSync(), isFalse);
      expect((await h.readState()).isEmpty, isTrue);

      h.packages.installError = StateError('io boom');
      await expectLater(
        backend.locate(),
        throwsA(
          isA<AgentRuntimeException>()
              .having((e) => e.code, 'code', AgentHostErrorCode.runtimeInstallFailed)
              .having((e) => e.cause, 'cause', isA<StateError>()),
        ),
      );
      expect((await h.readState()).isEmpty, isTrue);

      h.packages.installError = null;
      final runtime = await backend.locate();
      expect(runtime!.version, '0.4.0');
      expect((await h.readState()).current, _release('0.4.0'));
    });

    test('基线非法或抛错时首装失败且不写状态', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      h.packages.baselineRelease = RuntimeRelease.androidNpm(
        version: '0.4.0',
        integrity: 'sha512-bad',
      );
      await expectLater(
        h.backend().locate(),
        _throwsCode(AgentHostErrorCode.runtimeVerificationFailed),
      );
      h.packages.baselineRelease = _foreignRelease();
      await expectLater(
        h.backend().locate(),
        _throwsCode(AgentHostErrorCode.runtimeVerificationFailed),
      );
      expect(h.packages.installCalls, isEmpty);
      expect((await h.readState()).isEmpty, isTrue);

      h.packages.baselineRelease = _release('0.4.0');
      h.packages.baselineError = AgentRuntimeException(
        AgentHostErrorCode.runtimeDownloadFailed,
        'offline baseline',
      );
      await expectLater(
        h.backend().locate(),
        throwsA(
          isA<AgentHostException>()
              .having((e) => e.code, 'code', AgentHostErrorCode.runtimeDownloadFailed)
              .having((e) => e.message, 'message', 'offline baseline'),
        ),
      );
      h.packages.baselineError = StateError('boom');
      await expectLater(
        h.backend().locate(),
        _throwsCode(AgentHostErrorCode.runtimeInstallFailed),
      );
      expect(h.packages.installCalls, isEmpty);
      expect((await h.readState()).isEmpty, isTrue);
    });

    test('首装状态写入未确认时抛 RuntimeStateUnconfirmedException，重试不再下载', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      var corrupt = true;
      final backend = h.backend(
        onWritePhase: (phase) {
          if (corrupt && phase == 'afterPrimarySwap') {
            File(h.stateFile).writeAsStringSync('garbage');
            File(h.backupFile).deleteSync();
          }
        },
      );
      await expectLater(
        backend.locate(),
        throwsA(
          isA<RuntimeStateUnconfirmedException>().having(
            (e) => e.code,
            'code',
            AgentHostErrorCode.runtimeUnavailable,
          ),
        ),
      );
      expect(h.packages.installCalls, hasLength(1));
      File(h.stateFile).deleteSync();
      corrupt = false;
      final runtime = await backend.locate();
      expect(runtime!.version, '0.4.0');
      expect(h.packages.installCalls, hasLength(1));
      expect((await h.readState()).current, _release('0.4.0'));
    });

    test('locate 失败消息不含配对/伴侣字样', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      h.packages.installError = AgentRuntimeException(
        AgentHostErrorCode.runtimeDownloadFailed,
        'download failed',
      );
      try {
        await h.backend().locate();
        fail('expected error');
      } on AgentHostException catch (error) {
        expect(error.message, isNot(contains('配对')));
        expect(error.message, isNot(contains('伴侣')));
        expect(error.message, isNot(contains('pair')));
      }
    });
  });

  group('install 返回形状与入口校验', () {
    test('install 返回的运行时形状不符一律拒绝且不写状态', () async {
      final cases = <String, ResolvedRuntime Function(_Harness h, RuntimeRelease r)>{
        'source env': (h, r) => h.resolved(r, source: AgentRuntimeSource.env),
        'source pathDev': (h, r) => h.resolved(r, source: AgentRuntimeSource.pathDev),
        'verification unverified': (h, r) =>
            h.resolved(r, verification: AgentRuntimeVerification.unverified),
        'platform win': (h, r) =>
            h.resolved(r, platform: 'win', arch: 'x64'),
        'platform windows': (h, r) =>
            h.resolved(r, platform: 'windows', arch: 'x64'),
        'arch x64': (h, r) => h.resolved(r, arch: 'x64'),
        'version mismatch': (h, r) => h.resolved(r, version: '0.3.0'),
        'distribution mismatch': (h, r) =>
            h.resolved(r, distributionVersion: '0.4.1'),
        'entry outside version dir': (h, r) => h.resolved(
          r,
          executablePath: '${h.layout.runtimesDirectory}/android-js/0.5.0/bin/dsh.js',
        ),
        'entry prefix sibling': (h, r) => h.resolved(
          r,
          executablePath:
              '${h.layout.runtimeDirectory('android', 'js', r.runtimeVersion)}-evil/bin/dsh.js',
        ),
        'entry parent traversal': (h, r) => h.resolved(
          r,
          executablePath:
              '${h.layout.runtimeDirectory('android', 'js', r.runtimeVersion)}/../0.3.0/bin/dsh.js',
        ),
        'entry normalized traversal': (h, r) => h.resolved(
          r,
          executablePath:
              '${h.layout.runtimeDirectory('android', 'js', r.runtimeVersion)}/bin/../bin/dsh.js',
        ),
        'entry relative': (h, r) =>
            h.resolved(r, executablePath: 'runtimes/android-js/0.4.0/bin/dsh.js'),
        'entry control char': (h, r) => h.resolved(
          r,
          executablePath:
              '${h.layout.runtimeDirectory('android', 'js', r.runtimeVersion)}/bin/dsh.js\n',
        ),
        'entry is root dir': (h, r) => h.resolved(
          r,
          executablePath:
              h.layout.runtimeDirectory('android', 'js', r.runtimeVersion),
        ),
        'entry other root': (h, r) => h.resolved(
          r,
          executablePath: '${h.layout.rootDirectory}/other/0.4.0/bin/dsh.js',
        ),
        'entry windows separators escape': (h, r) => h.resolved(
          r,
          executablePath:
              '${h.layout.runtimeDirectory('android', 'js', r.runtimeVersion)}\\..\\0.3.0\\bin\\dsh.js',
        ),
      };
      for (final entry in cases.entries) {
        final h = _Harness();
        addTearDown(h.dispose);
        h.packages.installResult = (r) => entry.value(h, r);
        await expectLater(
          h.backend().locate(),
          _throwsCode(AgentHostErrorCode.runtimeVerificationFailed),
          reason: entry.key,
        );
        expect(File(h.stateFile).existsSync(), isFalse, reason: entry.key);
        expect((await h.readState()).isEmpty, isTrue, reason: entry.key);
      }
    });

    test('install 成功但复核 findInstalled 失败时拒绝且不写状态', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      h.packages.findReturnsNull = true;
      await expectLater(
        h.backend().locate(),
        _throwsCode(AgentHostErrorCode.runtimeVerificationFailed),
      );
      expect(File(h.stateFile).existsSync(), isFalse);
    });

    test('允许 runtimeDirectory 下的嵌套入口路径', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      h.packages.installResult = (r) => h.resolved(
        r,
        executablePath:
            '${h.layout.runtimeDirectory('android', 'js', r.runtimeVersion)}/lib/node_modules/@deepseek-ai/dsh/bin/dsh.js',
      );
      final runtime = await h.backend().locate();
      expect(runtime!.version, '0.4.0');
    });
  });

  group('当前 pin 验证损坏与修复', () {
    test('当前 pin 验证失败时仅允许同 pin 修复，不降级不回退基线', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final backend = h.backend();
      await backend.locate();
      await backend.activate(await backend.stage(_release('0.5.0')));
      h.packages.installCalls.clear();
      h.packages.baselineCalls = 0;
      h.packages.latestCurrentVersions.clear();

      h.packages.brokenVersions.add('0.5.0');
      final repaired = await backend.locate();
      expect(repaired!.version, '0.5.0');
      expect(h.packages.installCalls, [_release('0.5.0')]);
      expect(h.packages.baselineCalls, 0);
      expect(h.packages.latestCurrentVersions, isEmpty);
      final state = await h.readState();
      expect(state.current, _release('0.5.0'));
      expect(state.previous, _release('0.4.0'));
    });

    test('当前 pin 修复失败时状态不变且不降级', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final backend = h.backend();
      await backend.locate();
      await backend.activate(await backend.stage(_release('0.5.0')));
      h.packages.brokenVersions.add('0.5.0');
      h.packages.installError = AgentRuntimeException(
        AgentHostErrorCode.runtimeDownloadFailed,
        'offline',
      );
      await expectLater(
        backend.locate(),
        _throwsCode(AgentHostErrorCode.runtimeDownloadFailed),
      );
      final state = await h.readState();
      expect(state.current, _release('0.5.0'));
      expect(state.previous, _release('0.4.0'));
    });

    test('findInstalled 抛错视为验证失败，按同 pin 修复', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final backend = h.backend();
      await backend.locate();
      h.packages.installCalls.clear();
      h.packages.findThrowCount = 1;
      final repaired = await backend.locate();
      expect(repaired!.version, '0.4.0');
      expect(h.packages.installCalls, [_release('0.4.0')]);
    });

    test('修复返回错误形状时拒绝且不改状态', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final backend = h.backend();
      await backend.locate();
      h.packages.brokenVersions.add('0.4.0');
      h.packages.installResult = (r) => h.resolved(r, source: AgentRuntimeSource.env);
      await expectLater(
        backend.locate(),
        _throwsCode(AgentHostErrorCode.runtimeVerificationFailed),
      );
      final state = await h.readState();
      expect(state.current, _release('0.4.0'));
      expect(state.previous, isNull);
    });

    test('状态 pin 优先于基线：按 pin 安装而不是改用基线', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      await h.writeState(AndroidDshState(current: _release('0.3.0')));
      final runtime = await h.backend().locate();
      expect(runtime!.version, '0.3.0');
      expect(h.packages.installCalls, [_release('0.3.0')]);
      expect(h.packages.baselineCalls, 0);
      expect(h.packages.latestCurrentVersions, isEmpty);
      expect((await h.readState()).current, _release('0.3.0'));
    });

    test('同版本不同 integrity 的 pin 不被视为已安装，按 pin 重装', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      await h.packages.install(_release('0.5.0'));
      h.packages.installCalls.clear();
      final pin = _release('0.5.0', integrity: _integrityB);
      await h.writeState(AndroidDshState(current: pin));
      final runtime = await h.backend().locate();
      expect(runtime!.version, '0.5.0');
      expect(h.packages.installCalls, [pin]);
      expect((await h.readState()).current, pin);
    });
  });

  group('check 更新检查', () {
    test('check 只接受更新的 androidNpm release，拒绝降级与 stable -> rc', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final backend = h.backend();
      final current = (await backend.locate())!;
      h.packages.latestRelease = null;
      expect(await backend.check(current), isNull);
      expect(h.packages.latestCurrentVersions, ['0.4.0']);

      for (final version in ['0.4.0', '0.3.0', '0.4.0-rc.1', '0.5.0-rc.1', '0.5.0-rc.2']) {
        h.packages.latestRelease = _release(version);
        expect(await backend.check(current), isNull, reason: version);
      }
      h.packages.latestRelease = _release('0.5.0');
      expect(await backend.check(current), _release('0.5.0'));
      expect(h.packages.installCalls, [_release('0.4.0')]);
      expect((await h.readState()).current, _release('0.4.0'));
    });

    test('check 对 rc 当前版本允许更高 rc 与转正，拒绝同版本与降级', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      h.packages.baselineRelease = _release('0.5.0-rc.1');
      final backend = h.backend();
      final current = (await backend.locate())!;
      expect(current.version, '0.5.0-rc.1');

      h.packages.latestRelease = _release('0.5.0-rc.2');
      expect(await backend.check(current), _release('0.5.0-rc.2'));
      h.packages.latestRelease = _release('0.5.0');
      expect(await backend.check(current), _release('0.5.0'));
      h.packages.latestRelease = _release('0.5.0-rc.1');
      expect(await backend.check(current), isNull);
      h.packages.latestRelease = _release('0.4.0');
      expect(await backend.check(current), isNull);
    });

    test('check 拒绝官方源返回的非法或非 androidNpm release', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final backend = h.backend();
      final current = (await backend.locate())!;
      h.packages.latestRelease = RuntimeRelease.androidNpm(
        version: '0.5.0',
        integrity: 'sha512-bad',
      );
      await expectLater(
        backend.check(current),
        _throwsCode(AgentHostErrorCode.runtimeVerificationFailed),
      );
      h.packages.latestRelease = _foreignRelease();
      await expectLater(
        backend.check(current),
        _throwsCode(AgentHostErrorCode.runtimeVerificationFailed),
      );
      expect(h.packages.installCalls, hasLength(1));
      expect((await h.readState()).current, _release('0.4.0'));
    });

    test('check 透传 latest 的 AgentHostException，包装其它异常', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final backend = h.backend();
      final current = (await backend.locate())!;
      h.packages.latestError = AgentRuntimeException(
        AgentHostErrorCode.runtimeDownloadFailed,
        'network down',
      );
      await expectLater(
        backend.check(current),
        throwsA(
          isA<AgentHostException>()
              .having((e) => e.code, 'code', AgentHostErrorCode.runtimeDownloadFailed)
              .having((e) => e.message, 'message', 'network down'),
        ),
      );
      h.packages.latestError = StateError('boom');
      await expectLater(
        backend.check(current),
        throwsA(
          isA<AgentRuntimeException>()
              .having((e) => e.code, 'code', AgentHostErrorCode.runtimeDownloadFailed)
              .having((e) => e.cause, 'cause', isA<StateError>()),
        ),
      );
    });

    test('check 对非 App 管理的运行时返回 null 且不查询 latest', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final backend = h.backend();
      await backend.locate();
      h.packages.latestRelease = _release('0.5.0');
      final base = _release('0.4.0');
      final cases = <String, ResolvedRuntime>{
        'env source': h.resolved(base, source: AgentRuntimeSource.env),
        'pathDev source': h.resolved(base, source: AgentRuntimeSource.pathDev),
        'unverified': h.resolved(
          base,
          verification: AgentRuntimeVerification.unverified,
        ),
        'win platform': h.resolved(base, platform: 'win', arch: 'x64'),
        'other version dir': h.resolved(
          base,
          executablePath: '${h.layout.runtimesDirectory}/android-js/0.5.0/bin/dsh.js',
        ),
        'distribution mismatch': h.resolved(base, distributionVersion: '0.4.1'),
        'version mismatch': h.resolved(base, version: '0.5.0'),
        'outside root': h.resolved(
          base,
          executablePath: '${h.layout.rootDirectory}/other/bin/dsh.js',
        ),
      };
      for (final entry in cases.entries) {
        h.packages.latestCurrentVersions.clear();
        expect(await backend.check(entry.value), isNull, reason: entry.key);
        expect(h.packages.latestCurrentVersions, isEmpty, reason: entry.key);
      }
      expect(await backend.check(h.resolved(base)), _release('0.5.0'));
      expect(h.packages.latestCurrentVersions, ['0.4.0']);
    });

    test('check 清理已不更新的 stage', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final backend = h.backend();
      await backend.locate();
      final first = await backend.stage(_release('0.5.0'));
      final second = await backend.stage(_release('0.6.0'));
      await expectLater(
        backend.activate(first),
        _throwsCode(AgentHostErrorCode.invalidArgument),
      );
      await h.writeState(
        AndroidDshState(current: _release('0.6.0'), previous: _release('0.4.0')),
      );
      h.packages.latestRelease = null;
      expect(await backend.check(h.resolved(_release('0.6.0'))), isNull);
      await expectLater(
        backend.activate(second),
        _throwsCode(AgentHostErrorCode.invalidArgument),
      );
      expect((await h.readState()).current, _release('0.6.0'));
    });
  });

  group('stage 与 activate 分离', () {
    test('stage 只安装不切换 active，activate 后切换并记录 previous', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final backend = h.backend();
      await backend.locate();
      final stateBefore = File(h.stateFile).readAsStringSync();

      final progress = <AgentRuntimeInstallPhase>[];
      final candidate = await backend.stage(
        _release('0.5.0'),
        onProgress: (p) => progress.add(p.phase),
      );
      expect(candidate, h.resolved(_release('0.5.0')));
      expect(progress, [
        AgentRuntimeInstallPhase.downloading,
        AgentRuntimeInstallPhase.completed,
      ]);
      expect(File(h.stateFile).readAsStringSync(), stateBefore);
      expect((await h.readState()).current, _release('0.4.0'));
      expect((await backend.locate())!.version, '0.4.0');

      await backend.activate(candidate);
      final state = await h.readState();
      expect(state.current, _release('0.5.0'));
      expect(state.previous, _release('0.4.0'));
      expect((await backend.locate())!.version, '0.5.0');
      expect(h.leftovers(), isEmpty);
    });

    test('stage 拒绝非更新版本、stable -> rc、非法与非 androidNpm release', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final backend = h.backend();
      await backend.locate();
      h.packages.installCalls.clear();
      final rejected = <RuntimeRelease>[
        _release('0.4.0'),
        _release('0.3.0'),
        _release('0.5.0-rc.1'),
        RuntimeRelease.androidNpm(version: '0.5.0', integrity: 'sha512-bad'),
        _foreignRelease(),
      ];
      for (final release in rejected) {
        await expectLater(
          backend.stage(release),
          _throwsCode(AgentHostErrorCode.runtimeInstallFailed),
          reason: '${release.runtimeVersion}/${release.platform}/${release.arch}',
        );
      }
      expect(h.packages.installCalls, isEmpty);
      expect((await h.readState()).current, _release('0.4.0'));
    });

    test('空状态下 stage 以基线为基准，拒绝不新于基线的版本', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final backend = h.backend();
      await expectLater(
        backend.stage(_release('0.3.0')),
        _throwsCode(AgentHostErrorCode.runtimeInstallFailed),
      );
      await expectLater(
        backend.stage(_release('0.4.0')),
        _throwsCode(AgentHostErrorCode.runtimeInstallFailed),
      );
      expect(h.packages.installCalls, isEmpty);

      final candidate = await backend.stage(_release('0.5.0'));
      expect(candidate.version, '0.5.0');
      expect((await h.readState()).isEmpty, isTrue);
      await backend.activate(candidate);
      final state = await h.readState();
      expect(state.current, _release('0.5.0'));
      expect(state.previous, isNull);
    });

    test('stage 在当前 pin 验证失败时拒绝且不安装新版本', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final backend = h.backend();
      await backend.locate();
      h.packages.brokenVersions.add('0.4.0');
      h.packages.installCalls.clear();
      await expectLater(
        backend.stage(_release('0.5.0')),
        _throwsCode(AgentHostErrorCode.runtimeVerificationFailed),
      );
      expect(h.packages.installCalls, isEmpty);
      expect((await h.readState()).current, _release('0.4.0'));
    });

    test('stage 在当前 pin 损坏时不回退基线', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final backend = h.backend();
      await backend.locate();
      await h.writeState(AndroidDshState(current: _release('0.6.0')));
      h.packages.baselineCalls = 0;
      await expectLater(
        backend.stage(_release('0.7.0')),
        _throwsCode(AgentHostErrorCode.runtimeVerificationFailed),
      );
      expect(h.packages.baselineCalls, 0);
      expect((await h.readState()).current, _release('0.6.0'));
    });

    test('stage 安装结果形状不符或复核失败时抛 runtimeVerificationFailed 且不保留 stage', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final backend = h.backend();
      await backend.locate();
      h.packages.installResult = (r) => h.resolved(
        r,
        executablePath:
            '${h.layout.runtimeDirectory('android', 'js', r.runtimeVersion)}/../../outside.js',
      );
      await expectLater(
        backend.stage(_release('0.5.0')),
        _throwsCode(AgentHostErrorCode.runtimeVerificationFailed),
      );
      h.packages.installResult = null;
      await expectLater(
        backend.activate(h.resolved(_release('0.5.0'))),
        _throwsCode(AgentHostErrorCode.invalidArgument),
      );
      h.packages.findReturnsNull = true;
      await expectLater(
        backend.stage(_release('0.5.0')),
        _throwsCode(AgentHostErrorCode.runtimeVerificationFailed),
      );
      h.packages.findReturnsNull = false;
      expect((await h.readState()).current, _release('0.4.0'));
    });

    test('stage 安装异常原样透传 AgentHostException 或包装为 runtimeInstallFailed', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final backend = h.backend();
      await backend.locate();
      h.packages.installError = AgentRuntimeException(
        AgentHostErrorCode.runtimeDownloadFailed,
        'download failed',
      );
      await expectLater(
        backend.stage(_release('0.5.0')),
        _throwsCode(AgentHostErrorCode.runtimeDownloadFailed),
      );
      h.packages.installError = StateError('boom');
      await expectLater(
        backend.stage(_release('0.5.0')),
        _throwsCode(AgentHostErrorCode.runtimeInstallFailed),
      );
      expect((await h.readState()).current, _release('0.4.0'));
    });

    test('activate 要求已 stage 且 candidate 一致；不匹配不清除 stage', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final backend = h.backend();
      await backend.locate();
      await expectLater(
        backend.activate(h.resolved(_release('0.5.0'))),
        _throwsCode(AgentHostErrorCode.invalidArgument),
      );
      final candidate = await backend.stage(_release('0.5.0'));
      final altered = ResolvedRuntime(
        source: candidate.source,
        platform: candidate.platform,
        arch: candidate.arch,
        executablePath: '${candidate.executablePath}.other',
        version: candidate.version,
        distributionVersion: candidate.distributionVersion,
        verification: candidate.verification,
      );
      await expectLater(
        backend.activate(altered),
        _throwsCode(AgentHostErrorCode.invalidArgument),
      );
      expect((await h.readState()).current, _release('0.4.0'));
      await backend.activate(candidate);
      expect((await h.readState()).current, _release('0.5.0'));
    });

    test('activate 复验失败清除 stage 且 active 不变', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final backend = h.backend();
      await backend.locate();
      final candidate = await backend.stage(_release('0.5.0'));
      h.packages.brokenVersions.add('0.5.0');
      await expectLater(
        backend.activate(candidate),
        _throwsCode(AgentHostErrorCode.runtimeVerificationFailed),
      );
      final state = await h.readState();
      expect(state.current, _release('0.4.0'));
      expect(state.previous, isNull);
      h.packages.brokenVersions.clear();
      await expectLater(
        backend.activate(candidate),
        _throwsCode(AgentHostErrorCode.invalidArgument),
      );
      expect((await h.readState()).current, _release('0.4.0'));
    });

    test('activate 在当前 pin 损坏时拒绝且保留 stage，修复后可继续激活', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final backend = h.backend();
      await backend.locate();
      final candidate = await backend.stage(_release('0.5.0'));
      h.packages.brokenVersions.add('0.4.0');
      await expectLater(
        backend.activate(candidate),
        _throwsCode(AgentHostErrorCode.runtimeVerificationFailed),
      );
      expect((await h.readState()).current, _release('0.4.0'));
      expect((await h.readState()).previous, isNull);

      h.packages.installCalls.clear();
      final repaired = await backend.locate();
      expect(repaired!.version, '0.4.0');
      expect(h.packages.installCalls, [_release('0.4.0')]);

      await backend.activate(candidate);
      final state = await h.readState();
      expect(state.current, _release('0.5.0'));
      expect(state.previous, _release('0.4.0'));
    });

    test('activate 在 active 已不早于 staged 时清除 stage 并拒绝', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final backend = h.backend();
      await backend.locate();
      final candidate = await backend.stage(_release('0.5.0'));
      await h.packages.install(_release('0.6.0'));
      await h.writeState(
        AndroidDshState(current: _release('0.6.0'), previous: _release('0.4.0')),
      );
      await expectLater(
        backend.activate(candidate),
        _throwsCode(AgentHostErrorCode.runtimeInstallFailed),
      );
      await expectLater(
        backend.activate(candidate),
        _throwsCode(AgentHostErrorCode.invalidArgument),
      );
      expect((await h.readState()).current, _release('0.6.0'));
    });

    test('activate 对已激活的同一 staged 幂等返回并清除 stage', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final backend = h.backend();
      await backend.locate();
      final candidate = await backend.stage(_release('0.5.0'));
      await h.packages.install(_release('0.5.0'));
      await h.writeState(
        AndroidDshState(current: _release('0.5.0'), previous: _release('0.4.0')),
      );
      await backend.activate(candidate);
      final state = await h.readState();
      expect(state.current, _release('0.5.0'));
      expect(state.previous, _release('0.4.0'));
      await expectLater(
        backend.activate(candidate),
        _throwsCode(AgentHostErrorCode.invalidArgument),
      );
    });
  });

  group('状态写入与激活异常', () {
    test('activate 状态写入未提交时 active 不变且可重试', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      var failBeforeSwap = false;
      final backend = h.backend(
        onWritePhase: (phase) {
          if (failBeforeSwap && phase == 'beforeBackupSwap') {
            throw StateError('disk full');
          }
        },
      );
      await backend.locate();
      final candidate = await backend.stage(_release('0.5.0'));
      failBeforeSwap = true;
      await expectLater(
        backend.activate(candidate),
        throwsA(isA<AgentStoreException>()),
      );
      var state = await h.readState();
      expect(state.current, _release('0.4.0'));
      expect(state.previous, isNull);

      failBeforeSwap = false;
      await backend.activate(candidate);
      state = await h.readState();
      expect(state.current, _release('0.5.0'));
      expect(state.previous, _release('0.4.0'));
      expect(h.leftovers(), isEmpty);
    });

    test('activate 写入后主文件损坏时经镜像备份恢复并确认新状态', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      var corrupt = false;
      final backend = h.backend(
        onWritePhase: (phase) {
          if (corrupt && phase == 'afterPrimarySwap') {
            File(h.stateFile).writeAsStringSync('{oops');
          }
        },
      );
      await backend.locate();
      final candidate = await backend.stage(_release('0.5.0'));
      corrupt = true;
      await backend.activate(candidate);
      final state = await h.readState();
      expect(state.current, _release('0.5.0'));
      expect(state.previous, _release('0.4.0'));
      expect((await backend.locate())!.version, '0.5.0');
      expect(h.leftovers(), isEmpty);
    });

    test('activate 写入后主文件损坏且无备份时抛 RuntimeStateUnconfirmedException', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      var corrupt = false;
      final backend = h.backend(
        onWritePhase: (phase) {
          if (corrupt && phase == 'afterPrimarySwap') {
            File(h.stateFile).writeAsStringSync(
              jsonEncode(<String, Object?>{
                'schemaVersion': 1,
                'current': _release('0.9.0').toJson(),
                'previous': null,
              }),
            );
            File(h.backupFile).deleteSync();
          }
        },
      );
      await backend.locate();
      final candidate = await backend.stage(_release('0.5.0'));
      corrupt = true;
      await expectLater(
        backend.activate(candidate),
        throwsA(isA<RuntimeStateUnconfirmedException>()),
      );
      expect((await h.readState()).current, _release('0.9.0'));
      // stage 保留：重试时当前 pin 0.9.0 未安装，按损坏拒绝而不是直接切换。
      corrupt = false;
      await expectLater(
        backend.activate(candidate),
        _throwsCode(AgentHostErrorCode.runtimeVerificationFailed),
      );
      expect((await h.readState()).current, _release('0.9.0'));
    });

    test('activate 写入前已确认阶段异常不影响状态', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      for (final phase in ['prepared', 'beforeBackupSwap', 'afterBackupSwap']) {
        final h2 = _Harness();
        addTearDown(h2.dispose);
        var fail = false;
        final backend = h2.backend(
          onWritePhase: (p) {
            if (fail && p == phase) throw StateError('boom');
          },
        );
        await backend.locate();
        final candidate = await backend.stage(_release('0.5.0'));
        fail = true;
        await expectLater(
          backend.activate(candidate),
          throwsA(isA<AgentStoreException>()),
          reason: phase,
        );
        final state = await h2.readState();
        expect(state.current, _release('0.4.0'), reason: phase);
        expect(state.previous, isNull, reason: phase);
        expect(h2.leftovers(), isEmpty, reason: phase);
        fail = false;
        await backend.activate(candidate);
        expect((await h2.readState()).current, _release('0.5.0'), reason: phase);
        expect(h.leftovers(), isEmpty);
      }
    });
  });

  group('previous 与 rollback', () {
    test('previous 返回上一版本且不切换 active；无上一版或损坏返回 null', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final backend = h.backend();
      await backend.locate();
      expect(await backend.previous(), isNull);

      await backend.activate(await backend.stage(_release('0.5.0')));
      final stateBefore = File(h.stateFile).readAsStringSync();
      final previous = await backend.previous();
      expect(previous, h.resolved(_release('0.4.0')));
      expect(File(h.stateFile).readAsStringSync(), stateBefore);
      expect((await h.readState()).current, _release('0.5.0'));

      h.packages.brokenVersions.add('0.4.0');
      expect(await backend.previous(), isNull);
      expect((await h.readState()).current, _release('0.5.0'));
      h.packages.findThrows = true;
      expect(await backend.previous(), isNull);
      h.packages.findThrows = false;
      h.packages.brokenVersions.clear();
      expect((await backend.previous())!.version, '0.4.0');
    });

    test('rollback 单次激活上一版本、清空 previous 并镜像备份', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final backend = h.backend();
      await backend.locate();
      await backend.activate(await backend.stage(_release('0.5.0')));
      expect((await h.readState()).previous, _release('0.4.0'));

      final rolled = await backend.rollback();
      expect(rolled, h.resolved(_release('0.4.0')));
      final state = await h.readState();
      expect(state.current, _release('0.4.0'));
      expect(state.previous, isNull);
      expect((await backend.locate())!.version, '0.4.0');
      expect(
        File(h.backupFile).readAsStringSync(),
        File(h.stateFile).readAsStringSync(),
      );
      expect(await backend.rollback(), isNull);
      expect(await backend.previous(), isNull);
      expect((await h.readState()).current, _release('0.4.0'));
      expect(h.leftovers(), isEmpty);
    });

    test('rollback 在上一版本损坏时抛 runtimeVerificationFailed 且状态不变，修复后可回退', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final backend = h.backend();
      await backend.locate();
      await backend.activate(await backend.stage(_release('0.5.0')));
      h.packages.brokenVersions.add('0.4.0');
      await expectLater(
        backend.rollback(),
        _throwsCode(AgentHostErrorCode.runtimeVerificationFailed),
      );
      var state = await h.readState();
      expect(state.current, _release('0.5.0'));
      expect(state.previous, _release('0.4.0'));

      h.packages.installCalls.clear();
      expect((await backend.locate())!.version, '0.5.0');
      expect(h.packages.installCalls, isEmpty);

      h.packages.brokenVersions.clear();
      final rolled = await backend.rollback();
      expect(rolled!.version, '0.4.0');
      state = await h.readState();
      expect(state.current, _release('0.4.0'));
      expect(state.previous, isNull);
    });

    test('rollback 成功后清除 stage', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final backend = h.backend();
      await backend.locate();
      await backend.activate(await backend.stage(_release('0.5.0')));
      final candidate = await backend.stage(_release('0.6.0'));
      final rolled = await backend.rollback();
      expect(rolled!.version, '0.4.0');
      await expectLater(
        backend.activate(candidate),
        _throwsCode(AgentHostErrorCode.invalidArgument),
      );
      expect((await h.readState()).current, _release('0.4.0'));
    });

    test('rollback 写入未提交时 active 不变且可重试', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      var fail = false;
      final backend = h.backend(
        onWritePhase: (phase) {
          if (fail && phase == 'beforePrimarySwap') throw StateError('boom');
        },
      );
      await backend.locate();
      await backend.activate(await backend.stage(_release('0.5.0')));
      fail = true;
      await expectLater(
        backend.rollback(),
        throwsA(isA<AgentStoreException>()),
      );
      final state = await h.readState();
      expect(state.current, _release('0.5.0'));
      expect(state.previous, _release('0.4.0'));
      fail = false;
      expect((await backend.rollback())!.version, '0.4.0');
      expect((await h.readState()).previous, isNull);
    });
  });

  group('串行互斥', () {
    test('并发 locate/ensureInstalled/previous 串行执行，首装只发生一次', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final gate = Completer<void>();
      h.packages.installGate = gate;
      final backend = h.backend();
      final first = backend.locate();
      final second = backend.locate();
      final third = backend.previous();
      final fourth = backend.ensureInstalled();
      for (var i = 0; i < 200 && h.packages.installCalls.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(h.packages.installCalls, hasLength(1));
      expect(h.packages.baselineCalls, 1);
      gate.complete();
      final results = await Future.wait<ResolvedRuntime?>([
        first,
        second,
        fourth,
      ]);
      expect(results.map((r) => r!.version), ['0.4.0', '0.4.0', '0.4.0']);
      expect(await third, isNull);
      expect(h.packages.installCalls, hasLength(1));
      expect(h.packages.baselineCalls, 1);
      expect((await h.readState()).current, _release('0.4.0'));
    });

    test('队列中前面的操作失败不影响后续操作执行', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final backend = h.backend();
      final failing = backend.stage(_release('0.3.0'));
      final installing = backend.locate();
      await expectLater(
        failing,
        _throwsCode(AgentHostErrorCode.runtimeInstallFailed),
      );
      expect((await installing)!.version, '0.4.0');
      expect(h.packages.installCalls, [_release('0.4.0')]);
    });
  });

  group('AndroidDshStateStore', () {
    test('损坏或伪造的状态文件被拒绝，不触发安装或基线查询', () async {
      final base = _release('0.4.0').toJson();
      final cases = <String, String>{
        'garbage': '{not json',
        'json 非对象': '[]',
        'schema 版本不符': jsonEncode(<String, Object?>{
          'schemaVersion': 2,
          'current': base,
          'previous': null,
        }),
        'schemaVersion 字符串': jsonEncode(<String, Object?>{
          'schemaVersion': '1',
          'current': base,
          'previous': null,
        }),
        '缺少 schemaVersion': jsonEncode(<String, Object?>{
          'current': base,
          'previous': null,
        }),
        '缺少 current': jsonEncode(<String, Object?>{
          'schemaVersion': 1,
          'current': null,
          'previous': null,
        }),
        '额外顶层键': jsonEncode(<String, Object?>{
          'schemaVersion': 1,
          'current': base,
          'previous': null,
          'extra': true,
        }),
        'current 非对象': jsonEncode(<String, Object?>{
          'schemaVersion': 1,
          'current': '0.4.0',
          'previous': null,
        }),
        'current 非 androidNpm': jsonEncode(<String, Object?>{
          'schemaVersion': 1,
          'current': _foreignRelease().toJson(),
          'previous': null,
        }),
        'current 非官方 uri': jsonEncode(<String, Object?>{
          'schemaVersion': 1,
          'current': <String, Object?>{...base, 'uri': 'https://evil.example/dsh-0.4.0.tgz'},
          'previous': null,
        }),
        'current pin 缺字段': jsonEncode(<String, Object?>{
          'schemaVersion': 1,
          'current': <String, Object?>{'runtimeVersion': '0.4.0'},
          'previous': null,
        }),
        'current pin 额外键': jsonEncode(<String, Object?>{
          'schemaVersion': 1,
          'current': <String, Object?>{...base, 'executablePath': '/tmp/evil.js'},
          'previous': null,
        }),
        'previous 与 current 同版本': jsonEncode(<String, Object?>{
          'schemaVersion': 1,
          'current': base,
          'previous': base,
        }),
        'previous 新于 current': jsonEncode(<String, Object?>{
          'schemaVersion': 1,
          'current': base,
          'previous': _release('0.5.0').toJson(),
        }),
        'previous 非法': jsonEncode(<String, Object?>{
          'schemaVersion': 1,
          'current': base,
          'previous': <String, Object?>{'runtimeVersion': 'x'},
        }),
      };
      for (final entry in cases.entries) {
        final h = _Harness();
        addTearDown(h.dispose);
        Directory('${h.layout.runtimesDirectory}/android-js').createSync(recursive: true);
        File(h.stateFile).writeAsStringSync(entry.value);
        await expectLater(
          h.backend().locate(),
          throwsA(isA<AgentStoreException>()),
          reason: entry.key,
        );
        expect(h.packages.installCalls, isEmpty, reason: entry.key);
        expect(h.packages.baselineCalls, 0, reason: entry.key);
      }
    });

    test('状态含合法 current 与非法 previous 时整体视为损坏而不是丢掉 previous', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      Directory('${h.layout.runtimesDirectory}/android-js').createSync(recursive: true);
      File(h.stateFile).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'schemaVersion': 1,
          'current': _release('0.4.0').toJson(),
          'previous': _foreignRelease().toJson(),
        }),
      );
      await expectLater(h.readState(), throwsA(isA<AgentStoreException>()));
      await expectLater(
        h.backend().locate(),
        throwsA(isA<AgentStoreException>()),
      );
      expect(h.packages.installCalls, isEmpty);
    });

    test('主文件半写/缺失时回退备份状态；主文件有效时优先主文件；主备均坏拒绝', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final backend = h.backend();
      await backend.locate();
      expect(File(h.backupFile).existsSync(), isTrue);

      File(h.stateFile).writeAsStringSync('{"schemaVersion": 1, "current": {"runtime');
      expect((await h.readState()).current, _release('0.4.0'));
      expect((await backend.locate())!.version, '0.4.0');

      File(h.stateFile).deleteSync();
      expect((await h.readState()).current, _release('0.4.0'));
      expect((await backend.locate())!.version, '0.4.0');

      await h.writeState(
        AndroidDshState(current: _release('0.4.0')),
        mirrorBackup: true,
      );
      File(h.backupFile).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'schemaVersion': 1,
          'current': _release('0.3.0').toJson(),
          'previous': null,
        }),
      );
      expect((await h.readState()).current, _release('0.4.0'));

      File(h.stateFile).writeAsStringSync('garbage');
      File(h.backupFile).writeAsStringSync('garbage');
      await expectLater(h.readState(), throwsA(isA<AgentStoreException>()));
      await expectLater(backend.locate(), throwsA(isA<AgentStoreException>()));
      expect(h.packages.installCalls, hasLength(1));
    });

    test('状态路径为非普通文件时拒绝读写', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      Directory(h.stateFile).createSync(recursive: true);
      await expectLater(h.readState(), throwsA(isA<AgentStoreException>()));
      await expectLater(h.backend().locate(), throwsA(isA<AgentStoreException>()));
      expect(h.packages.installCalls, isEmpty);

      final h2 = _Harness();
      addTearDown(h2.dispose);
      Directory('${h2.layout.runtimesDirectory}/android-js').createSync(recursive: true);
      Directory(h2.backupFile).createSync(recursive: true);
      await expectLater(
        h2.store().write(
          AndroidDshState(current: _release('0.4.0')),
          operation: 'test',
        ),
        throwsA(isA<AgentStoreException>()),
      );
      expect(File(h2.stateFile).existsSync(), isFalse);
    });

    test('写入非法状态在触碰文件前被拒绝', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final store = h.store();
      final invalidStates = <String, AndroidDshState>{
        'empty': AndroidDshState.empty,
        'current 非 androidNpm': AndroidDshState(current: _foreignRelease()),
        'previous 同版本': AndroidDshState(
          current: _release('0.4.0'),
          previous: _release('0.4.0'),
        ),
        'previous 更新': AndroidDshState(
          current: _release('0.4.0'),
          previous: _release('0.5.0'),
        ),
        'current 非法 integrity': AndroidDshState(
          current: RuntimeRelease.androidNpm(version: '0.4.0', integrity: 'sha512-bad'),
        ),
      };
      for (final entry in invalidStates.entries) {
        await expectLater(
          store.write(entry.value, operation: 'test'),
          throwsA(isA<AgentStoreException>()),
          reason: entry.key,
        );
        expect(File(h.stateFile).existsSync(), isFalse, reason: entry.key);
      }
      expect((await store.read()).isEmpty, isTrue);
    });

    test('写入准备阶段异常不触碰状态且不留临时文件', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      await h.writeState(
        AndroidDshState(current: _release('0.4.0')),
        mirrorBackup: true,
      );
      final before = File(h.stateFile).readAsStringSync();
      final backupBefore = File(h.backupFile).readAsStringSync();
      for (final phase in ['prepared', 'beforeBackupSwap']) {
        final store = h.store(
          onWritePhase: (p) {
            if (p == phase) throw StateError('boom');
          },
        );
        await expectLater(
          store.write(
            AndroidDshState(
              current: _release('0.5.0'),
              previous: _release('0.4.0'),
            ),
            operation: 'test',
          ),
          throwsA(isA<AgentStoreException>()),
          reason: phase,
        );
        expect(File(h.stateFile).readAsStringSync(), before, reason: phase);
        expect(File(h.backupFile).readAsStringSync(), backupBefore, reason: phase);
        expect(
          await h.readState(),
          AndroidDshState(current: _release('0.4.0')),
          reason: phase,
        );
        expect(h.leftovers(), isEmpty, reason: phase);
      }
    });

    test('mirrorBackup 写入在主文件替换前失败时主文件保持旧状态', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      await h.writeState(AndroidDshState(current: _release('0.4.0')));
      final store = h.store(
        onWritePhase: (p) {
          if (p == 'beforePrimarySwap') throw StateError('boom');
        },
      );
      await expectLater(
        store.write(
          AndroidDshState(current: _release('0.3.0')),
          operation: 'rollback',
          mirrorBackup: true,
        ),
        throwsA(isA<AgentStoreException>()),
      );
      expect((await h.readState()).current, _release('0.4.0'));
      expect(
        jsonDecode(File(h.backupFile).readAsStringSync())['current']['runtimeVersion'],
        '0.3.0',
      );
      expect(h.leftovers(), isEmpty);
    });

    test('首写后主文件被删除且无备份时视为未提交', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final store = h.store(
        onWritePhase: (p) {
          if (p == 'afterPrimarySwap') File(h.stateFile).deleteSync();
        },
      );
      await expectLater(
        store.write(
          AndroidDshState(current: _release('0.4.0')),
          operation: 'first install',
        ),
        throwsA(isA<AgentStoreException>()),
      );
      expect((await h.readState()).isEmpty, isTrue);
      expect(h.leftovers(), isEmpty);
    });

    test('首写后主文件损坏且无备份时抛 RuntimeStateUnconfirmedException', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final store = h.store(
        onWritePhase: (p) {
          if (p == 'afterPrimarySwap') {
            File(h.stateFile).writeAsStringSync('garbage');
          }
        },
      );
      await expectLater(
        store.write(
          AndroidDshState(current: _release('0.4.0')),
          operation: 'first install',
        ),
        throwsA(
          isA<RuntimeStateUnconfirmedException>().having(
            (e) => e.code,
            'code',
            AgentHostErrorCode.runtimeUnavailable,
          ),
        ),
      );
    });

    test('mirrorBackup 写入后主文件损坏时经备份确认成功', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final store = h.store(
        onWritePhase: (p) {
          if (p == 'afterPrimarySwap') {
            File(h.stateFile).writeAsStringSync('garbage');
          }
        },
      );
      await store.write(
        AndroidDshState(current: _release('0.4.0')),
        operation: 'first install',
        mirrorBackup: true,
      );
      expect((await h.readState()).current, _release('0.4.0'));
    });

    test('状态读写不依赖配对文件', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final backend = h.backend();
      await backend.locate();
      await backend.activate(await backend.stage(_release('0.5.0')));
      await backend.rollback();
      final rootFiles = h.root
          .listSync(recursive: true)
          .whereType<File>()
          .map((file) => file.path.split(Platform.pathSeparator).last)
          .where((name) => name.contains('pair'))
          .toList();
      expect(rootFiles, isEmpty);
    });
  });
}
