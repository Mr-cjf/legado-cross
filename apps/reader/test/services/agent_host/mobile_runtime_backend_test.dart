import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/agent_host/agent_host.dart';
import 'package:legado_cross/services/agent_host/mobile_bridge_client.dart';
import 'package:legado_cross/services/agent_host/mobile_runtime_backend.dart';
import 'package:legado_cross/services/agent_host/runtime_release_catalog.dart';
import 'package:legado_cross/services/agent_host/runtime_update_backend.dart';

typedef _RequestHandler = Future<Map<String, dynamic>> Function(
  String op,
  Map<String, dynamic> fields,
);

final class _FakeBridge implements MobileRuntimeBridge {
  _FakeBridge({
    this.paired = true,
    _RequestHandler? onRequest,
    this.onPair,
    this.onUnpair,
    this.onIsPaired,
  }) : _onRequest = onRequest ?? _unexpected;

  bool paired;
  Future<void> Function(String pairingCode)? onPair;
  Future<void> Function()? onUnpair;
  Future<bool> Function()? onIsPaired;
  final _RequestHandler _onRequest;
  final List<({String op, Map<String, dynamic> fields})> requests = [];
  final List<String> pairedCodes = [];
  int unpairCalls = 0;
  int isPairedCalls = 0;

  static Future<Map<String, dynamic>> _unexpected(
    String op,
    Map<String, dynamic> fields,
  ) async {
    throw StateError('unexpected request: $op');
  }

  @override
  Future<bool> isPaired() async {
    isPairedCalls++;
    final callback = onIsPaired;
    if (callback != null) return callback();
    return paired;
  }

  @override
  Future<void> pair(String pairingCode) async {
    pairedCodes.add(pairingCode);
    final callback = onPair;
    if (callback != null) await callback(pairingCode);
  }

  @override
  Future<void> unpair() async {
    final callback = onUnpair;
    if (callback != null) await callback();
    unpairCalls++;
    paired = false;
  }

  @override
  Future<Map<String, dynamic>> request(
    String op, {
    Map<String, dynamic> fields = const {},
  }) async {
    requests.add((op: op, fields: fields));
    return _onRequest(op, fields);
  }

  List<String> get ops => requests.map((entry) => entry.op).toList();
}

final class _FakeCatalog implements RuntimeReleaseCatalog {
  _FakeCatalog(this.handler);

  final Future<RuntimeRelease?> Function({
    required String platform,
    required String arch,
    required String currentVersion,
  })
  handler;

  final List<({String platform, String arch, String currentVersion})> calls =
      [];

  @override
  Future<RuntimeRelease?> latest({
    required String platform,
    required String arch,
    required String currentVersion,
  }) {
    calls.add((platform: platform, arch: arch, currentVersion: currentVersion));
    return handler(
      platform: platform,
      arch: arch,
      currentVersion: currentVersion,
    );
  }
}

_FakeCatalog _emptyCatalog() => _FakeCatalog(
  ({required platform, required arch, required currentVersion}) async => null,
);

RuntimeRelease _release({
  String version = '0.4.0',
  String arch = 'arm64',
  String platform = 'linux',
  String? distributionVersion,
  String? sha256,
  String? uri,
}) {
  final dist =
      distributionVersion ??
      version.replaceAllMapped(
        RegExp(r'^(\d+\.\d+\.\d+)-rc\.(\d+)$'),
        (match) => '${match.group(1)}rc${match.group(2)}',
      );
  final tag = switch ((platform, arch)) {
    ('win', 'x64') => 'win_amd64',
    ('linux', 'x64') => 'manylinux_2_28_x86_64',
    ('linux', 'arm64') => 'manylinux_2_28_aarch64',
    _ => 'manylinux_2_28_aarch64',
  };
  return RuntimeRelease(
    runtimeVersion: version,
    distributionVersion: dist,
    platform: platform,
    arch: arch,
    uri: Uri.parse(
      uri ??
          'https://files.pythonhosted.org/packages/ab/cd/'
              'deepseek_harness_runtime_bin-$dist-py3-none-$tag.whl',
    ),
    sizeBytes: 1024,
    sha256: sha256 ?? List<String>.filled(64, 'a').join(),
  );
}

ResolvedRuntime _runtime({
  String arch = 'arm64',
  String version = '0.3.0-rc.2',
  AgentRuntimeSource source = AgentRuntimeSource.downloaded,
  AgentRuntimeVerification verification = AgentRuntimeVerification.verified,
  String platform = 'linux',
}) {
  return ResolvedRuntime(
    source: source,
    platform: platform,
    arch: arch,
    executablePath: MobileBridgeClient.executablePath(version),
    version: version,
    distributionVersion: null,
    verification: verification,
  );
}

Map<String, dynamic> _status({
  String arch = 'arm64',
  String? current = '0.3.0-rc.2',
  String? previous,
  bool ok = true,
}) {
  return <String, dynamic>{
    'ok': ok,
    'arch': arch,
    'current': current,
    'previous': previous,
  };
}

AndroidMobileRuntimeBackend _backend(
  _FakeBridge bridge, {
  RuntimeReleaseCatalog? catalog,
}) {
  return AndroidMobileRuntimeBackend(
    bridge: bridge,
    catalog: catalog ?? _emptyCatalog(),
  );
}

Matcher _hostError(AgentHostErrorCode code) => throwsA(
  isA<AgentHostException>().having((error) => error.code, 'code', code),
);

const String _ubuntuContainerHint = '在本机伴侣正在运行的同一个 Ubuntu 容器内';
const String _termuxHint = '不是 Termux 本身';
const String _defaultInstallDir = 'cd /opt/legado-dsh-mobile';
const String _installCommand = 'python3 mobile_runtime.py install';
const String _customRootInstallCommand =
    'python3 mobile_runtime.py install --root';
const String _customRootPlaceholder = '<数据目录>';

void _expectInstallGuideMessage(String message) {
  expect(message, contains(_ubuntuContainerHint));
  expect(message, contains(_termuxHint));
  expect(message, contains(_defaultInstallDir));
  expect(message, contains(_installCommand));
  expect(message, contains(_customRootInstallCommand));
  expect(message, contains(_customRootPlaceholder));
  expect(message, contains('与伴侣相同的数据目录'));
  expect(message, contains('不要原样输入'));
  expect(message, isNot(contains('cd 到该自定义目录')));
}

void main() {
  group('契约定性', () {
    test('isMobile 为 true，且实现 MobileRuntimeBackend / RuntimeUpdateBackend', () {
      final backend = _backend(_FakeBridge());
      expect(backend.isMobile, isTrue);
      expect(backend, isA<MobileRuntimeBackend>());
      expect(backend, isA<RuntimeUpdateBackend>());
      expect(backend, isA<AgentRuntimeLocator>());
    });
  });

  group('locate', () {
    test('未配对时友好抛错，且不发请求', () async {
      final bridge = _FakeBridge(paired: false);
      final backend = _backend(bridge);
      await expectLater(
        backend.locate,
        throwsA(
          isA<AgentHostException>()
              .having(
                (error) => error.code,
                'code',
                AgentHostErrorCode.runtimeUnavailable,
              )
              .having(
                (error) => error.message,
                'message',
                contains('尚未与本机伴侣配对'),
              )
              .having((error) => error.message, 'message', contains('配对码'))
              .having(
                (error) => error.message.toLowerCase(),
                'message',
                isNot(contains('not paired')),
              ),
        ),
      );
      expect(bridge.requests, isEmpty);
    });

    test('主机未安装 runtime（current 为 null）时给出明确的 Ubuntu 容器安装指引', () async {
      final bridge = _FakeBridge(
        onRequest: (op, fields) async => _status(current: null),
      );
      final backend = _backend(bridge);
      late AgentHostException captured;
      await expectLater(
        backend.locate,
        throwsA(
          isA<AgentHostException>()
              .having(
                (error) => error.code,
                'code',
                AgentHostErrorCode.runtimeUnavailable,
              )
              .having(
                (error) {
                  captured = error;
                  return error.message;
                },
                'message',
                contains('尚未安装 runtime'),
              ),
        ),
      );
      _expectInstallGuideMessage(captured.message);
      expect(bridge.ops, ['status']);
    });

    test('已配对：经 status 映射为已验证 downloaded 的 linux runtime', () async {
      for (final arch in ['x64', 'arm64']) {
        final bridge = _FakeBridge(
          onRequest: (op, fields) async => _status(arch: arch),
        );
        final backend = _backend(bridge);
        final runtime = await backend.locate();
        expect(bridge.ops, ['status']);
        expect(runtime, isNotNull);
        expect(runtime!.source, AgentRuntimeSource.downloaded);
        expect(runtime.verification, AgentRuntimeVerification.verified);
        expect(runtime.platform, 'linux');
        expect(runtime.arch, arch);
        expect(runtime.version, '0.3.0-rc.2');
        expect(runtime.distributionVersion, '0.3.0rc2');
        expect(
          runtime.executablePath,
          MobileBridgeClient.executablePath('0.3.0-rc.2'),
        );
      }
    });

    test('响应版本非法或架构不在 x64/arm64 时报脱敏协议错误', () async {
      final badVersion = _FakeBridge(
        onRequest: (op, fields) async => _status(current: 'not-a-version'),
      );
      await expectLater(
        _backend(badVersion).locate,
        _hostError(AgentHostErrorCode.protocolError),
      );

      final badArch = _FakeBridge(
        onRequest: (op, fields) async => _status(arch: 'ia32'),
      );
      await expectLater(
        _backend(badArch).locate,
        _hostError(AgentHostErrorCode.protocolError),
      );
    });
  });

  group('check', () {
    test('非托管来源不查询、不改状态，直接返回 null', () async {
      final bridge = _FakeBridge(onRequest: (op, fields) async => _status());
      final catalog = _FakeCatalog(
        ({required platform, required arch, required currentVersion}) async =>
            _release(),
      );
      final backend = _backend(bridge, catalog: catalog);
      for (final current in [
        _runtime(source: AgentRuntimeSource.env),
        _runtime(verification: AgentRuntimeVerification.unverified),
        _runtime(platform: 'win'),
        _runtime(arch: 'ia32'),
      ]) {
        expect(await backend.check(current), isNull);
      }
      expect(bridge.requests, isEmpty);
      expect(catalog.calls, isEmpty);
    });

    test('经 catalog.latest 查询 linux/<主机架构>，返回更新版本', () async {
      final release = _release(version: '0.4.0', arch: 'arm64');
      final bridge = _FakeBridge(
        onRequest: (op, fields) async => _status(arch: 'arm64'),
      );
      final catalog = _FakeCatalog(
        ({required platform, required arch, required currentVersion}) async =>
            release,
      );
      final backend = _backend(bridge, catalog: catalog);
      final result = await backend.check(_runtime(arch: 'arm64'));
      expect(result, release);
      expect(catalog.calls, hasLength(1));
      expect(catalog.calls.single.platform, 'linux');
      expect(catalog.calls.single.arch, 'arm64');
      expect(catalog.calls.single.currentVersion, '0.3.0-rc.2');
    });

    test('无新版本（catalog 返回 null 或不高于当前）返回 null', () async {
      final bridge = _FakeBridge(
        onRequest: (op, fields) async => _status(arch: 'x64'),
      );
      final nullCatalog = _FakeCatalog(
        ({required platform, required arch, required currentVersion}) async =>
            null,
      );
      expect(
        await _backend(
          bridge,
          catalog: nullCatalog,
        ).check(_runtime(arch: 'x64')),
        isNull,
      );

      final sameCatalog = _FakeCatalog(
        ({required platform, required arch, required currentVersion}) async =>
            _release(version: '0.3.0-rc.2', arch: 'x64'),
      );
      expect(
        await _backend(
          bridge,
          catalog: sameCatalog,
        ).check(_runtime(arch: 'x64')),
        isNull,
      );
    });

    test('主机架构与当前 runtime 跨架构不匹配时阻止', () async {
      final bridge = _FakeBridge(
        onRequest: (op, fields) async => _status(arch: 'x64'),
      );
      final catalog = _FakeCatalog(
        ({required platform, required arch, required currentVersion}) async =>
            _release(arch: 'x64'),
      );
      await expectLater(
        _backend(bridge, catalog: catalog).check(_runtime(arch: 'arm64')),
        _hostError(AgentHostErrorCode.protocolError),
      );
      expect(catalog.calls, isEmpty);
    });

    test('catalog 返回非本机架构的 release 时阻止', () async {
      final bridge = _FakeBridge(
        onRequest: (op, fields) async => _status(arch: 'arm64'),
      );
      final catalog = _FakeCatalog(
        ({required platform, required arch, required currentVersion}) async =>
            _release(version: '0.4.0', arch: 'x64'),
      );
      await expectLater(
        _backend(bridge, catalog: catalog).check(_runtime(arch: 'arm64')),
        throwsA(isA<AgentHostException>()),
      );
    });
  });

  group('stage', () {
    test('映射 stage 字段、返回 staged（不自动激活），并上报进度', () async {
      final bridge = _FakeBridge(
        onRequest: (op, fields) async {
          if (op == 'status') return _status(arch: 'arm64');
          if (op == 'stage') {
            return <String, dynamic>{
              ..._status(arch: 'arm64'),
              'staged': '0.4.0',
            };
          }
          throw StateError('unexpected $op');
        },
      );
      final release = _release(version: '0.4.0', arch: 'arm64');
      final backend = _backend(bridge);
      final phases = <AgentRuntimeInstallPhase>[];
      final messages = <String?>[];
      final candidate = await backend.stage(
        release,
        onProgress: (progress) {
          phases.add(progress.phase);
          messages.add(progress.message);
        },
      );
      expect(messages, ['正在请求本机伴侣下载并校验 runtime', 'runtime 0.4.0 已暂存到本机伴侣']);

      expect(bridge.ops, ['status', 'stage']);
      expect(bridge.ops, isNot(contains('activate')));
      final stageFields = bridge.requests[1].fields;
      expect(stageFields, <String, dynamic>{
        'release': <String, dynamic>{
          'runtimeVersion': '0.4.0',
          'distributionVersion': '0.4.0',
          'platform': 'linux',
          'arch': 'arm64',
          'uri': release.uri.toString(),
          'sizeBytes': 1024,
          'sha256': release.sha256,
        },
      });
      expect(phases, [
        AgentRuntimeInstallPhase.downloading,
        AgentRuntimeInstallPhase.completed,
      ]);
      expect(candidate.source, AgentRuntimeSource.downloaded);
      expect(candidate.verification, AgentRuntimeVerification.verified);
      expect(candidate.platform, 'linux');
      expect(candidate.arch, 'arm64');
      expect(candidate.version, '0.4.0');
      expect(
        candidate.executablePath,
        MobileBridgeClient.executablePath('0.4.0'),
      );
    });

    test('跨架构 release 阻止（host x64 vs release arm64）且不发起 stage', () async {
      final bridge = _FakeBridge(
        onRequest: (op, fields) async => _status(arch: 'x64'),
      );
      await expectLater(
        _backend(bridge).stage(_release(arch: 'arm64')),
        _hostError(AgentHostErrorCode.runtimeInstallFailed),
      );
      expect(bridge.ops, ['status']);
    });

    test('非 linux 平台或非法架构 release 被拒绝，不发任何请求', () async {
      final bridge = _FakeBridge();
      await expectLater(
        _backend(bridge).stage(_release(platform: 'win', arch: 'x64')),
        _hostError(AgentHostErrorCode.runtimeInstallFailed),
      );
      await expectLater(
        _backend(bridge).stage(_release(arch: 'ia32')),
        _hostError(AgentHostErrorCode.runtimeInstallFailed),
      );
      expect(bridge.requests, isEmpty);
    });

    test('来源/校验信息非法（如 sha256/URI 非官方）被拒绝', () async {
      final bridge = _FakeBridge();
      await expectLater(
        _backend(bridge)
            .stage(_release(sha256: List<String>.filled(64, 'Z').join())),
        _hostError(AgentHostErrorCode.runtimeVerificationFailed),
      );
      await expectLater(
        _backend(bridge)
            .stage(_release(uri: 'https://evil.example/runtime.whl')),
        _hostError(AgentHostErrorCode.runtimeVerificationFailed),
      );
      expect(bridge.requests, isEmpty);
    });

    test('非升级版本（等于或低于当前）被拒绝', () async {
      final bridge = _FakeBridge(
        onRequest: (op, fields) async => _status(current: '0.4.0'),
      );
      await expectLater(
        _backend(bridge).stage(_release(version: '0.4.0')),
        _hostError(AgentHostErrorCode.runtimeInstallFailed),
      );
      await expectLater(
        _backend(bridge).stage(_release(version: '0.3.9')),
        _hostError(AgentHostErrorCode.runtimeInstallFailed),
      );
      expect(bridge.ops, ['status', 'status']);
    });

    test('主机无当前 runtime 时给出明确的 Ubuntu 容器安装指引', () async {
      final bridge = _FakeBridge(
        onRequest: (op, fields) async => _status(current: null),
      );
      late AgentHostException captured;
      await expectLater(
        _backend(bridge).stage(_release()),
        throwsA(
          isA<AgentHostException>()
              .having(
                (error) => error.code,
                'code',
                AgentHostErrorCode.runtimeInstallFailed,
              )
              .having(
                (error) {
                  captured = error;
                  return error.message;
                },
                'message',
                contains('尚未安装当前 runtime'),
              ),
        ),
      );
      _expectInstallGuideMessage(captured.message);
      expect(bridge.ops, ['status']);
    });

    test('stage 响应不合规（staged 不匹配/架构不匹配/擅自切换 current）报脱敏错误', () async {
      Future<void> expectProtocol(Map<String, dynamic> stageResponse) async {
        final bridge = _FakeBridge(
          onRequest: (op, fields) async {
            if (op == 'status') return _status(arch: 'arm64');
            return stageResponse;
          },
        );
        await expectLater(
          _backend(bridge).stage(_release()),
          _hostError(AgentHostErrorCode.protocolError),
        );
      }

      await expectProtocol(<String, dynamic>{
        ..._status(arch: 'arm64'),
        'staged': '0.5.0',
      });
      await expectProtocol(<String, dynamic>{
        ..._status(arch: 'x64'),
        'staged': '0.4.0',
      });
      await expectProtocol(<String, dynamic>{
        ..._status(arch: 'arm64', current: '0.4.0'),
        'staged': '0.4.0',
      });
      await expectProtocol(<String, dynamic>{
        ..._status(arch: 'arm64'),
        'staged': 'garbage',
      });
      await expectProtocol(<String, dynamic>{
        ..._status(arch: 'arm64', ok: false),
        'staged': '0.4.0',
      });
      await expectProtocol(<String, dynamic>{
        ..._status(arch: 'arm64'),
        'staged': '',
      });
    });
  });

  group('activate', () {
    Future<_FakeBridge> stagedBridge({
      String activateCurrent = '0.4.0',
      bool ok = true,
    }) async {
      final bridge = _FakeBridge(
        onRequest: (op, fields) async {
          if (op == 'status') return _status(arch: 'arm64');
          if (op == 'stage') {
            return <String, dynamic>{
              ..._status(arch: 'arm64'),
              'staged': '0.4.0',
            };
          }
          if (op == 'activate') {
            return _status(
              arch: 'arm64',
              current: activateCurrent,
              previous: '0.3.0-rc.2',
              ok: ok,
            );
          }
          throw StateError('unexpected $op');
        },
      );
      return bridge;
    }

    test('stage 后 activate 传 version 字段，成功后清除 staged', () async {
      final bridge = await stagedBridge();
      final backend = _backend(bridge);
      final candidate = await backend.stage(_release());
      await backend.activate(candidate);

      expect(bridge.ops, ['status', 'stage', 'activate']);
      expect(bridge.requests.last.fields, <String, dynamic>{
        'version': '0.4.0',
      });

      await expectLater(
        backend.activate(candidate),
        _hostError(AgentHostErrorCode.invalidArgument),
      );
    });

    test('无 staged 时拒绝激活且不发请求', () async {
      final bridge = await stagedBridge();
      final backend = _backend(bridge);
      await expectLater(
        backend.activate(_runtime(version: '0.4.0')),
        _hostError(AgentHostErrorCode.invalidArgument),
      );
      expect(bridge.requests, isEmpty);
    });

    test('候选与已 stage 不一致时拒绝激活', () async {
      final bridge = await stagedBridge();
      final backend = _backend(bridge);
      await backend.stage(_release());
      bridge.requests.clear();
      await expectLater(
        backend.activate(_runtime(version: '0.5.0')),
        _hostError(AgentHostErrorCode.invalidArgument),
      );
      await expectLater(
        backend.activate(_runtime(version: '0.4.0', arch: 'x64')),
        _hostError(AgentHostErrorCode.invalidArgument),
      );
      expect(bridge.requests, isEmpty);
    });

    test('非托管候选（非 linux / 非 verified / 非 downloaded）被拒绝', () async {
      final bridge = await stagedBridge();
      final backend = _backend(bridge);
      await backend.stage(_release());
      bridge.requests.clear();
      for (final candidate in [
        _runtime(version: '0.4.0', source: AgentRuntimeSource.env),
        _runtime(
          version: '0.4.0',
          verification: AgentRuntimeVerification.unverified,
        ),
        _runtime(version: '0.4.0', platform: 'win'),
      ]) {
        await expectLater(
          backend.activate(candidate),
          _hostError(AgentHostErrorCode.invalidArgument),
        );
      }
      expect(bridge.requests, isEmpty);
    });

    test('主机未确认激活（current 不符 / ok:false）时抛脱敏错误并保留 staged', () async {
      var activateCurrent = '0.3.0-rc.2';
      final bridge = _FakeBridge(
        onRequest: (op, fields) async {
          if (op == 'status') return _status(arch: 'arm64');
          if (op == 'stage') {
            return <String, dynamic>{
              ..._status(arch: 'arm64'),
              'staged': '0.4.0',
            };
          }
          if (op == 'activate') {
            return _status(
              arch: 'arm64',
              current: activateCurrent,
              previous: '0.3.0-rc.2',
            );
          }
          throw StateError('unexpected $op');
        },
      );
      final backend = _backend(bridge);
      final candidate = await backend.stage(_release());
      await expectLater(
        backend.activate(candidate),
        _hostError(AgentHostErrorCode.protocolError),
      );
      // stage 未清除：主机修正后同一候选可直接重试激活成功。
      activateCurrent = '0.4.0';
      await backend.activate(candidate);
      expect(bridge.ops, ['status', 'stage', 'activate', 'activate']);

      final rejected = await stagedBridge(ok: false);
      final rejectedBackend = _backend(rejected);
      final candidate2 = await rejectedBackend.stage(_release());
      await expectLater(
        rejectedBackend.activate(candidate2),
        _hostError(AgentHostErrorCode.protocolError),
      );
    });
  });

  group('previous / rollback', () {
    test('previous 返回主机上一版本（不触发 rollback）', () async {
      final bridge = _FakeBridge(
        onRequest: (op, fields) async =>
            _status(arch: 'x64', current: '0.4.0', previous: '0.3.0-rc.2'),
      );
      final backend = _backend(bridge);
      final previous = await backend.previous();
      expect(previous, isNotNull);
      expect(previous!.version, '0.3.0-rc.2');
      expect(previous.arch, 'x64');
      expect(previous.source, AgentRuntimeSource.downloaded);
      expect(previous.verification, AgentRuntimeVerification.verified);
      expect(previous.platform, 'linux');
      expect(bridge.ops, ['status']);
    });

    test('previous 为 null 时返回 null', () async {
      final bridge = _FakeBridge(
        onRequest: (op, fields) async => _status(previous: null),
      );
      expect(await _backend(bridge).previous(), isNull);
    });

    test('rollback 无参数调用，成功后返回回退目标版本', () async {
      var rolledBack = false;
      final bridge = _FakeBridge(
        onRequest: (op, fields) async {
          if (op == 'status') {
            return _status(
              arch: 'arm64',
              current: rolledBack ? '0.3.0-rc.2' : '0.4.0',
              previous: rolledBack ? null : '0.3.0-rc.2',
            );
          }
          if (op == 'rollback') {
            rolledBack = true;
            return _status(
              arch: 'arm64',
              current: '0.3.0-rc.2',
              previous: null,
            );
          }
          throw StateError('unexpected $op');
        },
      );
      final backend = _backend(bridge);
      final result = await backend.rollback();
      expect(result, isNotNull);
      expect(result!.version, '0.3.0-rc.2');
      expect(result.arch, 'arm64');
      expect(result.source, AgentRuntimeSource.downloaded);
      expect(result.verification, AgentRuntimeVerification.verified);
      expect(bridge.ops, ['status', 'rollback']);
      expect(bridge.requests[1].fields, isEmpty);
    });

    test('无上一版时 rollback 返回 null 且不调用主机 rollback', () async {
      final bridge = _FakeBridge(
        onRequest: (op, fields) async => _status(previous: null),
      );
      expect(await _backend(bridge).rollback(), isNull);
      expect(bridge.ops, ['status']);
    });

    test('rollback 响应 current 非上一版本或架构不匹配时报脱敏错误', () async {
      Future<void> expectProtocol(Map<String, dynamic> rollbackResponse) async {
        final bridge = _FakeBridge(
          onRequest: (op, fields) async {
            if (op == 'status') {
              return _status(
                arch: 'arm64',
                current: '0.4.0',
                previous: '0.3.0-rc.2',
              );
            }
            return rollbackResponse;
          },
        );
        await expectLater(
          _backend(bridge).rollback(),
          _hostError(AgentHostErrorCode.protocolError),
        );
      }

      await expectProtocol(
        _status(arch: 'arm64', current: '0.4.0', previous: '0.3.0-rc.2'),
      );
      await expectProtocol(
        _status(arch: 'x64', current: '0.3.0-rc.2', previous: null),
      );
      await expectProtocol(
        _status(arch: 'arm64', current: null, previous: '0.3.0-rc.2'),
      );
    });

    test('rollback 成功后清除 staged（再次 activate 需重新 stage）', () async {
      final bridge = _FakeBridge(
        onRequest: (op, fields) async {
          if (op == 'status') {
            return _status(
              arch: 'arm64',
              current: '0.4.0',
              previous: '0.3.0-rc.2',
            );
          }
          if (op == 'stage') {
            return <String, dynamic>{
              ..._status(
                arch: 'arm64',
                current: '0.4.0',
                previous: '0.3.0-rc.2',
              ),
              'staged': '0.5.0',
            };
          }
          if (op == 'rollback') {
            return _status(
              arch: 'arm64',
              current: '0.3.0-rc.2',
              previous: null,
            );
          }
          throw StateError('unexpected $op');
        },
      );
      final backend = _backend(bridge);
      await backend.stage(_release(version: '0.5.0'));
      await backend.rollback();
      bridge.requests.clear();
      await expectLater(
        backend.activate(_runtime(version: '0.5.0')),
        _hostError(AgentHostErrorCode.invalidArgument),
      );
      expect(bridge.requests, isEmpty);
    });
  });

  group('配对管理与脱敏错误', () {
    test('isPaired / pair / unpair 委托桥接，unpair 清除 staged', () async {
      final bridge = _FakeBridge(
        paired: false,
        onRequest: (op, fields) async {
          if (op == 'status') return _status(arch: 'arm64');
          return <String, dynamic>{
            ..._status(arch: 'arm64'),
            'staged': '0.4.0',
          };
        },
      );
      final backend = _backend(bridge);
      expect(await backend.isPaired(), isFalse);
      await backend.pair('123456');
      expect(bridge.pairedCodes, ['123456']);
      bridge.paired = true;
      expect(await backend.isPaired(), isTrue);

      final candidate = await backend.stage(_release());
      await backend.unpair();
      expect(bridge.unpairCalls, 1);
      expect(await backend.isPaired(), isFalse);
      bridge.requests.clear();
      await expectLater(
        backend.activate(candidate),
        _hostError(AgentHostErrorCode.invalidArgument),
      );
      expect(bridge.requests, isEmpty);
    });

    test('桥接非契约异常被包装为脱敏错误，不泄露内部细节与配对码', () async {
      final bridge = _FakeBridge(
        onRequest: (op, fields) async =>
            throw StateError('secret-token-123456 leaked'),
      );
      await expectLater(
        _backend(bridge).locate,
        throwsA(
          isA<AgentHostException>()
              .having(
                (error) => error.code,
                'code',
                AgentHostErrorCode.protocolError,
              )
              .having(
                (error) => error.message,
                'message',
                isNot(contains('secret-token')),
              )
              .having(
                (error) => error.message,
                'message',
                contains('请确认本机伴侣正在运行并保持前台'),
              )
              .having(
                (error) => error.message,
                'message',
                isNot(contains('尚未与本机伴侣配对')),
              ),
        ),
      );

      final pairBridge = _FakeBridge(
        paired: false,
        onPair: (code) async => throw StateError('pairing code $code rejected'),
      );
      await expectLater(
        _backend(pairBridge).pair('654321'),
        throwsA(
          isA<AgentHostException>()
              .having(
                (error) => error.code,
                'code',
                AgentHostErrorCode.runtimeUnavailable,
              )
              .having(
                (error) => error.message,
                'message',
                isNot(contains('654321')),
              ),
        ),
      );
    });

    test('主机返回 ok:false 或非法 previous 时报脱敏错误（不回显主机内容）', () async {
      final rejected = _FakeBridge(
        onRequest: (op, fields) async =>
            _status(ok: false, previous: 'sensitive-host-value'),
      );
      await expectLater(
        _backend(rejected).locate,
        throwsA(
          isA<AgentHostException>().having(
            (error) => error.message,
            'message',
            isNot(contains('sensitive-host-value')),
          ),
        ),
      );

      final badPrevious = _FakeBridge(
        onRequest: (op, fields) async => _status(previous: '../escape'),
      );
      await expectLater(
        _backend(badPrevious).previous,
        _hostError(AgentHostErrorCode.protocolError),
      );
    });
  });

  group('跨进程更新可靠性', () {
    test('check 时主机 current 与传入 current 不一致：提示刷新且不调用 catalog', () async {
      final bridge = _FakeBridge(
        onRequest: (op, fields) async =>
            _status(arch: 'arm64', current: '0.3.0-rc.1'),
      );
      final catalog = _FakeCatalog(
        ({required platform, required arch, required currentVersion}) async =>
            _release(version: '0.4.0'),
      );
      await expectLater(
        _backend(
          bridge,
          catalog: catalog,
        ).check(_runtime(version: '0.3.0-rc.2')),
        throwsA(
          isA<AgentHostException>()
              .having(
                (error) => error.code,
                'code',
                AgentHostErrorCode.runtimeUnavailable,
              )
              .having(
                (error) => error.message,
                'message',
                contains('刷新 runtime 状态后重试'),
              )
              .having(
                (error) => error.message,
                'message',
                contains('0.3.0-rc.1'),
              )
              .having(
                (error) => error.message,
                'message',
                contains('0.3.0-rc.2'),
              )
              .having(
                (error) => error.message.toLowerCase(),
                'message',
                isNot(contains('refresh')),
              ),
        ),
      );
      expect(catalog.calls, isEmpty);

      final noneBridge = _FakeBridge(
        onRequest: (op, fields) async => _status(arch: 'arm64', current: null),
      );
      await expectLater(
        _backend(
          noneBridge,
          catalog: catalog,
        ).check(_runtime(version: '0.3.0-rc.2')),
        _hostError(AgentHostErrorCode.runtimeUnavailable),
      );
      expect(catalog.calls, isEmpty);
    });

    test('重配对另一伴侣后旧 staged 不再可用', () async {
      final bridge = _FakeBridge(
        onRequest: (op, fields) async {
          if (op == 'status') return _status(arch: 'arm64');
          if (op == 'stage') {
            return <String, dynamic>{
              ..._status(arch: 'arm64'),
              'staged': '0.4.0',
            };
          }
          throw StateError('unexpected $op');
        },
      );
      final backend = _backend(bridge);
      final candidate = await backend.stage(_release());
      await backend.pair('LD1.other-partner-code');
      expect(bridge.pairedCodes, ['LD1.other-partner-code']);

      bridge.requests.clear();
      await expectLater(
        backend.activate(candidate),
        _hostError(AgentHostErrorCode.invalidArgument),
      );
      expect(bridge.requests, isEmpty);
    });

    test('重配对失败时保留旧 staged', () async {
      final bridge = _FakeBridge(
        onPair: (code) async => throw AgentHostException(
          AgentHostErrorCode.rpcError,
          'pair rejected',
        ),
        onRequest: (op, fields) async {
          if (op == 'status') return _status(arch: 'arm64');
          if (op == 'stage') {
            return <String, dynamic>{
              ..._status(arch: 'arm64'),
              'staged': '0.4.0',
            };
          }
          if (op == 'activate') {
            return _status(
              arch: 'arm64',
              current: '0.4.0',
              previous: '0.3.0-rc.2',
            );
          }
          throw StateError('unexpected $op');
        },
      );
      final backend = _backend(bridge);
      final candidate = await backend.stage(_release());
      await expectLater(
        backend.pair('LD1.bad'),
        _hostError(AgentHostErrorCode.rpcError),
      );
      await backend.activate(candidate);
      expect(bridge.ops, ['status', 'stage', 'activate']);
    });

    test('activate 响应断连但主机已激活：只读 status 核对一次后正常返回，不重发 activate', () async {
      var hostCurrent = '0.3.0-rc.2';
      var activateCalls = 0;
      final bridge = _FakeBridge(
        onRequest: (op, fields) async {
          if (op == 'status') {
            return _status(
              arch: 'arm64',
              current: hostCurrent,
              previous: hostCurrent == '0.4.0' ? '0.3.0-rc.2' : null,
            );
          }
          if (op == 'stage') {
            return <String, dynamic>{
              ..._status(arch: 'arm64', current: hostCurrent),
              'staged': '0.4.0',
            };
          }
          if (op == 'activate') {
            activateCalls++;
            hostCurrent = '0.4.0';
            throw AgentHostException(
              AgentHostErrorCode.hostExited,
              '本机伴侣提前关闭了连接，请重试',
            );
          }
          throw StateError('unexpected $op');
        },
      );
      final backend = _backend(bridge);
      final candidate = await backend.stage(_release());
      await backend.activate(candidate);

      expect(activateCalls, 1);
      expect(bridge.ops, ['status', 'stage', 'activate', 'status']);

      // staged 已清除：不会再次激活。
      bridge.requests.clear();
      await expectLater(
        backend.activate(candidate),
        _hostError(AgentHostErrorCode.invalidArgument),
      );
      expect(bridge.requests, isEmpty);
    });

    test('activate 响应断连且 status 仍为旧版本：报状态无法确认并提示重连，不宣称恢复、不重发', () async {
      var activateCalls = 0;
      final bridge = _FakeBridge(
        onRequest: (op, fields) async {
          if (op == 'status') return _status(arch: 'arm64');
          if (op == 'stage') {
            return <String, dynamic>{
              ..._status(arch: 'arm64'),
              'staged': '0.4.0',
            };
          }
          if (op == 'activate') {
            activateCalls++;
            throw AgentHostException(
              AgentHostErrorCode.rpcTimeout,
              '等待本机伴侣响应超时，请稍后重试',
            );
          }
          throw StateError('unexpected $op');
        },
      );
      final backend = _backend(bridge);
      final candidate = await backend.stage(_release());
      await expectLater(
        backend.activate(candidate),
        throwsA(
          isA<AgentHostException>()
              .having(
                (error) => error.code,
                'code',
                AgentHostErrorCode.runtimeUnavailable,
              )
              .having((error) => error.message, 'message', contains('无法确认'))
              .having((error) => error.message, 'message', contains('重新连接'))
              .having(
                (error) => error.message,
                'message',
                isNot(contains('已恢复')),
              )
              .having(
                (error) => error.message,
                'message',
                isNot(contains('成功')),
              ),
        ),
      );
      expect(activateCalls, 1);
      expect(bridge.ops, ['status', 'stage', 'activate', 'status']);
    });

    test(
      'activate 应答丢失且回查仍无法确认时抛出 RuntimeStateUnconfirmedException，保持原错误码与提示',
      () async {
        var activateCalls = 0;
        final bridge = _FakeBridge(
          onRequest: (op, fields) async {
            if (op == 'status') return _status(arch: 'arm64');
            if (op == 'stage') {
              return <String, dynamic>{
                ..._status(arch: 'arm64'),
                'staged': '0.4.0',
              };
            }
            if (op == 'activate') {
              activateCalls++;
              throw AgentHostException(
                AgentHostErrorCode.hostExited,
                '本机伴侣提前关闭了连接，请重试',
              );
            }
            throw StateError('unexpected $op');
          },
        );
        final backend = _backend(bridge);
        final candidate = await backend.stage(_release());
        await expectLater(
          backend.activate(candidate),
          throwsA(
            isA<RuntimeStateUnconfirmedException>()
                .having(
                  (error) => error.code,
                  'code',
                  AgentHostErrorCode.runtimeUnavailable,
                )
                .having((error) => error.message, 'message', contains('无法确认'))
                .having((error) => error.message, 'message', contains('重新连接'))
                .having(
                  (error) => error.message,
                  'message',
                  isNot(contains('已恢复')),
                ),
          ),
        );
        expect(activateCalls, 1);
        expect(bridge.ops, ['status', 'stage', 'activate', 'status']);
      },
    );

    test('activate 响应断连且 status 回查失败或架构不符：报无法确认，不重发', () async {
      var statusCalls = 0;
      var activateCalls = 0;
      final bridge = _FakeBridge(
        onRequest: (op, fields) async {
          if (op == 'status') {
            statusCalls++;
            if (statusCalls == 1) return _status(arch: 'arm64');
            throw AgentHostException(AgentHostErrorCode.hostExited, '连接断开');
          }
          if (op == 'stage') {
            return <String, dynamic>{
              ..._status(arch: 'arm64'),
              'staged': '0.4.0',
            };
          }
          if (op == 'activate') {
            activateCalls++;
            throw AgentHostException(AgentHostErrorCode.hostNotStarted, '连接丢失');
          }
          throw StateError('unexpected $op');
        },
      );
      final backend = _backend(bridge);
      final candidate = await backend.stage(_release());
      await expectLater(
        backend.activate(candidate),
        throwsA(
          isA<AgentHostException>()
              .having(
                (error) => error.code,
                'code',
                AgentHostErrorCode.runtimeUnavailable,
              )
              .having((error) => error.message, 'message', contains('无法确认')),
        ),
      );
      expect(activateCalls, 1);

      var badArchCalls = 0;
      var badArchActivate = 0;
      final badArch = _FakeBridge(
        onRequest: (op, fields) async {
          if (op == 'status') {
            badArchCalls++;
            return badArchCalls == 1
                ? _status(arch: 'arm64')
                : _status(
                    arch: 'x64',
                    current: '0.4.0',
                    previous: '0.3.0-rc.2',
                  );
          }
          if (op == 'stage') {
            return <String, dynamic>{
              ..._status(arch: 'arm64'),
              'staged': '0.4.0',
            };
          }
          if (op == 'activate') {
            badArchActivate++;
            throw AgentHostException(AgentHostErrorCode.hostExited, '连接断开');
          }
          throw StateError('unexpected $op');
        },
      );
      final badArchBackend = _backend(badArch);
      final badArchCandidate = await badArchBackend.stage(_release());
      await expectLater(
        badArchBackend.activate(badArchCandidate),
        _hostError(AgentHostErrorCode.runtimeUnavailable),
      );
      expect(badArchActivate, 1);
    });

    test('activate 被主机明确拒绝（rpcError）时不回查 status，原样抛出', () async {
      final bridge = _FakeBridge(
        onRequest: (op, fields) async {
          if (op == 'status') return _status(arch: 'arm64');
          if (op == 'stage') {
            return <String, dynamic>{
              ..._status(arch: 'arm64'),
              'staged': '0.4.0',
            };
          }
          if (op == 'activate') {
            throw AgentHostException(
              AgentHostErrorCode.rpcError,
              '本机伴侣未接受本次请求',
            );
          }
          throw StateError('unexpected $op');
        },
      );
      final backend = _backend(bridge);
      final candidate = await backend.stage(_release());
      await expectLater(
        backend.activate(candidate),
        throwsA(
          isA<AgentHostException>()
              .having(
                (error) => error,
                'type',
                isNot(isA<RuntimeStateUnconfirmedException>()),
              )
              .having(
                (error) => error.code,
                'code',
                AgentHostErrorCode.rpcError,
              ),
        ),
      );
      expect(bridge.ops, ['status', 'stage', 'activate']);
    });

    test(
      'rollback 响应断连但主机已回退：只读 status 核对一次后返回目标 runtime，不重发 rollback',
      () async {
        var hostCurrent = '0.4.0';
        String? hostPrevious = '0.3.0-rc.2';
        var rollbackCalls = 0;
        final bridge = _FakeBridge(
          onRequest: (op, fields) async {
            if (op == 'status') {
              return _status(
                arch: 'arm64',
                current: hostCurrent,
                previous: hostPrevious,
              );
            }
            if (op == 'rollback') {
              rollbackCalls++;
              hostCurrent = hostPrevious!;
              hostPrevious = null;
              throw AgentHostException(
                AgentHostErrorCode.hostExited,
                '本机伴侣提前关闭了连接，请重试',
              );
            }
            throw StateError('unexpected $op');
          },
        );
        final backend = _backend(bridge);
        final restored = await backend.rollback();
        expect(restored, isNotNull);
        expect(restored!.version, '0.3.0-rc.2');
        expect(restored.arch, 'arm64');
        expect(restored.platform, 'linux');
        expect(restored.source, AgentRuntimeSource.downloaded);
        expect(restored.verification, AgentRuntimeVerification.verified);
        expect(rollbackCalls, 1);
        expect(bridge.ops, ['status', 'rollback', 'status']);

        // 回退已确认成功后再次调用 rollback 为幂等空操作，不重发有副作用请求。
        expect(await backend.rollback(), isNull);
        expect(rollbackCalls, 1);
        expect(bridge.ops, ['status', 'rollback', 'status', 'status']);
      },
    );

    test('rollback 响应断连且 status 未确认回退或回查失败：报无法确认并提示重连，不重发', () async {
      var rollbackCalls = 0;
      final bridge = _FakeBridge(
        onRequest: (op, fields) async {
          if (op == 'status') {
            return _status(
              arch: 'arm64',
              current: '0.4.0',
              previous: '0.3.0-rc.2',
            );
          }
          if (op == 'rollback') {
            rollbackCalls++;
            throw AgentHostException(AgentHostErrorCode.rpcTimeout, '超时');
          }
          throw StateError('unexpected $op');
        },
      );
      final backend = _backend(bridge);
      await expectLater(
        backend.rollback(),
        throwsA(
          isA<RuntimeStateUnconfirmedException>()
              .having(
                (error) => error.code,
                'code',
                AgentHostErrorCode.runtimeUnavailable,
              )
              .having((error) => error.message, 'message', contains('无法确认'))
              .having((error) => error.message, 'message', contains('重新连接'))
              .having(
                (error) => error.message,
                'message',
                isNot(contains('已恢复')),
              ),
        ),
      );
      expect(rollbackCalls, 1);
      expect(bridge.ops, ['status', 'rollback', 'status']);

      // 回退结果无法确认后再次调用 rollback 不会重发有副作用的请求：
      // 首次 status 已更新时可正常确认目标，否则为幂等无上一版。
      var statusCalls = 0;
      var failRollbackCalls = 0;
      final failStatus = _FakeBridge(
        onRequest: (op, fields) async {
          if (op == 'status') {
            statusCalls++;
            if (statusCalls == 1) {
              return _status(
                arch: 'arm64',
                current: '0.4.0',
                previous: '0.3.0-rc.2',
              );
            }
            throw AgentHostException(AgentHostErrorCode.hostExited, '断开');
          }
          if (op == 'rollback') {
            failRollbackCalls++;
            throw AgentHostException(AgentHostErrorCode.hostExited, '断开');
          }
          throw StateError('unexpected $op');
        },
      );
      await expectLater(
        _backend(failStatus).rollback(),
        throwsA(
          isA<RuntimeStateUnconfirmedException>()
              .having(
                (error) => error.code,
                'code',
                AgentHostErrorCode.runtimeUnavailable,
              )
              .having((error) => error.message, 'message', contains('无法确认')),
        ),
      );
      expect(failRollbackCalls, 1);
      expect(failStatus.ops, ['status', 'rollback', 'status']);
    });

    test('已保存配对但伴侣无法连接时，locate 返回“正在运行并保持前台”的可操作提示，不称未配对', () async {
      const failures = <(AgentHostErrorCode, String)>[
        (AgentHostErrorCode.credentialsInvalid, '无法安全连接本机伴侣，请确认伴侣正在运行并重新配对'),
        (AgentHostErrorCode.rpcTimeout, '连接本机伴侣超时，请稍后重试'),
        (AgentHostErrorCode.hostNotStarted, '与本机伴侣的连接已断开，请重试'),
        (AgentHostErrorCode.hostExited, '本机伴侣提前关闭了连接，请重试'),
      ];
      final unreachableMatcher = throwsA(
        isA<AgentRuntimeException>()
            .having(
              (error) => error.code,
              'code',
              AgentHostErrorCode.runtimeUnavailable,
            )
            .having(
              (error) => error.message,
              'message',
              contains('请确认本机伴侣正在运行并保持前台'),
            )
            .having(
              (error) => error.message,
              'message',
              contains('已保存与本机伴侣的配对'),
            )
            .having(
              (error) => error.message,
              'message',
              isNot(contains('尚未与本机伴侣配对')),
            ),
      );
      for (final failure in failures) {
        final bridge = _FakeBridge(
          onRequest: (op, fields) async =>
              throw AgentHostException(failure.$1, failure.$2),
        );
        await expectLater(_backend(bridge).locate(), unreachableMatcher);
        // 仍先检查本地配对记录；isPaired 为真（即便伴侣离线）不误报未配对。
        expect(bridge.isPairedCalls, greaterThan(0));

        // status 类只读操作（previous）同样给出可操作提示。
        bridge.requests.clear();
        await expectLater(_backend(bridge).previous(), unreachableMatcher);
        expect(bridge.ops, ['status']);
      }
    });

    test('本地无配对记录时 locate 仍提示尚未配对，不误用离线提示', () async {
      final bridge = _FakeBridge(
        paired: false,
        onRequest: (op, fields) async => throw StateError('不应发起请求'),
      );
      await expectLater(
        _backend(bridge).locate,
        throwsA(
          isA<AgentRuntimeException>().having(
            (error) => error.message,
            'message',
            contains('尚未与本机伴侣配对'),
          ),
        ),
      );
      expect(bridge.requests, isEmpty);
    });

    test('status 返回 ok:false 仍为协议错误，不伪装为连接失败', () async {
      final bridge = _FakeBridge(
        onRequest: (op, fields) async => _status(ok: false),
      );
      await expectLater(
        _backend(bridge).locate,
        _hostError(AgentHostErrorCode.protocolError),
      );
    });

    test('配对与 stage 交错时串行执行，不串版且旧 staged 被清除', () async {
      final gate = Completer<void>();
      final events = <String>[];
      final bridge = _FakeBridge(
        onRequest: (op, fields) async {
          if (op == 'status') {
            events.add('status');
            return _status(arch: 'arm64');
          }
          if (op == 'stage') {
            events.add('stage.start');
            await gate.future;
            events.add('stage.end');
            return <String, dynamic>{
              ..._status(arch: 'arm64'),
              'staged': '0.4.0',
            };
          }
          throw StateError('unexpected $op');
        },
        onPair: (code) async => events.add('pair:$code'),
      );
      final backend = _backend(bridge);
      final stageFuture = backend.stage(_release());
      await Future<void>.delayed(Duration.zero);
      final pairFuture = backend.pair('LD1.new-partner');
      await Future<void>.delayed(Duration.zero);

      // pair 不会插入到 stage 的 status 与 stage 请求之间。
      expect(bridge.pairedCodes, isEmpty);
      expect(events, ['status', 'stage.start']);

      gate.complete();
      final candidate = await stageFuture;
      await pairFuture;
      expect(bridge.pairedCodes, ['LD1.new-partner']);
      expect(events, [
        'status',
        'stage.start',
        'stage.end',
        'pair:LD1.new-partner',
      ]);

      bridge.requests.clear();
      await expectLater(
        backend.activate(candidate),
        _hostError(AgentHostErrorCode.invalidArgument),
      );
      expect(bridge.requests, isEmpty);
    });

    test('并发 stage 串行执行，不交错 status，最后 staged 与激活版本一致', () async {
      final gate = Completer<void>();
      final events = <String>[];
      var statusCalls = 0;
      var staged = '';
      final bridge = _FakeBridge(
        onRequest: (op, fields) async {
          if (op == 'status') {
            statusCalls++;
            events.add('status:$statusCalls');
            return _status(
              arch: 'arm64',
              current: '0.3.0-rc.2',
              previous: staged.isEmpty ? null : '0.3.0-rc.2',
            );
          }
          if (op == 'stage') {
            final release = fields['release'] as Map<String, dynamic>;
            final version = release['runtimeVersion'] as String;
            events.add('stage:$version');
            if (version == '0.4.0') await gate.future;
            staged = version;
            return <String, dynamic>{
              ..._status(arch: 'arm64'),
              'staged': version,
            };
          }
          if (op == 'activate') {
            final version = fields['version'] as String;
            events.add('activate:$version');
            return _status(
              arch: 'arm64',
              current: version,
              previous: '0.3.0-rc.2',
            );
          }
          throw StateError('unexpected $op');
        },
      );
      final backend = _backend(bridge);
      final firstFuture = backend.stage(_release(version: '0.4.0'));
      await Future<void>.delayed(Duration.zero);
      final secondFuture = backend.stage(_release(version: '0.5.0'));
      await Future<void>.delayed(Duration.zero);

      // 第二个 stage 的 status 必须等待第一个 stage 流程完成。
      expect(events, ['status:1', 'stage:0.4.0']);
      gate.complete();
      final first = await firstFuture;
      final second = await secondFuture;
      expect(first.version, '0.4.0');
      expect(second.version, '0.5.0');
      expect(events, ['status:1', 'stage:0.4.0', 'status:2', 'stage:0.5.0']);

      await expectLater(
        backend.activate(first),
        _hostError(AgentHostErrorCode.invalidArgument),
      );
      await backend.activate(second);
      expect(events.last, 'activate:0.5.0');
    });
  });

  group('中文用户提示与脱敏', () {
    test('配对、解配、读取配对状态与通信失败均为中文提示且不泄露内部细节或配对码', () async {
      final pair = _FakeBridge(
        paired: false,
        onPair: (code) async => throw StateError('secret-pin-$code'),
      );
      await expectLater(
        _backend(pair).pair('LD1.pin.654321'),
        throwsA(
          isA<AgentHostException>()
              .having(
                (error) => error.code,
                'code',
                AgentHostErrorCode.runtimeUnavailable,
              )
              .having((error) => error.message, 'message', contains('配对失败'))
              .having((error) => error.message, 'message', contains('本机伴侣'))
              .having(
                (error) => error.message,
                'message',
                isNot(contains('654321')),
              )
              .having(
                (error) => error.message,
                'message',
                isNot(contains('secret-pin')),
              )
              .having(
                (error) => error.message.toLowerCase(),
                'message',
                isNot(contains('pairing with host failed')),
              ),
        ),
      );

      final unpair = _FakeBridge(
        onUnpair: () async => throw StateError('secret-unpair-token'),
      );
      await expectLater(
        _backend(unpair).unpair(),
        throwsA(
          isA<AgentHostException>()
              .having(
                (error) => error.code,
                'code',
                AgentHostErrorCode.runtimeUnavailable,
              )
              .having((error) => error.message, 'message', contains('断开'))
              .having((error) => error.message, 'message', contains('配对失败'))
              .having(
                (error) => error.message,
                'message',
                isNot(contains('secret-unpair-token')),
              )
              .having(
                (error) => error.message.toLowerCase(),
                'message',
                isNot(contains('unpairing from host failed')),
              ),
        ),
      );

      final read = _FakeBridge(
        onIsPaired: () async => throw StateError('secret-read-token'),
      );
      await expectLater(
        _backend(read).isPaired(),
        throwsA(
          isA<AgentHostException>()
              .having(
                (error) => error.code,
                'code',
                AgentHostErrorCode.runtimeUnavailable,
              )
              .having((error) => error.message, 'message', contains('无法读取'))
              .having((error) => error.message, 'message', contains('配对状态'))
              .having(
                (error) => error.message,
                'message',
                isNot(contains('secret-read-token')),
              ),
        ),
      );

      final request = _FakeBridge(
        onRequest: (op, fields) async =>
            throw StateError('secret-request-token'),
      );
      await expectLater(
        _backend(request).locate(),
        throwsA(
          isA<AgentHostException>()
              .having(
                (error) => error.code,
                'code',
                AgentHostErrorCode.protocolError,
              )
              .having((error) => error.message, 'message', contains('通信失败'))
              .having((error) => error.message, 'message', contains('本机伴侣'))
              .having(
                (error) => error.message,
                'message',
                isNot(contains('secret-request-token')),
              )
              .having(
                (error) => error.message.toLowerCase(),
                'message',
                isNot(contains('paired host request')),
              ),
        ),
      );
    });

    test('安装提示始终在 Ubuntu 容器脚本目录执行，自定义 --root 时传 install --root 数据目录', () async {
      final bridge = _FakeBridge(
        onRequest: (op, fields) async => _status(current: null),
      );
      late AgentHostException error;
      await expectLater(
        _backend(bridge).locate(),
        throwsA(
          isA<AgentHostException>().having(
            (e) {
              error = e;
              return e.message;
            },
            'message',
            contains('尚未安装 runtime'),
          ),
        ),
      );
      _expectInstallGuideMessage(error.message);
      expect(error.message, contains('始终先进入脚本目录 `cd /opt/legado-dsh-mobile`'));
      expect(error.message, contains('自定义了 `--root`'));
      expect(
        error.message,
        contains('`python3 mobile_runtime.py install --root <数据目录>`'),
      );
      expect(error.message, contains('尖括号占位符不要原样输入'));
      expect(error.message, contains('不要 cd 到数据目录运行脚本'));
      expect(
        error.message,
        isNot(contains('python3 mobile_runtime.py install` on the host')),
      );
    });
  });
}
