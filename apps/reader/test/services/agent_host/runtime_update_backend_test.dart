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

final class _FakeEmbeddedAndroidBackend implements EmbeddedAndroidRuntime {
  @override
  bool get isMobile => true;

  @override
  Future<ResolvedRuntime?> locate() async => null;

  @override
  Future<ResolvedRuntime> ensureInstalled({
    void Function(AgentRuntimeInstallProgress progress)? onProgress,
  }) async {
    onProgress?.call(
      const AgentRuntimeInstallProgress(
        phase: AgentRuntimeInstallPhase.downloading,
        receivedBytes: 1,
        totalBytes: 4,
      ),
    );
    onProgress?.call(
      const AgentRuntimeInstallProgress(
        phase: AgentRuntimeInstallPhase.completed,
        receivedBytes: 4,
        totalBytes: 4,
      ),
    );
    return const ResolvedRuntime(
      source: AgentRuntimeSource.downloaded,
      platform: 'android',
      arch: 'js',
      executablePath: '/data/fake/runtimes/android-js/2.0.0/index.js',
      version: '2.0.0',
      verification: AgentRuntimeVerification.verified,
    );
  }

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

  group('EmbeddedAndroidRuntime 契约', () {
    test('继承 RuntimeUpdateBackend 并提供 ensureInstalled（带进度），不是旧伴侣接口', () async {
      final EmbeddedAndroidRuntime backend = _FakeEmbeddedAndroidBackend();
      expect(backend, isA<RuntimeUpdateBackend>());
      expect(backend, isA<AgentRuntimeLocator>());
      expect(backend, isNot(isA<MobileRuntimeBackend>()));
      expect(backend.isMobile, isTrue);

      final progress = <AgentRuntimeInstallProgress>[];
      final runtime = await backend.ensureInstalled(onProgress: progress.add);
      expect(runtime.platform, 'android');
      expect(runtime.arch, 'js');
      expect(runtime.version, '2.0.0');
      expect(progress, hasLength(2));
      expect(progress.first.fraction, 0.25);
      expect(progress.last.phase, AgentRuntimeInstallPhase.completed);
    });
  });
}
