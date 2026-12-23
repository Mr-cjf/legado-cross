import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/agent_host/agent_host.dart';
import 'package:legado_cross/services/agent_host/runtime_release_catalog.dart'
    as catalog;
import 'package:legado_cross/services/agent_host/runtime_update_backend.dart';

final class _FakeBackend implements RuntimeUpdateBackend {
  @override
  bool get isMobile => false;

  @override
  Future<ResolvedRuntime?> locate() async => null;

  @override
  Future<RuntimeRelease?> check(ResolvedRuntime current) async => null;

  @override
  Future<ResolvedRuntime> stage(
    RuntimeRelease release, {
    void Function(AgentRuntimeInstallProgress progress)? onProgress,
  }) async {
    throw UnimplementedError();
  }

  @override
  Future<void> activate(ResolvedRuntime candidate) async {}

  @override
  Future<ResolvedRuntime?> previous() async => null;

  @override
  Future<ResolvedRuntime?> rollback() async => null;
}

final class _FakeMobileBackend implements MobileRuntimeBackend {
  @override
  bool get isMobile => true;

  @override
  Future<ResolvedRuntime?> locate() async => null;

  @override
  Future<RuntimeRelease?> check(ResolvedRuntime current) async => null;

  @override
  Future<ResolvedRuntime> stage(
    RuntimeRelease release, {
    void Function(AgentRuntimeInstallProgress progress)? onProgress,
  }) async {
    throw UnimplementedError();
  }

  @override
  Future<void> activate(ResolvedRuntime candidate) async {}

  @override
  Future<ResolvedRuntime?> previous() async => null;

  @override
  Future<ResolvedRuntime?> rollback() async => null;

  @override
  Future<bool> isPaired() async => false;

  @override
  Future<void> pair(String pairingCode) async {}

  @override
  Future<void> unpair() async {}
}

void main() {
  group('RuntimeUpdatePolicy', () {
    test('枚举值固定为 manual / notify / automatic', () {
      expect(
        RuntimeUpdatePolicy.values,
        const [
          RuntimeUpdatePolicy.manual,
          RuntimeUpdatePolicy.notify,
          RuntimeUpdatePolicy.automatic,
        ],
      );
    });
  });

  group('RuntimeRelease 再导出', () {
    test('runtime_update_backend.dart 导出的 RuntimeRelease 与 catalog 同一类型', () {
      final RuntimeRelease release = RuntimeRelease(
        runtimeVersion: '0.4.0',
        distributionVersion: '0.4.0',
        platform: 'win',
        arch: 'x64',
        uri: Uri.parse(
          'https://files.pythonhosted.org/packages/ab/cd/'
          'deepseek_harness_runtime_bin-0.4.0-py3-none-win_amd64.whl',
        ),
        sizeBytes: 1024,
        sha256: List<String>.filled(64, 'a').join(),
      );
      // 编译期即证明两个 import 指向同一类型。
      final catalog.RuntimeRelease same = release;
      expect(same, release);
      expect(
        release.fileName,
        'deepseek_harness_runtime_bin-0.4.0-py3-none-win_amd64.whl',
      );
      expect(release.validate, returnsNormally);
    });
  });

  group('RuntimeUpdateBackend / MobileRuntimeBackend 契约', () {
    test('RuntimeUpdateBackend 继承 AgentRuntimeLocator 的 locate()', () async {
      final RuntimeUpdateBackend backend = _FakeBackend();
      expect(backend, isA<AgentRuntimeLocator>());
      expect(await backend.locate(), isNull);
      expect(backend.isMobile, isFalse);
    });

    test('MobileRuntimeBackend 继承 RuntimeUpdateBackend 并增加配对方法', () async {
      final MobileRuntimeBackend backend = _FakeMobileBackend();
      expect(backend, isA<RuntimeUpdateBackend>());
      expect(backend, isA<AgentRuntimeLocator>());
      expect(backend.isMobile, isTrue);
      expect(await backend.isPaired(), isFalse);
      await backend.pair('123456');
      await backend.unpair();
      final RuntimeUpdateBackend asUpdate = backend;
      expect(asUpdate, isA<RuntimeUpdateBackend>());
    });
  });
}
