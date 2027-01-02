/// SystemProxyProvider 集成测试。
///
/// 覆盖：
/// - 注入 fake reader + `now`：configured → `read()` 返回 configured、
///   `getProxy()` 返回同一 info；unconfigured / unsupported → `getProxy()` 返回 null；
/// - TTL：同一时间不重复调用 reader、超过 TTL 重新调用、`invalidateCache()` 后重读；
/// - 并发合并：并发 `read()` 只调用一次 reader，完成后清理合并槽；
/// - 异常/超时 reader：不向上抛、降级 unconfigured（直连）且降级结果不缓存；
/// - PAC 语义保留：configured 的 PAC 配置由 `directiveForHost` 降级 DIRECT；
/// - `createSystemProxyReader(PlatformCapabilities)`：按平台返回正确读取器类型，
///   无能力平台返回 NoopProxyReader。
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/engine/system_proxy/linux_system_proxy_reader.dart';
import 'package:legado_cross/core/engine/system_proxy/macos_system_proxy_reader.dart';
import 'package:legado_cross/core/engine/system_proxy/windows_system_proxy_reader.dart';
import 'package:legado_cross/core/engine/system_proxy_provider.dart';
import 'package:legado_cross/core/platform/platform_capabilities.dart';
import 'package:legado_cross/core/platform/platform_id.dart';

/// 假读取器：返回预置结果、抛出预置异常或按 [gate] 挂起，并记录调用次数。
class _FakeProxyReader implements SystemProxyReader {
  _FakeProxyReader(this.result);

  SystemProxyReadResult result;
  Object? error;
  int calls = 0;

  /// 非空时 `read()` 先等待它完成，用于模拟慢读取与并发合并。
  Completer<void>? gate;

  @override
  Future<SystemProxyReadResult> read() async {
    calls++;
    final pending = gate;
    if (pending != null) await pending.future;
    final thrown = error;
    if (thrown != null) throw thrown;
    return result;
  }
}

const SystemProxyInfo _kInfo = SystemProxyInfo(
  host: '192.168.1.10',
  port: 8888,
  exclusionList: <String>['localhost', '*.example.com'],
);

void main() {
  group('SystemProxyProvider 读取与兼容', () {
    test('configured：read 返回 configured，getProxy 返回同一 info', () async {
      final reader = _FakeProxyReader(
        const SystemProxyReadResult.configured(_kInfo),
      );
      final provider = SystemProxyProvider(reader: reader);

      final result = await provider.read();
      expect(result.status, SystemProxyReadStatus.configured);
      expect(result.isConfigured, isTrue);
      expect(result.info, same(_kInfo));

      final info = await provider.getProxy();
      expect(info, same(_kInfo));
      expect(reader.calls, 1);
    });

    test('unconfigured：read 返回 unconfigured，getProxy 返回 null', () async {
      final reader = _FakeProxyReader(
        const SystemProxyReadResult.unconfigured(),
      );
      final provider = SystemProxyProvider(reader: reader);

      final result = await provider.read();
      expect(result.status, SystemProxyReadStatus.unconfigured);
      expect(result.isUnconfigured, isTrue);
      expect(result.info, isNull);
      expect(await provider.getProxy(), isNull);
      expect(reader.calls, 1);
    });

    test('unsupported：read 返回 unsupported，getProxy 返回 null', () async {
      final reader = _FakeProxyReader(
        const SystemProxyReadResult.unsupported(),
      );
      final provider = SystemProxyProvider(reader: reader);

      final result = await provider.read();
      expect(result.status, SystemProxyReadStatus.unsupported);
      expect(result.isUnsupported, isTrue);
      expect(await provider.getProxy(), isNull);
      expect(reader.calls, 1);
    });

    test('默认构造（Noop 读取器）恒返回 unsupported 且 getProxy 为 null', () async {
      final provider = SystemProxyProvider();

      final result = await provider.read();
      expect(result.status, SystemProxyReadStatus.unsupported);
      expect(await provider.getProxy(), isNull);
    });

    test('TTL：同一时间不重复调用 reader，超过 TTL 重新读取', () async {
      var now = DateTime(2026, 1, 1, 12);
      final reader = _FakeProxyReader(
        const SystemProxyReadResult.configured(_kInfo),
      );
      final provider = SystemProxyProvider(reader: reader, now: () => now);

      final first = await provider.read();
      expect(first.isConfigured, isTrue);
      expect(reader.calls, 1);

      // 同一时间重复读取命中缓存，不再调用 reader。
      expect(await provider.read(), same(first));
      expect(reader.calls, 1);

      // TTL 内（29 秒）仍命中缓存。
      now = now.add(const Duration(seconds: 29));
      expect(await provider.getProxy(), same(_kInfo));
      expect(reader.calls, 1);

      // 超过 TTL（累计 31 秒）后重新读取。
      now = now.add(const Duration(seconds: 2));
      expect(await provider.read(), same(first));
      expect(reader.calls, 2);

      // 主动刷新绕过缓存。
      provider.invalidateCache();
      await provider.read();
      expect(reader.calls, 3);
    });

    test('缓存 unconfigured / unsupported 结果，TTL 内不重复探测', () async {
      var now = DateTime(2026, 1, 1, 12);
      final reader = _FakeProxyReader(
        const SystemProxyReadResult.unconfigured(),
      );
      final provider = SystemProxyProvider(reader: reader, now: () => now);

      expect(await provider.getProxy(), isNull);
      expect(await provider.getProxy(), isNull);
      expect(reader.calls, 1);

      now = now.add(const Duration(seconds: 31));
      expect(await provider.getProxy(), isNull);
      expect(reader.calls, 2);

      reader.result = const SystemProxyReadResult.unsupported();
      provider.invalidateCache();
      expect((await provider.read()).isUnsupported, isTrue);
      expect(await provider.getProxy(), isNull);
      expect(reader.calls, 3);
    });

    test('cacheTtl 为零时不缓存，每次都读取', () async {
      final reader = _FakeProxyReader(
        const SystemProxyReadResult.configured(_kInfo),
      );
      final provider = SystemProxyProvider(
        reader: reader,
        cacheTtl: Duration.zero,
      );

      await provider.read();
      await provider.read();
      expect(reader.calls, 2);
    });

    test('默认 readTimeout 为 8 秒', () {
      expect(
        SystemProxyProvider().readTimeout,
        const Duration(seconds: 8),
      );
    });

    test('reader 抛异常不向上抛，降级 unconfigured 且不缓存', () async {
      final reader = _FakeProxyReader(
        const SystemProxyReadResult.unconfigured(),
      )..error = StateError('reader boom');
      final provider = SystemProxyProvider(reader: reader);

      final result = await provider.read();
      expect(result.status, SystemProxyReadStatus.unconfigured);
      expect(result.isUnconfigured, isTrue);
      expect(result.info, isNull);
      expect(await provider.getProxy(), isNull);
      // 失败降级结果不缓存：每次读取都重新探测 reader。
      expect(reader.calls, 2);

      // 异常恢复后立即读到正常配置，无需等待 TTL 过期。
      reader.error = null;
      reader.result = const SystemProxyReadResult.configured(_kInfo);
      expect(await provider.getProxy(), same(_kInfo));
      expect(reader.calls, 3);
    });

    test('reader 超时降级 unconfigured（不挂起）且不缓存', () async {
      final gate = Completer<void>();
      final reader = _FakeProxyReader(
        const SystemProxyReadResult.configured(_kInfo),
      )..gate = gate;
      final provider = SystemProxyProvider(
        reader: reader,
        readTimeout: const Duration(milliseconds: 50),
      );

      final result = await provider.read();
      expect(result.status, SystemProxyReadStatus.unconfigured);
      expect(result.isUnconfigured, isTrue);
      expect(result.info, isNull);
      expect(await provider.getProxy(), isNull);
      // 超时降级同样不缓存：第二次仍调用 reader。
      expect(reader.calls, 2);

      // 放行挂起的读取并恢复正常返回：下一次读取直接拿到 configured。
      gate.complete();
      reader.gate = null;
      reader.result = const SystemProxyReadResult.configured(_kInfo);
      expect(await provider.getProxy(), same(_kInfo));
      expect(reader.calls, 3);
    });

    test('并发 read 共享同一个 Future，只调用一次 reader', () async {
      final gate = Completer<void>();
      final reader = _FakeProxyReader(
        const SystemProxyReadResult.configured(_kInfo),
      )..gate = gate;
      final provider = SystemProxyProvider(reader: reader);

      final first = provider.read();
      final second = provider.read();
      final third = provider.getProxy();
      await Future<void>.delayed(Duration.zero);
      expect(reader.calls, 1);

      gate.complete();
      final results = await Future.wait<SystemProxyReadResult>(
        <Future<SystemProxyReadResult>>[first, second],
      );
      expect(results[0], same(results[1]));
      expect(results[0].isConfigured, isTrue);
      expect(await third, same(_kInfo));
      expect(reader.calls, 1);

      // 完成后合并槽已清理：清缓存再读会重新调用 reader。
      reader.gate = null;
      provider.invalidateCache();
      await provider.read();
      expect(reader.calls, 2);
    });

    test('并发 read 超时后共享同一降级结果，不缓存', () async {
      final gate = Completer<void>();
      final reader = _FakeProxyReader(
        const SystemProxyReadResult.configured(_kInfo),
      )..gate = gate;
      final provider = SystemProxyProvider(
        reader: reader,
        readTimeout: const Duration(milliseconds: 50),
      );

      final first = provider.read();
      final second = provider.read();
      await Future<void>.delayed(Duration.zero);
      expect(reader.calls, 1);

      final results = await Future.wait<SystemProxyReadResult>(
        <Future<SystemProxyReadResult>>[first, second],
      );
      expect(results[0], same(results[1]));
      expect(results[0].isUnconfigured, isTrue);
      expect(reader.calls, 1);

      gate.complete();
      reader.gate = null;
      expect(await provider.getProxy(), same(_kInfo));
      expect(reader.calls, 2);
    });

    test('PAC 配置经 provider 透传，directiveForHost 降级 DIRECT', () async {
      const pacInfo = SystemProxyInfo(
        host: '',
        port: 0,
        pacUrl: 'http://192.168.1.10/proxy.pac',
      );
      final reader = _FakeProxyReader(
        const SystemProxyReadResult.configured(pacInfo),
      );
      final provider = SystemProxyProvider(reader: reader);

      final result = await provider.read();
      expect(result.isConfigured, isTrue);
      final info = await provider.getProxy();
      expect(info, same(pacInfo));
      expect(info!.hasPac, isTrue);
      expect(info.hasHostProxy, isFalse);
      expect(info.directiveForHost('example.com'), 'DIRECT');
    });
  });

  group('createSystemProxyReader 平台选择', () {
    test('android → AndroidChannelProxyReader', () {
      final reader = createSystemProxyReader(
        PlatformCapabilities.forPlatform(PlatformId.android),
      );
      expect(reader, isA<AndroidChannelProxyReader>());
    });

    test('windows → WindowsSystemProxyReader', () {
      final reader = createSystemProxyReader(
        PlatformCapabilities.forPlatform(PlatformId.windows),
      );
      expect(reader, isA<WindowsSystemProxyReader>());
    });

    test('macos → MacosSystemProxyReader', () {
      final reader = createSystemProxyReader(
        PlatformCapabilities.forPlatform(PlatformId.macos),
      );
      expect(reader, isA<MacosSystemProxyReader>());
    });

    test('linux → LinuxSystemProxyReader', () {
      final reader = createSystemProxyReader(
        PlatformCapabilities.forPlatform(PlatformId.linux),
      );
      expect(reader, isA<LinuxSystemProxyReader>());
    });

    test('ios / ohos / unknown → NoopProxyReader', () {
      for (final platform in <PlatformId>[
        PlatformId.ios,
        PlatformId.ohos,
        PlatformId.unknown,
      ]) {
        final reader = createSystemProxyReader(
          PlatformCapabilities.forPlatform(platform),
        );
        expect(reader, isA<NoopProxyReader>(), reason: 'platform=$platform');
      }
    });

    test('能力位不可用时即使平台有实现也返回 NoopProxyReader', () {
      const caps = PlatformCapabilities(
        platform: PlatformId.windows,
        formFactor: TargetFormFactor.desktop,
        sourceWebView: CapabilityStatus.unavailable,
        browserAwait: CapabilityStatus.available,
        aiAssistantWebView: CapabilityStatus.available,
        browserTab: CapabilityStatus.available,
        embeddedAgentRuntime: CapabilityStatus.available,
        appUpdateInstall: CapabilityStatus.available,
        sourceLoginExternal: CapabilityStatus.planned,
        systemProxyRead: CapabilityStatus.unavailable,
        diagnosticsSave: CapabilityStatus.available,
      );
      expect(createSystemProxyReader(caps), isA<NoopProxyReader>());
    });

    test('选出的读取器可直接注入 provider 使用', () async {
      final provider = SystemProxyProvider(
        reader: createSystemProxyReader(
          PlatformCapabilities.forPlatform(PlatformId.ios),
        ),
      );
      final result = await provider.read();
      expect(result.isUnsupported, isTrue);
      expect(await provider.getProxy(), isNull);
    });
  });
}
