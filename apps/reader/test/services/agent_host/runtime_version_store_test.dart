import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/agent_host/agent_host_errors.dart';
import 'package:legado_cross/services/agent_host/agent_host_layout.dart';
import 'package:legado_cross/services/agent_host/agent_runtime.dart';
import 'package:legado_cross/services/agent_host/runtime_installer_impl.dart';
import 'package:legado_cross/services/agent_host/runtime_locator_impl.dart';
import 'package:legado_cross/services/agent_host/runtime_version_store.dart';

const String _entryPath =
    'deepseek_harness_runtime/runtime/deepseek-harness-sdk-runtime-win-x64.exe';
const String _companionPath =
    'deepseek_harness_runtime/runtime/deepseek-harness-sdk-runtime-win-x64-rg.exe';
const String _pypiIndexUrl =
    'https://pypi.org/pypi/deepseek-harness-runtime-bin/json';

void main() {
  late Directory tempRoot;
  late AgentHostLayout layout;
  late _Fixture fixture;
  late AgentRuntimeManifest baseManifest;
  late AgentRuntimeInstaller installer;

  setUp(() {
    tempRoot = Directory.systemTemp.createTempSync(
      'runtime-version-store-test-',
    );
    layout = AgentHostLayout(tempRoot.path);
    fixture = _Fixture(layout);
    baseManifest = fixture.build(
      runtimeVersion: '0.3.0-rc.2',
      distributionVersion: '0.3.0rc2',
    );
    installer = DefaultAgentRuntimeInstaller(
      layout: layout,
      manifest: baseManifest,
    );
  });

  tearDown(() {
    if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
  });

  RuntimeVersionStore makeStore({
    AgentRuntimeManifest? baseline,
    AgentRuntimeInstaller? installerOverride,
    AgentRuntimeLocator? fallbackOverride,
    Map<String, String>? environment,
    String platform = 'win',
    String arch = 'x64',
  }) {
    final resolvedBaseline = baseline ?? baseManifest;
    final resolvedInstaller = installerOverride ?? installer;
    final resolvedEnvironment = environment ?? const <String, String>{};
    return RuntimeVersionStore(
      layout: layout,
      baseline: resolvedBaseline,
      installer: resolvedInstaller,
      fallback:
          fallbackOverride ??
          DefaultAgentRuntimeLocator(
            manifest: resolvedBaseline,
            installer: resolvedInstaller,
            platform: platform,
            arch: arch,
            environment: resolvedEnvironment,
            resolvedPathDsh: null,
          ),
      environment: resolvedEnvironment,
      platform: platform,
      arch: arch,
    );
  }

  final throwsVerificationFailed = throwsA(
    isA<AgentRuntimeException>().having(
      (e) => e.runtimeCode,
      'runtimeCode',
      AgentHostErrorCode.runtimeVerificationFailed,
    ),
  );

  String stateText(RuntimeVersionStore store) =>
      File(store.stateFile).readAsStringSync();

  Map<String, Object?> readStateJson(RuntimeVersionStore store) {
    final decoded = jsonDecode(stateText(store));
    return Map<String, Object?>.from(decoded as Map);
  }

  void writeStateJson(RuntimeVersionStore store, Map<String, Object?> json) {
    File(store.stateFile).writeAsStringSync(jsonEncode(json));
  }

  Map<String, Object?> readJsonFile(String path) {
    final decoded = jsonDecode(File(path).readAsStringSync());
    return Map<String, Object?>.from(decoded as Map);
  }

  void corruptEntry(String runtimeVersion) {
    final entryFile = File(
      '${_local(layout.runtimeDirectory('win', 'x64', runtimeVersion))}'
      '${Platform.pathSeparator}${_entryPath.replaceAll('/', Platform.pathSeparator)}',
    );
    final original = entryFile.readAsBytesSync();
    final tampered = List<int>.from(original);
    tampered[0] = tampered[0] ^ 0xFF;
    entryFile.writeAsBytesSync(tampered);
  }

  int payloadIndexOfDistInfo(AgentRuntimeManifest manifest) =>
      manifest.payload.indexWhere((file) => file.path.contains('.dist-info'));

  group('正常跨启与显式回退', () {
    test('无状态 locate 走打包基线 fallback，previous/rollback 为 null', () async {
      final store = makeStore();
      final runtime = await store.locate();
      expect(runtime, isNotNull);
      expect(runtime!.source, AgentRuntimeSource.downloaded);
      expect(runtime.verification, AgentRuntimeVerification.verified);
      expect(runtime.version, baseManifest.runtimeVersion);
      expect(runtime.distributionVersion, baseManifest.distributionVersion);
      expect(runtime.executablePath, _expectedExe(layout, baseManifest));
      expect(await store.previous(), isNull);
      expect(await store.rollback(), isNull);
      expect(File(store.stateFile).existsSync(), isFalse);
    });

    test('activate 新版后持久化，重启后 locate 返回新版且状态文件与版本目录分离', () async {
      final v1 = fixture.build(
        runtimeVersion: '0.4.0',
        distributionVersion: '0.4.0',
      );
      final store = makeStore();
      await store.activate(v1);

      final stateFile = File(store.stateFile);
      expect(stateFile.existsSync(), isTrue);
      expect(
        store.stateFile.replaceAll(r'\', '/'),
        startsWith('${layout.rootDirectory.replaceAll(r'\', '/')}/'),
      );
      expect(
        store.stateFile.replaceAll(r'\', '/'),
        isNot(contains('/runtimes/')),
      );
      final json = readStateJson(store);
      expect(json['schemaVersion'], 1);
      expect((json['current'] as Map)['runtimeVersion'], '0.4.0');
      expect(
        (json['previous'] as Map)['runtimeVersion'],
        baseManifest.runtimeVersion,
      );

      // 模拟重启：新 store 实例读取同一状态。
      final restarted = makeStore();
      final located = await restarted.locate();
      expect(located, isNotNull);
      expect(located!.version, '0.4.0');
      expect(located.distributionVersion, '0.4.0');
      expect(located.source, AgentRuntimeSource.downloaded);
      expect(located.verification, AgentRuntimeVerification.verified);
      expect(located.executablePath, _expectedExe(layout, v1));
      expect(await restarted.previous(), isNotNull);
      expect(
        (await restarted.previous())!.version,
        baseManifest.runtimeVersion,
      );

      // 无自动删除：旧基线版本与新版目录都保留。
      expect(
        Directory(
          _local(
            layout.runtimeDirectory('win', 'x64', baseManifest.runtimeVersion),
          ),
        ).existsSync(),
        isTrue,
      );
      expect(
        Directory(_local(layout.runtimeDirectory('win', 'x64', '0.4.0')))
            .existsSync(),
        isTrue,
      );
    });

    test('activate 相同或更旧候选被拒绝且状态不变', () async {
      final v1 = fixture.build(
        runtimeVersion: '0.4.0',
        distributionVersion: '0.4.0',
      );
      final store = makeStore();
      await store.activate(v1);
      final before = stateText(store);

      await expectLater(store.activate(v1), throwsVerificationFailed);
      await expectLater(store.activate(baseManifest), throwsVerificationFailed);
      expect(stateText(store), before);
      expect((await makeStore().locate())!.version, '0.4.0');
    });

    test('多次升级记录前版并回退，rollback 后不回退时返回 null', () async {
      final v1 = fixture.build(
        runtimeVersion: '0.4.0',
        distributionVersion: '0.4.0',
      );
      final v2 = fixture.build(
        runtimeVersion: '0.5.0',
        distributionVersion: '0.5.0',
      );
      final store = makeStore();
      await store.activate(v1);
      await store.activate(v2);

      final previous = await store.previous();
      expect(previous, isNotNull);
      expect(previous!.version, '0.4.0');

      final rolledBack = await store.rollback();
      expect(rolledBack, isNotNull);
      expect(rolledBack!.version, '0.4.0');
      expect(rolledBack.executablePath, _expectedExe(layout, v1));

      final restarted = makeStore();
      expect((await restarted.locate())!.version, '0.4.0');
      final afterRollback = readStateJson(restarted);
      expect((afterRollback['current'] as Map)['runtimeVersion'], '0.4.0');
      expect(afterRollback['previous'], isNull);

      // v2 目录不自动删除。
      expect(
        Directory(_local(layout.runtimeDirectory('win', 'x64', '0.5.0')))
            .existsSync(),
        isTrue,
      );

      // 再次回退：落至可用打包基线。
      final toBaseline = await restarted.rollback();
      expect(toBaseline, isNotNull);
      expect(toBaseline!.version, baseManifest.runtimeVersion);
      expect(
        (await makeStore().locate())!.version,
        baseManifest.runtimeVersion,
      );

      // 已处于基线且无前版 → null。
      expect(await makeStore().rollback(), isNull);
      expect(await makeStore().previous(), isNull);
    });

    test('无可用上一版时 previous/rollback 返回 null', () async {
      final store = makeStore();
      expect(await store.previous(), isNull);
      expect(await store.rollback(), isNull);
    });
  });

  group('旧版失效与损坏恢复', () {
    test(
      '当前版本目录被篡改时 locate 自动使用可用前版，实际运行已是基线时 rollback 为 null 且不写状态',
      () async {
        final v1 = fixture.build(
          runtimeVersion: '0.4.0',
          distributionVersion: '0.4.0',
        );
        final store = makeStore();
        await store.activate(v1);
        final before = stateText(store);

        // 篡改当前版本入口文件（同长度替换内容）。
        corruptEntry('0.4.0');

        final restarted = makeStore();
        final located = await restarted.locate();
        expect(located, isNotNull);
        expect(located!.version, baseManifest.runtimeVersion);
        expect(located.executablePath, _expectedExe(layout, baseManifest));

        // 实际运行版本已是基线（版本下限）：不存在更低且不低于基线的可用前版。
        expect(await restarted.previous(), isNull);
        expect(await restarted.rollback(), isNull);
        expect(stateText(restarted), before);

        // 重启后仍不会使用损坏版。
        expect(
          (await makeStore().locate())!.version,
          baseManifest.runtimeVersion,
        );
        // 损坏版本目录保留（无自动删除）。
        expect(
          Directory(_local(layout.runtimeDirectory('win', 'x64', '0.4.0')))
              .existsSync(),
          isTrue,
        );
      },
    );

    test('前版失效时 rollback 回退至可用基线', () async {
      final v1 = fixture.build(
        runtimeVersion: '0.4.0',
        distributionVersion: '0.4.0',
      );
      final store = makeStore();
      await store.activate(v1);

      // 删除基线的已安装目录（前版失效）。
      final baseDir = Directory(
        _local(
          layout.runtimeDirectory('win', 'x64', baseManifest.runtimeVersion),
        ),
      );
      baseDir.deleteSync(recursive: true);

      expect(await store.previous(), isNull);
      expect(await store.rollback(), isNull);
      // 当前仍可用，状态不被破坏。
      expect((await makeStore().locate())!.version, '0.4.0');
    });

    test('前版与基线均失效时 rollback 返回 null，locate 委托 fallback', () async {
      final v1 = fixture.build(
        runtimeVersion: '0.4.0',
        distributionVersion: '0.4.0',
      );
      final store = makeStore();
      await store.activate(v1);

      Directory(
        _local(
          layout.runtimeDirectory('win', 'x64', baseManifest.runtimeVersion),
        ),
      ).deleteSync(recursive: true);
      // 同时破坏当前版本，使 locate 无可用本地版本。
      Directory(_local(layout.runtimeDirectory('win', 'x64', '0.4.0')))
          .deleteSync(recursive: true);

      expect(await store.rollback(), isNull);
      expect(await store.locate(), isNull);
    });

    test('主状态截断后从备份恢复上一版', () async {
      final v1 = fixture.build(
        runtimeVersion: '0.4.0',
        distributionVersion: '0.4.0',
      );
      final v2 = fixture.build(
        runtimeVersion: '0.5.0',
        distributionVersion: '0.5.0',
      );
      final store = makeStore();
      await store.activate(v1);
      await store.activate(v2);

      expect(File(store.stateBackupFile).existsSync(), isTrue);
      final text = stateText(store);
      File(store.stateFile)
          .writeAsStringSync(text.substring(0, text.length ~/ 2));

      final restarted = makeStore();
      final located = await restarted.locate();
      expect(located, isNotNull);
      expect(located!.version, '0.4.0');
      final prev = await restarted.previous();
      expect(prev, isNotNull);
      expect(prev!.version, baseManifest.runtimeVersion);
    });

    test('主状态缺失（崩溃）或为非法 JSON 时从备份恢复', () async {
      final v1 = fixture.build(
        runtimeVersion: '0.4.0',
        distributionVersion: '0.4.0',
      );
      final v2 = fixture.build(
        runtimeVersion: '0.5.0',
        distributionVersion: '0.5.0',
      );
      final store = makeStore();
      await store.activate(v1);
      await store.activate(v2);

      File(store.stateFile).deleteSync();
      expect((await makeStore().locate())!.version, '0.4.0');

      File(store.stateFile).writeAsStringSync('not-json{{{');
      expect((await makeStore().locate())!.version, '0.4.0');
    });

    test('主状态 current 被篡改为恶意清单时拒绝并回退前版', () async {
      final v1 = fixture.build(
        runtimeVersion: '0.4.0',
        distributionVersion: '0.4.0',
      );
      final store = makeStore();
      await store.activate(v1);

      final json = readStateJson(store);
      final current = Map<String, Object?>.from(json['current'] as Map);
      final entry = Map<String, Object?>.from(current['entry'] as Map);
      entry['path'] = '../outside/evil.exe';
      current['entry'] = entry;
      json['current'] = current;
      writeStateJson(store, json);

      final restarted = makeStore();
      final located = await restarted.locate();
      expect(located, isNotNull);
      expect(located!.version, baseManifest.runtimeVersion);
      expect(located.executablePath, _expectedExe(layout, baseManifest));
    });

    test('主状态篡改 payload 路径时同样被拒绝', () async {
      final v1 = fixture.build(
        runtimeVersion: '0.4.0',
        distributionVersion: '0.4.0',
      );
      final store = makeStore();
      await store.activate(v1);

      final json = readStateJson(store);
      final current = Map<String, Object?>.from(json['current'] as Map);
      final payload = List<Object?>.from(current['payload'] as List);
      final first = Map<String, Object?>.from(payload[0] as Map);
      first['path'] = 'custom/other.exe';
      payload[0] = first;
      current['payload'] = payload;
      json['current'] = current;
      writeStateJson(store, json);

      final located = await makeStore().locate();
      expect(located, isNotNull);
      expect(located!.version, baseManifest.runtimeVersion);
    });

    test('主备状态均损坏时回退打包基线 fallback', () async {
      final v1 = fixture.build(
        runtimeVersion: '0.4.0',
        distributionVersion: '0.4.0',
      );
      final v2 = fixture.build(
        runtimeVersion: '0.5.0',
        distributionVersion: '0.5.0',
      );
      final store = makeStore();
      await store.activate(v1);
      await store.activate(v2);

      File(store.stateFile).writeAsStringSync('garbage-primary');
      File(store.stateBackupFile).writeAsStringSync('garbage-backup');

      final restarted = makeStore();
      final located = await restarted.locate();
      expect(located, isNotNull);
      expect(located!.version, baseManifest.runtimeVersion);
      expect(located.executablePath, _expectedExe(layout, baseManifest));
      expect(await restarted.rollback(), isNull);
    });

    test('残留临时状态文件不影响读取', () async {
      final v1 = fixture.build(
        runtimeVersion: '0.4.0',
        distributionVersion: '0.4.0',
      );
      final store = makeStore();
      await store.activate(v1);
      File('${store.stateFile}.stale.tmp').writeAsStringSync('partial');

      expect((await makeStore().locate())!.version, '0.4.0');
    });

    test('activate 要求候选目录实际通过 installer 整树校验', () async {
      final v1 = fixture.build(
        runtimeVersion: '0.4.0',
        distributionVersion: '0.4.0',
      );
      final entryFile = File(
        '${_local(layout.runtimeDirectory('win', 'x64', '0.4.0'))}'
        '${Platform.pathSeparator}${_entryPath.replaceAll('/', Platform.pathSeparator)}',
      );
      entryFile.writeAsStringSync('tampered-entry-content');

      final store = makeStore();
      await expectLater(store.activate(v1), throwsVerificationFailed);
      expect(File(store.stateFile).existsSync(), isFalse);
      expect((await store.locate())!.version, baseManifest.runtimeVersion);
    });

    test('不信任 installer 返回的自定义 executablePath', () async {
      final v1 = fixture.build(
        runtimeVersion: '0.4.0',
        distributionVersion: '0.4.0',
      );
      final realStore = makeStore();
      await realStore.activate(v1);

      final fakeInstaller = _FakeInstaller((manifest) async {
        return ResolvedRuntime(
          source: AgentRuntimeSource.downloaded,
          platform: manifest.platform,
          arch: manifest.arch,
          executablePath: 'C:/evil/${manifest.runtimeVersion}/dsh.exe',
          version: manifest.runtimeVersion,
          distributionVersion: manifest.distributionVersion,
          verification: AgentRuntimeVerification.verified,
        );
      });
      final sentinel = _sentinelRuntime('A');
      final fakeFallback = _FakeLocator(sentinel);
      final store = makeStore(
        installerOverride: fakeInstaller,
        fallbackOverride: fakeFallback,
      );

      final located = await store.locate();
      expect(located, sentinel);
      expect(fakeInstaller.findInstalledCalls, greaterThanOrEqualTo(1));
      expect(fakeFallback.locateCalls, 1);
      expect(await store.rollback(), isNull);
    });
  });

  group('LEGADO_DSH_PATH 覆盖', () {
    test('有效 env 优先于持久活动版本', () async {
      final v1 = fixture.build(
        runtimeVersion: '0.4.0',
        distributionVersion: '0.4.0',
      );
      await makeStore().activate(v1);

      final envExe = File(
        '${tempRoot.path}${Platform.pathSeparator}env-dsh.exe',
      )..writeAsStringSync('stub');
      final store = makeStore(environment: {'LEGADO_DSH_PATH': envExe.path});
      final result = await store.locate();
      expect(result, isNotNull);
      expect(result!.source, AgentRuntimeSource.env);
      expect(result.verification, AgentRuntimeVerification.unverified);
      expect(result.executablePath, envExe.path);
      expect(result.version, 'unknown');
      expect(result.distributionVersion, isNull);
      expect(result.platform, 'win');
      expect(result.arch, 'x64');
    });

    test('无效 env（不存在）抛显式错误且不回退到持久版本', () async {
      final v1 = fixture.build(
        runtimeVersion: '0.4.0',
        distributionVersion: '0.4.0',
      );
      final store = makeStore();
      await store.activate(v1);
      final before = stateText(store);

      final missing =
          '${tempRoot.path}${Platform.pathSeparator}missing-dsh.exe';
      final withEnv = makeStore(environment: {'LEGADO_DSH_PATH': missing});
      await expectLater(
        withEnv.locate(),
        throwsA(
          isA<AgentRuntimeException>().having(
            (e) => e.runtimeCode,
            'runtimeCode',
            AgentHostErrorCode.runtimeEnvironmentPathInvalid,
          ),
        ),
      );
      expect(stateText(store), before);
    });

    test('无效 env（指向目录）抛显式错误', () async {
      final envDir = Directory(
        '${tempRoot.path}${Platform.pathSeparator}env-dir',
      )..createSync();
      final store = makeStore(environment: {'LEGADO_DSH_PATH': envDir.path});
      await expectLater(
        store.locate(),
        throwsA(
          isA<AgentRuntimeException>().having(
            (e) => e.runtimeCode,
            'runtimeCode',
            AgentHostErrorCode.runtimeEnvironmentPathInvalid,
          ),
        ),
      );
    });

    test('空白 env 视为未设置，继续已有路径', () async {
      final v1 = fixture.build(
        runtimeVersion: '0.4.0',
        distributionVersion: '0.4.0',
      );
      await makeStore().activate(v1);
      final store = makeStore(environment: const {'LEGADO_DSH_PATH': '   '});
      expect((await store.locate())!.version, '0.4.0');
    });
  });

  group('平台/架构不匹配', () {
    test('平台或架构不一致时不介入，直接委托 fallback', () async {
      final fakeInstaller = _FakeInstaller((_) async => null);
      final sentinel = _sentinelRuntime('L');
      final fakeFallback = _FakeLocator(sentinel);
      final probe = makeStore();
      File(probe.stateFile).writeAsStringSync('garbage-not-read');

      for (final args in const [
        ['linux', 'x64'],
        ['win', 'arm64'],
      ]) {
        fakeInstaller.findInstalledCalls = 0;
        fakeFallback.locateCalls = 0;
        final store = makeStore(
          installerOverride: fakeInstaller,
          fallbackOverride: fakeFallback,
          platform: args[0],
          arch: args[1],
        );
        expect(await store.locate(), sentinel);
        expect(fakeFallback.locateCalls, 1);
        expect(fakeInstaller.findInstalledCalls, 0);

        await expectLater(
          store.activate(baseManifest),
          throwsA(
            isA<AgentRuntimeException>().having(
              (e) => e.runtimeCode,
              'runtimeCode',
              AgentHostErrorCode.runtimeInstallFailed,
            ),
          ),
        );
        expect(await store.previous(), isNull);
        expect(await store.rollback(), isNull);
      }
    });

    test('非 win/x64 基线同样不介入', () async {
      final fakeInstaller = _FakeInstaller((_) async => null);
      final sentinel = _sentinelRuntime('X');
      final fakeFallback = _FakeLocator(sentinel);
      final store = RuntimeVersionStore(
        layout: layout,
        baseline: baseManifest,
        installer: fakeInstaller,
        fallback: fakeFallback,
        environment: const <String, String>{},
        platform: 'linux',
        arch: 'x64',
      );
      expect(await store.locate(), sentinel);
      expect(fakeInstaller.findInstalledCalls, 0);
    });
  });

  group('基线清单校验与不降级', () {
    test('合法候选（dist-info 版本替换）通过 activate', () async {
      final v1 = fixture.build(
        runtimeVersion: '0.4.0',
        distributionVersion: '0.4.0',
      );
      final store = makeStore();
      await store.activate(v1);
      final json = readStateJson(store);
      final current = Map<String, Object?>.from(json['current'] as Map);
      final payloadPaths = [
        for (final raw in current['payload'] as List)
          (raw as Map)['path'] as String,
      ];
      expect(
        payloadPaths.any(
          (path) =>
              path.startsWith('deepseek_harness_runtime_bin-0.4.0.dist-info/'),
        ),
        isTrue,
      );
    });

    test('恶意/不匹配候选清单均被拒绝且不写状态', () async {
      final v1 = fixture.build(
        runtimeVersion: '0.4.0',
        distributionVersion: '0.4.0',
      );
      final idx = payloadIndexOfDistInfo(v1);
      expect(idx, greaterThanOrEqualTo(0));

      final badPayloadPath = List<AgentRuntimePayloadFile>.from(v1.payload);
      badPayloadPath[0] = const AgentRuntimePayloadFile(
        path: 'runtime/other.exe',
        sizeBytes: 1,
      );

      final staleDistInfoPayload = List<AgentRuntimePayloadFile>.from(
        v1.payload,
      );
      staleDistInfoPayload[idx] = AgentRuntimePayloadFile(
        path: v1.payload[idx].path.replaceAll(
          'deepseek_harness_runtime_bin-0.4.0.dist-info',
          'deepseek_harness_runtime_bin-0.3.0rc2.dist-info',
        ),
        sizeBytes: v1.payload[idx].sizeBytes,
        sha256: v1.payload[idx].sha256,
      );

      final badLicense = AgentRuntimeLicenses(
        expression: 'MIT',
        licensePath: 'licenses/LICENSE',
        thirdPartyNoticesPath: v1.licenses.thirdPartyNoticesPath,
      );
      final badNotices = AgentRuntimeLicenses(
        expression: 'MIT',
        licensePath: v1.licenses.licensePath,
        thirdPartyNoticesPath: 'licenses/THIRD_PARTY_NOTICES.md',
      );

      final cases = <String, AgentRuntimeManifest>{
        'entry 路径变更': _copyManifest(
          v1,
          entry: AgentRuntimeEntry(
            path: 'runtime/other.exe',
            sizeBytes: v1.entry.sizeBytes,
            sha256: v1.entry.sha256,
          ),
        ),
        'entry 路径穿越': _copyManifest(
          v1,
          entry: AgentRuntimeEntry(
            path: '../evil.exe',
            sizeBytes: v1.entry.sizeBytes,
            sha256: v1.entry.sha256,
          ),
        ),
        'entry 绝对路径': _copyManifest(
          v1,
          entry: AgentRuntimeEntry(
            path: '/tmp/evil.exe',
            sizeBytes: v1.entry.sizeBytes,
            sha256: v1.entry.sha256,
          ),
        ),
        'companion 路径变更': _copyManifest(
          v1,
          companions: [
            AgentRuntimeEntry(
              path: 'runtime/other-rg.exe',
              sizeBytes: v1.companions.first.sizeBytes,
              sha256: v1.companions.first.sha256,
            ),
          ],
        ),
        'companion 数量变更': _copyManifest(v1, companions: const []),
        'payload 路径变更': _copyManifest(v1, payload: badPayloadPath),
        'payload dist-info 版本未替换': _copyManifest(
          v1,
          payload: staleDistInfoPayload,
        ),
        'payload 数量变更': _copyManifest(
          v1,
          payload: v1.payload.sublist(0, v1.payload.length - 1),
        ),
        'licensePath 变更': _copyManifest(v1, licenses: badLicense),
        'thirdPartyNoticesPath 变更': _copyManifest(v1, licenses: badNotices),
        'packageName 变更': _copyManifest(
          v1,
          artifact: _copyArtifact(v1.artifact, packageName: 'evil-runtime-bin'),
        ),
        'artifact kind 变更': _copyManifest(
          v1,
          artifact: _copyArtifact(v1.artifact, kind: 'zip'),
        ),
        '平台不一致': _copyManifest(v1, platform: 'linux'),
        '架构不一致': _copyManifest(v1, arch: 'arm64'),
        '非 https 来源': _copyManifest(
          v1,
          artifact: _copyArtifact(
            v1.artifact,
            url: v1.artifact.url.replaceFirst('https://', 'http://'),
          ),
        ),
        '非官方来源主机': _copyManifest(
          v1,
          artifact: _copyArtifact(
            v1.artifact,
            url: v1.artifact.url.replaceFirst(
              'files.pythonhosted.org',
              'evil.example.com',
            ),
          ),
        ),
        'URL 文件名不一致': _copyManifest(
          v1,
          artifact: _copyArtifact(
            v1.artifact,
            url: v1.artifact.url.replaceFirst(v1.artifact.fileName, 'evil.whl'),
          ),
        ),
        'fileName 非官方': _copyManifest(
          v1,
          artifact: _copyArtifact(v1.artifact, fileName: 'evil.whl'),
        ),
        'sha256 非法': _copyManifest(
          v1,
          artifact: _copyArtifact(
            v1.artifact,
            sha256: List<String>.filled(64, 'A').join(),
          ),
        ),
        'sizeBytes 非法': _copyManifest(
          v1,
          artifact: _copyArtifact(v1.artifact, sizeBytes: 0),
        ),
        'runtimeVersion 非法': _copyManifest(v1, runtimeVersion: '0.4'),
        'runtime/distribution 版本不匹配': _copyManifest(
          v1,
          distributionVersion: '0.4.1',
        ),
        'artifact.version 与 distributionVersion 不一致': _copyManifest(
          v1,
          artifact: _copyArtifact(v1.artifact, version: '0.4.1'),
        ),
        'source indexUrl 非官方': _copyManifest(
          v1,
          source_: AgentRuntimeSourceInfo(
            registry: 'pypi',
            indexUrl: 'https://evil.example.com/pypi/json',
          ),
        ),
        'source registry 变更': _copyManifest(
          v1,
          source_: AgentRuntimeSourceInfo(
            registry: 'other',
            indexUrl: _pypiIndexUrl,
          ),
        ),
      };

      final store = makeStore();
      for (final entry in cases.entries) {
        await expectLater(
          store.activate(entry.value),
          throwsVerificationFailed,
          reason: entry.key,
        );
        expect(
          File(store.stateFile).existsSync(),
          isFalse,
          reason: '${entry.key} 不应写入状态',
        );
      }
    });

    test('升级 App 自带基线为更高版本时不降级', () async {
      final v1 = fixture.build(
        runtimeVersion: '0.4.0',
        distributionVersion: '0.4.0',
      );
      final vMid = fixture.build(
        runtimeVersion: '0.5.0',
        distributionVersion: '0.5.0',
      );
      final baseNew = fixture.build(
        runtimeVersion: '0.6.0',
        distributionVersion: '0.6.0',
      );

      final oldStore = makeStore();
      await oldStore.activate(v1);

      final newInstaller = DefaultAgentRuntimeInstaller(
        layout: layout,
        manifest: baseNew,
      );
      final newStore = makeStore(
        baseline: baseNew,
        installerOverride: newInstaller,
      );
      final located = await newStore.locate();
      expect(located, isNotNull);
      expect(located!.version, '0.6.0');
      expect(located.executablePath, _expectedExe(layout, baseNew));

      // 低于新基线的候选（含已安装）不可激活。
      await expectLater(newStore.activate(v1), throwsVerificationFailed);
      await expectLater(newStore.activate(vMid), throwsVerificationFailed);

      // 基线更高但尚未安装：也不降级回旧持久版本。
      Directory(_local(layout.runtimeDirectory('win', 'x64', '0.6.0')))
          .deleteSync(recursive: true);
      final noBaselineStore = makeStore(
        baseline: baseNew,
        installerOverride: newInstaller,
      );
      expect(await noBaselineStore.locate(), isNull);
    });
  });

  group('复核修复：有效运行版本、基线门槛与回退双份状态', () {
    test('当前目录损坏落到 previous 后，activate 以真实运行前版为门槛并记录它，升级后可回退', () async {
      final v06 = fixture.build(
        runtimeVersion: '0.6.0',
        distributionVersion: '0.6.0',
      );
      final v07 = fixture.build(
        runtimeVersion: '0.7.0',
        distributionVersion: '0.7.0',
      );
      final v08 = fixture.build(
        runtimeVersion: '0.8.0',
        distributionVersion: '0.8.0',
      );
      final v09 = fixture.build(
        runtimeVersion: '0.9.0',
        distributionVersion: '0.9.0',
      );
      final store = makeStore();
      await store.activate(v07);
      await store.activate(v08);
      corruptEntry('0.8.0');

      final restarted = makeStore();
      final located = await restarted.locate();
      expect(located, isNotNull);
      expect(located!.version, '0.7.0');
      final before = stateText(restarted);

      // 实际运行的是 previous v0.7；更低候选 v0.6 必须拒绝且不写状态。
      await expectLater(restarted.activate(v06), throwsVerificationFailed);
      expect(stateText(restarted), before);

      await restarted.activate(v09);
      final json = readStateJson(restarted);
      expect((json['current'] as Map)['runtimeVersion'], '0.9.0');
      expect((json['previous'] as Map)['runtimeVersion'], '0.7.0');

      final prev = await restarted.previous();
      expect(prev, isNotNull);
      expect(prev!.version, '0.7.0');
      final rolled = await restarted.rollback();
      expect(rolled, isNotNull);
      expect(rolled!.version, '0.7.0');
      expect((await makeStore().locate())!.version, '0.7.0');
    });

    test('rollback 后主备写入同一目标状态；主文件损坏或删除冷启动仍为回退目标', () async {
      final v2 = fixture.build(
        runtimeVersion: '0.4.0',
        distributionVersion: '0.4.0',
      );
      final v3 = fixture.build(
        runtimeVersion: '0.5.0',
        distributionVersion: '0.5.0',
      );
      final store = makeStore();
      await store.activate(v2);
      await store.activate(v3);
      final beforeRollback = stateText(store);

      final rolled = await store.rollback();
      expect(rolled, isNotNull);
      expect(rolled!.version, '0.4.0');

      final primary = readStateJson(store);
      final backup = readJsonFile(store.stateBackupFile);
      expect((primary['current'] as Map)['runtimeVersion'], '0.4.0');
      expect(primary['previous'], isNull);
      expect((backup['current'] as Map)['runtimeVersion'], '0.4.0');
      expect(backup['previous'], isNull);
      expect(primary, equals(backup));

      // 模拟中断遗留的旧主文件（含被弃用 v3）不能被恢复。
      File('${store.stateFile}.crash.old').writeAsStringSync(beforeRollback);

      // 主文件被截断/损坏。
      final text = stateText(store);
      File(store.stateFile)
          .writeAsStringSync(text.substring(0, text.length ~/ 2));
      final afterCorrupt = await makeStore().locate();
      expect(afterCorrupt, isNotNull);
      expect(afterCorrupt!.version, '0.4.0');
      expect(afterCorrupt.executablePath, _expectedExe(layout, v2));

      // 主文件被删除。
      File(store.stateFile).deleteSync();
      final afterDelete = await makeStore().locate();
      expect(afterDelete, isNotNull);
      expect(afterDelete!.version, '0.4.0');
      expect(afterDelete.executablePath, _expectedExe(layout, v2));
      expect(
        (readJsonFile(store.stateBackupFile)['current']
            as Map)['runtimeVersion'],
        '0.4.0',
      );
    });

    test('回退至基线后主备同目标，破坏主文件冷启动仍回落基线而非被弃用版', () async {
      final v2 = fixture.build(
        runtimeVersion: '0.4.0',
        distributionVersion: '0.4.0',
      );
      final store = makeStore();
      await store.activate(v2);

      final rolled = await store.rollback();
      expect(rolled, isNotNull);
      expect(rolled!.version, baseManifest.runtimeVersion);

      final primary = readStateJson(store);
      final backup = readJsonFile(store.stateBackupFile);
      expect(
        (primary['current'] as Map)['runtimeVersion'],
        baseManifest.runtimeVersion,
      );
      expect(primary['previous'], isNull);
      expect(
        (backup['current'] as Map)['runtimeVersion'],
        baseManifest.runtimeVersion,
      );
      expect(backup['previous'], isNull);
      expect(primary, equals(backup));

      // 主文件截断。
      final text = stateText(store);
      File(store.stateFile)
          .writeAsStringSync(text.substring(0, text.length ~/ 2));
      final afterCorrupt = await makeStore().locate();
      expect(afterCorrupt, isNotNull);
      expect(afterCorrupt!.version, baseManifest.runtimeVersion);
      expect(afterCorrupt.executablePath, _expectedExe(layout, baseManifest));

      // 主文件删除。
      File(store.stateFile).deleteSync();
      final afterDelete = await makeStore().locate();
      expect(afterDelete, isNotNull);
      expect(afterDelete!.version, baseManifest.runtimeVersion);
      expect(afterDelete.executablePath, _expectedExe(layout, baseManifest));
    });

    test('当前损坏回落 previous 后 rollback 不返回坏版或实际运行版，选择更低且不低于基线的可用版本', () async {
      final v07 = fixture.build(
        runtimeVersion: '0.7.0',
        distributionVersion: '0.7.0',
      );
      final v08 = fixture.build(
        runtimeVersion: '0.8.0',
        distributionVersion: '0.8.0',
      );
      final store = makeStore();
      await store.activate(v07);
      await store.activate(v08);
      corruptEntry('0.8.0');

      final restarted = makeStore();
      expect((await restarted.locate())!.version, '0.7.0');

      // 实际运行中的 v0.7 不能作为回退目标；损坏的 v0.8 更不允许。
      final prev = await restarted.previous();
      expect(prev, isNotNull);
      expect(prev!.version, baseManifest.runtimeVersion);

      final rolled = await restarted.rollback();
      expect(rolled, isNotNull);
      expect(rolled!.version, baseManifest.runtimeVersion);
      expect(rolled.version, isNot('0.8.0'));
      expect(rolled.version, isNot('0.7.0'));

      final json = readStateJson(restarted);
      expect(
        (json['current'] as Map)['runtimeVersion'],
        baseManifest.runtimeVersion,
      );
      expect(json['previous'], isNull);
      expect(
        (await makeStore().locate())!.version,
        baseManifest.runtimeVersion,
      );
      expect(
        (readJsonFile(restarted.stateBackupFile)['current']
            as Map)['runtimeVersion'],
        baseManifest.runtimeVersion,
      );
      // 损坏版本目录保留（无自动删除）。
      expect(
        Directory(_local(layout.runtimeDirectory('win', 'x64', '0.8.0')))
            .existsSync(),
        isTrue,
      );
    });

    test('前版目录损坏时 rollback 跳过坏前版回到可用基线', () async {
      final v07 = fixture.build(
        runtimeVersion: '0.7.0',
        distributionVersion: '0.7.0',
      );
      final v08 = fixture.build(
        runtimeVersion: '0.8.0',
        distributionVersion: '0.8.0',
      );
      final store = makeStore();
      await store.activate(v07);
      await store.activate(v08);
      corruptEntry('0.7.0');

      final restarted = makeStore();
      expect((await restarted.locate())!.version, '0.8.0');
      final rolled = await restarted.rollback();
      expect(rolled, isNotNull);
      expect(rolled!.version, baseManifest.runtimeVersion);
      expect(
        (await makeStore().locate())!.version,
        baseManifest.runtimeVersion,
      );
    });

    test('更高打包基线排除所有旧候选：previous/rollback 为 null、不写状态、activate 拒绝旧版', () async {
      final v1 = fixture.build(
        runtimeVersion: '0.4.0',
        distributionVersion: '0.4.0',
      );
      final v2 = fixture.build(
        runtimeVersion: '0.5.0',
        distributionVersion: '0.5.0',
      );
      final baseNew = fixture.build(
        runtimeVersion: '0.6.0',
        distributionVersion: '0.6.0',
      );

      final oldStore = makeStore();
      await oldStore.activate(v1);
      await oldStore.activate(v2);
      final beforePrimary = stateText(oldStore);
      final beforeBackup = File(oldStore.stateBackupFile).readAsStringSync();

      final newInstaller = DefaultAgentRuntimeInstaller(
        layout: layout,
        manifest: baseNew,
      );
      final newStore = makeStore(
        baseline: baseNew,
        installerOverride: newInstaller,
      );
      final located = await newStore.locate();
      expect(located, isNotNull);
      expect(located!.version, '0.6.0');
      expect(located.executablePath, _expectedExe(layout, baseNew));

      expect(await newStore.previous(), isNull);
      expect(await newStore.rollback(), isNull);
      expect(stateText(oldStore), beforePrimary);
      expect(File(oldStore.stateBackupFile).readAsStringSync(), beforeBackup);

      await expectLater(newStore.activate(v1), throwsVerificationFailed);
      await expectLater(newStore.activate(v2), throwsVerificationFailed);
      expect(stateText(oldStore), beforePrimary);

      // 更高基线尚未安装时也不得返回更低旧持久版本。
      Directory(_local(layout.runtimeDirectory('win', 'x64', '0.6.0')))
          .deleteSync(recursive: true);
      final noBaselineStore = makeStore(
        baseline: baseNew,
        installerOverride: newInstaller,
      );
      expect(await noBaselineStore.locate(), isNull);
      expect(await noBaselineStore.previous(), isNull);
      expect(await noBaselineStore.rollback(), isNull);
      expect(stateText(oldStore), beforePrimary);
    });

    test('单次操作同一树至多校验一次，跨操作不减校验', () async {
      final v1 = fixture.build(
        runtimeVersion: '0.4.0',
        distributionVersion: '0.4.0',
      );
      final v2 = fixture.build(
        runtimeVersion: '0.5.0',
        distributionVersion: '0.5.0',
      );
      final counting = _CountingInstaller(installer);
      final store = makeStore(installerOverride: counting);

      // 首次激活：仅核验候选一次（基线作为下限不核验）。
      await store.activate(v1);
      expect(counting.findInstalledCalls, 1);

      counting.findInstalledCalls = 0;
      expect((await store.locate())!.version, '0.4.0');
      expect(counting.findInstalledCalls, 1);

      // 跨操作不减校验：下一次 locate 仍重新核验当前树。
      counting.findInstalledCalls = 0;
      expect((await store.locate())!.version, '0.4.0');
      expect(counting.findInstalledCalls, 1);

      // rollback：current v1 一次 + 前版（base，与 baseline 同一树）一次。
      counting.findInstalledCalls = 0;
      expect((await store.rollback())!.version, baseManifest.runtimeVersion);
      expect(counting.findInstalledCalls, 2);

      counting.findInstalledCalls = 0;
      expect((await store.locate())!.version, baseManifest.runtimeVersion);
      expect(counting.findInstalledCalls, 1);

      // 升级 v2：current base 一次 + candidate v2 一次。
      counting.findInstalledCalls = 0;
      await store.activate(v2);
      expect(counting.findInstalledCalls, 2);

      // 当前 v2 损坏：locate 核验 current 失败一次 + previous(base) 一次。
      corruptEntry('0.5.0');
      counting.findInstalledCalls = 0;
      expect((await store.locate())!.version, baseManifest.runtimeVersion);
      expect(counting.findInstalledCalls, 2);

      // rollback：current 失败一次 + previous(base) 一次；baseline 不重复校验。
      counting.findInstalledCalls = 0;
      expect(await store.rollback(), isNull);
      expect(counting.findInstalledCalls, 2);
    });

    test('rollback 备份写入失败时抛 AgentStoreException 且主状态保持旧版本', () async {
      final v2 = fixture.build(
        runtimeVersion: '0.4.0',
        distributionVersion: '0.4.0',
      );
      final v3 = fixture.build(
        runtimeVersion: '0.5.0',
        distributionVersion: '0.5.0',
      );
      final store = makeStore();
      await store.activate(v2);
      await store.activate(v3);
      final before = stateText(store);

      // 备份路径被目录占住，备份替换失败。
      File(store.stateBackupFile).deleteSync();
      Directory(store.stateBackupFile).createSync(recursive: true);

      await expectLater(store.rollback(), throwsA(isA<AgentStoreException>()));
      expect(stateText(store), before);
      expect((await makeStore().locate())!.version, '0.5.0');

      Directory(store.stateBackupFile).deleteSync(recursive: true);
      final rolled = await store.rollback();
      expect(rolled, isNotNull);
      expect(rolled!.version, '0.4.0');
      expect((await makeStore().locate())!.version, '0.4.0');
      expect(
        (readJsonFile(store.stateBackupFile)['current']
            as Map)['runtimeVersion'],
        '0.4.0',
      );
    });

    test('主状态 rename 被占用失败时保留旧状态，释放后可重试（条件性）', () async {
      // 探测当前平台/文件系统是否阻止重命名被打开的文件；不阻止则跳过。
      final probe = File(
        '${tempRoot.path}${Platform.pathSeparator}rename-probe.txt',
      )..writeAsStringSync('probe');
      final probeHandle = probe.openSync(mode: FileMode.append);
      var renameBlocked = false;
      try {
        await probe.rename('${probe.path}.moved');
      } on FileSystemException {
        renameBlocked = true;
      } finally {
        probeHandle.closeSync();
      }
      if (!renameBlocked) return;

      final v2 = fixture.build(
        runtimeVersion: '0.4.0',
        distributionVersion: '0.4.0',
      );
      final v3 = fixture.build(
        runtimeVersion: '0.5.0',
        distributionVersion: '0.5.0',
      );
      final store = makeStore();
      await store.activate(v2);
      await store.activate(v3);

      final primaryHandle = File(store.stateFile)
          .openSync(mode: FileMode.append);
      try {
        await expectLater(
          store.rollback(),
          throwsA(isA<AgentStoreException>()),
        );
      } finally {
        primaryHandle.closeSync();
      }

      // 旧主文件仍可读取（未因直接删除目标而不可恢复）。
      final primary = readStateJson(store);
      expect((primary['current'] as Map)['runtimeVersion'], '0.5.0');
      expect((await makeStore().locate())!.version, '0.5.0');

      final rolled = await store.rollback();
      expect(rolled, isNotNull);
      expect(rolled!.version, '0.4.0');
      expect((await makeStore().locate())!.version, '0.4.0');
    });
  });
}

// ---------------------------------------------------------------------------
// 测试夹具
// ---------------------------------------------------------------------------

final class _Fixture {
  _Fixture(this.layout);

  final AgentHostLayout layout;

  Map<String, List<int>> filesFor(String distributionVersion) {
    final distInfoRow =
        'deepseek_harness_runtime_bin-$distributionVersion.dist-info';
    return <String, List<int>>{
      _entryPath: utf8.encode('entry-$distributionVersion'),
      _companionPath: utf8.encode('rg-$distributionVersion'),
      'deepseek_harness_runtime/runtime/win-x64/downloads.json': utf8.encode(
        '{"dist":"$distributionVersion"}',
      ),
      '$distInfoRow/licenses/LICENSE': utf8.encode('MIT-$distributionVersion'),
      '$distInfoRow/licenses/THIRD_PARTY_NOTICES.md': utf8.encode(
        'notices-$distributionVersion',
      ),
      '$distInfoRow/METADATA': utf8.encode('metadata-$distributionVersion'),
      'deepseek_harness_runtime/__init__.py': utf8.encode(
        'init-$distributionVersion',
      ),
      'deepseek_harness_runtime/_resources.py': utf8.encode(
        'resources-$distributionVersion',
      ),
      'deepseek_harness_runtime/deepseek-harness-runtime.json': utf8.encode(
        '{"runtime":"$distributionVersion"}',
      ),
    };
  }

  AgentRuntimeManifest build({
    required String runtimeVersion,
    required String distributionVersion,
    String platform = 'win',
    String arch = 'x64',
    bool install = true,
  }) {
    final files = filesFor(distributionVersion);
    final distInfoRow =
        'deepseek_harness_runtime_bin-$distributionVersion.dist-info';
    final fileName =
        'deepseek_harness_runtime_bin-$distributionVersion-'
        'py3-none-${platform == 'win' && arch == 'x64' ? 'win_amd64' : 'other'}.whl';
    final url =
        'https://files.pythonhosted.org/packages/ab/cd/'
        '${_sha('url:$distributionVersion')}/$fileName';
    final entryBytes = files[_entryPath]!;
    final companionBytes = files[_companionPath]!;
    final manifest = AgentRuntimeManifest(
      schemaVersion: 1,
      distributionVersion: distributionVersion,
      runtimeVersion: runtimeVersion,
      platform: platform,
      arch: arch,
      artifact: AgentRuntimeArtifact(
        kind: 'pypi-wheel',
        packageName: 'deepseek-harness-runtime-bin',
        version: distributionVersion,
        fileName: fileName,
        url: url,
        sizeBytes: 1024,
        sha256: _sha('artifact:$distributionVersion'),
      ),
      entry: AgentRuntimeEntry(
        path: _entryPath,
        sizeBytes: entryBytes.length,
        sha256: _shaBytes(entryBytes),
      ),
      companions: <AgentRuntimeEntry>[
        AgentRuntimeEntry(
          path: _companionPath,
          sizeBytes: companionBytes.length,
          sha256: _shaBytes(companionBytes),
        ),
      ],
      payload: <AgentRuntimePayloadFile>[
        for (final entry in files.entries)
          AgentRuntimePayloadFile(
            path: entry.key,
            sizeBytes: entry.value.length,
            sha256: _shaBytes(entry.value),
          ),
      ],
      licenses: AgentRuntimeLicenses(
        expression: 'MIT',
        licensePath: '$distInfoRow/licenses/LICENSE',
        thirdPartyNoticesPath: '$distInfoRow/licenses/THIRD_PARTY_NOTICES.md',
      ),
      source: const AgentRuntimeSourceInfo(
        registry: 'pypi',
        indexUrl: _pypiIndexUrl,
      ),
    );
    if (install) installTree(manifest, files);
    return manifest;
  }

  void installTree(
    AgentRuntimeManifest manifest,
    Map<String, List<int>> files,
  ) {
    final dirPath = _local(
      layout.runtimeDirectory(
        manifest.platform,
        manifest.arch,
        manifest.runtimeVersion,
      ),
    );
    final directory = Directory(dirPath);
    if (directory.existsSync()) directory.deleteSync(recursive: true);
    directory.createSync(recursive: true);
    for (final entry in files.entries) {
      final file = File(
        '$dirPath${Platform.pathSeparator}'
        '${entry.key.replaceAll('/', Platform.pathSeparator)}',
      );
      file.parent.createSync(recursive: true);
      file.writeAsBytesSync(entry.value);
    }
  }
}

final class _FakeInstaller implements AgentRuntimeInstaller {
  _FakeInstaller(this.onFind);

  final Future<ResolvedRuntime?> Function(AgentRuntimeManifest manifest) onFind;
  int findInstalledCalls = 0;
  AgentRuntimeManifest? lastManifest;

  @override
  Future<ResolvedRuntime?> findInstalled(AgentRuntimeManifest manifest) async {
    findInstalledCalls++;
    lastManifest = manifest;
    return onFind(manifest);
  }

  @override
  Future<void> install(
    AgentRuntimeManifest manifest, {
    void Function(AgentRuntimeInstallProgress progress)? onProgress,
  }) async {}
}

final class _CountingInstaller implements AgentRuntimeInstaller {
  _CountingInstaller(this._delegate);

  final AgentRuntimeInstaller _delegate;
  int findInstalledCalls = 0;

  @override
  Future<ResolvedRuntime?> findInstalled(AgentRuntimeManifest manifest) {
    findInstalledCalls++;
    return _delegate.findInstalled(manifest);
  }

  @override
  Future<void> install(
    AgentRuntimeManifest manifest, {
    void Function(AgentRuntimeInstallProgress progress)? onProgress,
  }) {
    return _delegate.install(manifest, onProgress: onProgress);
  }
}

final class _FakeLocator implements AgentRuntimeLocator {
  _FakeLocator(this.result);

  final ResolvedRuntime? result;
  int locateCalls = 0;

  @override
  Future<ResolvedRuntime?> locate() async {
    locateCalls++;
    return result;
  }
}

ResolvedRuntime _sentinelRuntime(String platform) => ResolvedRuntime(
  source: AgentRuntimeSource.pathDev,
  platform: platform,
  arch: 'x64',
  executablePath: '/sentinel/dsh',
  version: 'unknown',
  distributionVersion: null,
  verification: AgentRuntimeVerification.unverified,
);

AgentRuntimeManifest _copyManifest(
  AgentRuntimeManifest source, {
  String? runtimeVersion,
  String? distributionVersion,
  String? platform,
  String? arch,
  AgentRuntimeArtifact? artifact,
  AgentRuntimeEntry? entry,
  List<AgentRuntimeEntry>? companions,
  List<AgentRuntimePayloadFile>? payload,
  AgentRuntimeLicenses? licenses,
  AgentRuntimeSourceInfo? source_,
}) {
  return AgentRuntimeManifest(
    schemaVersion: source.schemaVersion,
    distributionVersion: distributionVersion ?? source.distributionVersion,
    runtimeVersion: runtimeVersion ?? source.runtimeVersion,
    platform: platform ?? source.platform,
    arch: arch ?? source.arch,
    artifact: artifact ?? source.artifact,
    entry: entry ?? source.entry,
    companions: companions ?? source.companions,
    payload: payload ?? source.payload,
    unpackedTotalBytes: source.unpackedTotalBytes,
    unpackedFileCount: source.unpackedFileCount,
    licenses: licenses ?? source.licenses,
    source: source_ ?? source.source,
    extra: source.extra,
  );
}

AgentRuntimeArtifact _copyArtifact(
  AgentRuntimeArtifact source, {
  String? kind,
  String? packageName,
  String? version,
  String? fileName,
  String? url,
  int? sizeBytes,
  String? sha256,
}) {
  return AgentRuntimeArtifact(
    kind: kind ?? source.kind,
    packageName: packageName ?? source.packageName,
    version: version ?? source.version,
    fileName: fileName ?? source.fileName,
    url: url ?? source.url,
    sizeBytes: sizeBytes ?? source.sizeBytes,
    sha256: sha256 ?? source.sha256,
  );
}

String _expectedExe(AgentHostLayout layout, AgentRuntimeManifest manifest) {
  final separator = Platform.pathSeparator;
  var base = _local(
    layout.runtimeDirectory(
      manifest.platform,
      manifest.arch,
      manifest.runtimeVersion,
    ),
  );
  while (base.length > 1 && base.endsWith(separator)) {
    base = base.substring(0, base.length - 1);
  }
  final relative = manifest.entry.path.replaceAll('/', separator);
  return base.isEmpty ? relative : '$base$separator$relative';
}

String _local(String path) => path.replaceAll('/', Platform.pathSeparator);

String _sha(String text) => _shaBytes(utf8.encode(text));

String _shaBytes(List<int> bytes) => sha256.convert(bytes).toString();
