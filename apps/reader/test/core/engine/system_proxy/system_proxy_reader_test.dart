/// 系统代理读取器测试。
///
/// 覆盖：
/// - NoopProxyReader：恒返回 unsupported；
/// - AndroidChannelProxyReader：通道返回值解析为 configured/unconfigured/unsupported，
///   PlatformException 与非法返回值不抛出、降级 unconfigured；
/// - SystemProxyCommandResult / SystemProxyCommandRunner：结果对象与默认 runner 签名，
///   不启动任何真实进程；
/// - runSystemProxyCommand：可执行文件缺失返回失败结果不抛出、超时终止子进程
///   返回失败结果、stdout/stderr 收集与容错解码。
library;

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/engine/system_proxy/system_proxy_reader.dart';
import 'package:legado_cross/core/engine/system_proxy/system_proxy_types.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  group('NoopProxyReader', () {
    test('恒返回 unsupported 且不访问通道', () async {
      final result = await const NoopProxyReader().read();
      expect(result.status, SystemProxyReadStatus.unsupported);
      expect(result.isUnsupported, isTrue);
      expect(result.isConfigured, isFalse);
      expect(result.isUnconfigured, isFalse);
      expect(result.info, isNull);
    });
  });

  group('AndroidChannelProxyReader', () {
    const channel = MethodChannel(kSystemProxyChannelName);
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    test('解析 getProxy 返回的映射为 configured', () async {
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return <String, Object?>{
          'host': ' 192.168.1.10 ',
          'port': 8888,
          'exclusionList': <String>['localhost', '  ', '*.internal.example'],
          'pacUrl': '',
        };
      });

      final result = await const AndroidChannelProxyReader().read();
      expect(calls, <String>[kSystemProxyGetProxyMethod]);
      expect(result.status, SystemProxyReadStatus.configured);
      expect(result.isConfigured, isTrue);
      expect(result.isUnconfigured, isFalse);
      expect(result.isUnsupported, isFalse);
      final info = result.info;
      expect(info, isNotNull);
      expect(info!.host, '192.168.1.10');
      expect(info.port, 8888);
      expect(info.exclusionList, <String>['localhost', '*.internal.example']);
      expect(info.pacUrl, isNull);
      expect(info.hasHostProxy, isTrue);
      expect(info.directiveForHost('example.com'), 'PROXY 192.168.1.10:8888');
      expect(info.directiveForHost('localhost'), 'DIRECT');
    });

    test('PAC-only 返回保留 pacUrl，指令仍降级 DIRECT', () async {
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => <String, Object?>{
          'host': '',
          'port': 0,
          'exclusionList': <String>[],
          'pacUrl': 'http://192.168.1.10/proxy.pac',
        },
      );

      final result = await const AndroidChannelProxyReader().read();
      expect(result.status, SystemProxyReadStatus.configured);
      final info = result.info!;
      expect(info.hasPac, isTrue);
      expect(info.pacUrl, 'http://192.168.1.10/proxy.pac');
      expect(info.hasHostProxy, isFalse);
      expect(info.directiveForHost('example.com'), 'DIRECT');
    });

    test('返回 null、空 map 或非法 map 均为 unconfigured', () async {
      messenger.setMockMethodCallHandler(channel, (call) async => null);
      var result = await const AndroidChannelProxyReader().read();
      expect(result.status, SystemProxyReadStatus.unconfigured);
      expect(result.isUnconfigured, isTrue);
      expect(result.isConfigured, isFalse);
      expect(result.info, isNull);

      messenger.setMockMethodCallHandler(
        channel,
        (call) async => <String, Object?>{},
      );
      result = await const AndroidChannelProxyReader().read();
      expect(result.status, SystemProxyReadStatus.unconfigured);
      expect(result.info, isNull);

      messenger.setMockMethodCallHandler(
        channel,
        (call) async => <String, Object?>{
          'host': '',
          'port': 0,
          'exclusionList': <String>[],
          'pacUrl': null,
        },
      );
      result = await const AndroidChannelProxyReader().read();
      expect(result.status, SystemProxyReadStatus.unconfigured);
      expect(result.info, isNull);
    });

    test('未注册原生处理器（MissingPluginException）为 unsupported', () async {
      const missingChannel = MethodChannel('legado/system_proxy_missing');
      final result = await const AndroidChannelProxyReader(
        channel: missingChannel,
      ).read();
      expect(result.status, SystemProxyReadStatus.unsupported);
      expect(result.isUnsupported, isTrue);
      expect(result.isConfigured, isFalse);
      expect(result.info, isNull);
    });

    test('PlatformException 与非法返回类型不抛出，降级 unconfigured', () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        throw PlatformException(code: 'denied');
      });
      var result = await const AndroidChannelProxyReader().read();
      expect(result.status, SystemProxyReadStatus.unconfigured);
      expect(result.info, isNull);

      messenger.setMockMethodCallHandler(channel, (call) async => 'not-a-map');
      result = await const AndroidChannelProxyReader().read();
      expect(result.status, SystemProxyReadStatus.unconfigured);
      expect(result.info, isNull);
    });

    test('可注入自定义通道', () async {
      const customChannel = MethodChannel('legado/system_proxy_test_custom');
      messenger.setMockMethodCallHandler(customChannel, (call) async {
        return <String, Object?>{'host': '10.0.0.2', 'port': 3128};
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(customChannel, null),
      );

      final result = await const AndroidChannelProxyReader(
        channel: customChannel,
      ).read();
      expect(result.status, SystemProxyReadStatus.configured);
      expect(result.info!.host, '10.0.0.2');
      expect(result.info!.port, 3128);
      expect(result.info!.exclusionList, isEmpty);
    });
  });

  group('SystemProxyCommandResult 与 SystemProxyCommandRunner', () {
    test('结果对象保存退出码与输出，默认 runner 签名可注入', () {
      const result = SystemProxyCommandResult(
        exitCode: 1,
        stdout: 'out',
        stderr: 'err',
      );
      expect(result.exitCode, 1);
      expect(result.stdout, 'out');
      expect(result.stderr, 'err');

      const defaults = SystemProxyCommandResult(exitCode: 0);
      expect(defaults.stdout, isEmpty);
      expect(defaults.stderr, isEmpty);

      // 仅验证默认执行器签名兼容 SystemProxyCommandRunner，不调用真实进程。
      final SystemProxyCommandRunner runner = runSystemProxyCommand;
      expect(runner, isNotNull);
    });
  });

  group('runSystemProxyCommand', () {
    test('可执行文件缺失时返回失败退出码且不抛出', () async {
      final result = await runSystemProxyCommand(
        'legado-nonexistent-system-proxy-command',
        const <String>[],
      );
      expect(result.exitCode, kSystemProxyCommandFailureExitCode);
      expect(result.stdout, isEmpty);
      expect(result.stderr, isNotEmpty);
    });

    test('收集 stdout/stderr 与退出码', () async {
      final String executable;
      final List<String> arguments;
      if (Platform.isWindows) {
        executable = 'cmd';
        arguments = const <String>['/c', 'echo out& echo err 1>&2& exit 3'];
      } else {
        executable = 'sh';
        arguments = const <String>[
          '-c',
          'printf out; printf err >&2; exit 3',
        ];
      }
      final result = await runSystemProxyCommand(executable, arguments);
      expect(result.exitCode, 3);
      expect(result.stdout, contains('out'));
      expect(result.stderr, contains('err'));
    });

    test('超时返回失败退出码并终止子进程（不等待其自然结束）', () async {
      final String executable;
      final List<String> arguments;
      if (Platform.isWindows) {
        executable = 'powershell';
        arguments = const <String>[
          '-NoProfile',
          '-Command',
          'Start-Sleep -Seconds 30',
        ];
      } else {
        executable = 'sh';
        arguments = const <String>['-c', 'sleep 30'];
      }
      final stopwatch = Stopwatch()..start();
      final result = await runSystemProxyCommand(
        executable,
        arguments,
        timeout: const Duration(milliseconds: 200),
      );
      stopwatch.stop();
      expect(result.exitCode, kSystemProxyCommandFailureExitCode);
      expect(result.stderr, contains('timed out'));
      // 若未终止子进程而等其自然结束，耗时会接近 30 秒。
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 10)));
    });

    test(
      '非 UTF-8 输出容错解码，不抛出',
      () async {
        final result = await runSystemProxyCommand(
          'sh',
          const <String>['-c', r"printf '\377abc'"],
        );
        expect(result.exitCode, 0);
        expect(result.stdout, '\uFFFDabc');
      },
      skip: Platform.isWindows ? '需要 POSIX sh' : false,
    );
  });
}
