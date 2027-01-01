/// Linux 系统代理读取器测试。
///
/// 全部使用 fixture：环境变量显式注入，gsettings 由假 runner 提供，
/// 不访问宿主机环境、不启动真实进程。
/// 末尾覆盖 [LinuxSystemProxyReader]（[SystemProxyReader] 契约薄封装）的委托行为。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/engine/system_proxy/linux_system_proxy_reader.dart';
import 'package:legado_cross/core/engine/system_proxy/system_proxy_reader.dart';

/// 假的 gsettings 执行器：按 `schema key` 返回预置输出，并记录调用。
class _FakeGsettings {
  _FakeGsettings([Map<String, String>? values])
    : values = values ?? const <String, String>{};

  final Map<String, String> values;
  final List<String> calls = <String>[];
  bool failAll = false;

  Future<SystemProxyCommandResult> run(
    String executable,
    List<String> arguments,
  ) async {
    calls.add(<String>[executable, ...arguments].join(' '));
    if (failAll) {
      return const SystemProxyCommandResult(exitCode: 1, stderr: 'failed');
    }
    if (executable != 'gsettings' ||
        arguments.length != 3 ||
        arguments[0] != 'get') {
      return const SystemProxyCommandResult(exitCode: 1, stderr: 'bad command');
    }
    final value = values['${arguments[1]} ${arguments[2]}'];
    if (value == null) {
      return const SystemProxyCommandResult(exitCode: 1, stderr: 'no key');
    }
    return SystemProxyCommandResult(exitCode: 0, stdout: value);
  }
}

Future<SystemProxyReadResult> _readWithSettings(
  _FakeGsettings gsettings, {
  Map<String, String> environment = const <String, String>{},
}) {
  return readLinuxSystemProxy(
    runner: gsettings.run,
    environment: environment,
  );
}

Future<SystemProxyCommandResult> _throwingRunner(
  String executable,
  List<String> arguments,
) async {
  throw StateError('runner boom');
}

void main() {
  group('环境变量优先', () {
    test('https_proxy 优先于 http_proxy，且不调用 gsettings', () async {
      final gsettings = _FakeGsettings();
      final result = await _readWithSettings(
        gsettings,
        environment: const <String, String>{
          'https_proxy': 'http://127.0.0.1:8443',
          'http_proxy': 'http://127.0.0.1:8080',
        },
      );
      expect(gsettings.calls, isEmpty);
      expect(result.status, SystemProxyReadStatus.configured);
      expect(result.isConfigured, isTrue);
      final info = result.info!;
      expect(info.host, '127.0.0.1');
      expect(info.port, 8443);
      expect(info.pacUrl, isNull);
      expect(info.exclusionList, isEmpty);
    });

    test('没有 https_proxy 时回退 http_proxy', () async {
      final gsettings = _FakeGsettings();
      final result = await _readWithSettings(
        gsettings,
        environment: const <String, String>{'http_proxy': '10.0.0.2:3128'},
      );
      expect(gsettings.calls, isEmpty);
      expect(result.isConfigured, isTrue);
      expect(result.info!.host, '10.0.0.2');
      expect(result.info!.port, 3128);
    });

    test('只有 all_proxy 时使用 all_proxy', () async {
      final result = await _readWithSettings(
        _FakeGsettings(),
        environment: const <String, String>{
          'all_proxy': 'http://proxy.example.com:1080',
        },
      );
      expect(result.isConfigured, isTrue);
      expect(result.info!.host, 'proxy.example.com');
      expect(result.info!.port, 1080);
    });

    test('环境变量大小写回退，小写值优先', () async {
      final upperOnly = await _readWithSettings(
        _FakeGsettings(),
        environment: const <String, String>{
          'HTTPS_PROXY': 'http://10.1.0.1:8081',
        },
      );
      expect(upperOnly.info!.host, '10.1.0.1');
      expect(upperOnly.info!.port, 8081);

      final lowerWins = await _readWithSettings(
        _FakeGsettings(),
        environment: const <String, String>{
          'https_proxy': 'http://10.1.0.2:8082',
          'HTTPS_PROXY': 'http://10.1.0.1:8081',
        },
      );
      expect(lowerWins.info!.host, '10.1.0.2');
      expect(lowerWins.info!.port, 8082);

      final httpUpper = await _readWithSettings(
        _FakeGsettings(),
        environment: const <String, String>{'HTTP_PROXY': '10.1.0.3:3128'},
      );
      expect(httpUpper.info!.host, '10.1.0.3');
      expect(httpUpper.info!.port, 3128);
    });

    test('no_proxy 逗号分隔映射为 exclusionList（小写优先、大写回退）', () async {
      final result = await _readWithSettings(
        _FakeGsettings(),
        environment: const <String, String>{
          'http_proxy': '127.0.0.1:8080',
          'no_proxy': 'localhost, .local ,10.0.0.0/8,,',
        },
      );
      expect(result.isConfigured, isTrue);
      final info = result.info!;
      expect(info.exclusionList, <String>['localhost', '.local', '10.0.0.0/8']);
      expect(info.isExcludedForHost('localhost'), isTrue);
      expect(info.isExcludedForHost('printer.local'), isTrue);
      expect(info.isExcludedForHost('example.com'), isFalse);
      expect(info.directiveForHost('localhost'), 'DIRECT');
      expect(info.directiveForHost('example.com'), 'PROXY 127.0.0.1:8080');

      final upperFallback = await _readWithSettings(
        _FakeGsettings(),
        environment: const <String, String>{
          'http_proxy': '127.0.0.1:8080',
          'NO_PROXY': 'example.com',
        },
      );
      expect(upperFallback.info!.exclusionList, <String>['example.com']);

      final lowerWins = await _readWithSettings(
        _FakeGsettings(),
        environment: const <String, String>{
          'http_proxy': '127.0.0.1:8080',
          'no_proxy': 'localhost',
          'NO_PROXY': 'example.com',
        },
      );
      expect(lowerWins.info!.exclusionList, <String>['localhost']);
    });

    test('容忍带 scheme、无 scheme 与 IPv6 写法', () async {
      final withScheme = await _readWithSettings(
        _FakeGsettings(),
        environment: const <String, String>{
          'https_proxy': 'http://proxy.example.com:8080/',
        },
      );
      expect(withScheme.info!.host, 'proxy.example.com');
      expect(withScheme.info!.port, 8080);

      final bare = await _readWithSettings(
        _FakeGsettings(),
        environment: const <String, String>{
          'https_proxy': 'proxy.example.com:3128',
        },
      );
      expect(bare.info!.host, 'proxy.example.com');
      expect(bare.info!.port, 3128);

      final ipv6 = await _readWithSettings(
        _FakeGsettings(),
        environment: const <String, String>{'https_proxy': 'http://[::1]:8888'},
      );
      expect(ipv6.info!.host, '::1');
      expect(ipv6.info!.port, 8888);
      expect(ipv6.info!.directiveForHost('example.com'), 'PROXY [::1]:8888');
    });

    test('无法解析的环境变量值被跳过并继续回退', () async {
      final fallback = await _readWithSettings(
        _FakeGsettings(),
        environment: const <String, String>{
          'https_proxy': 'not-a-proxy',
          'http_proxy': '10.0.0.2:3128',
        },
      );
      expect(fallback.isConfigured, isTrue);
      expect(fallback.info!.host, '10.0.0.2');
      expect(fallback.info!.port, 3128);

      final result = await _readWithSettings(
        _FakeGsettings(<String, String>{
          'org.gnome.system.proxy mode': "'none'",
        }),
        environment: const <String, String>{
          'https_proxy': 'http://proxy.example.com',
        },
      );
      expect(result.isUnconfigured, isTrue);
      expect(result.info, isNull);
    });

    test('非 http scheme（socks5/socks5h/socks4/https/ftp）视为无效候选', () async {
      final socksOnlySettings = _FakeGsettings(<String, String>{
        'org.gnome.system.proxy mode': "'none'",
      });
      final socksOnly = await _readWithSettings(
        socksOnlySettings,
        environment: const <String, String>{
          'all_proxy': 'socks5://127.0.0.1:1080',
        },
      );
      expect(socksOnly.status, SystemProxyReadStatus.unconfigured);
      expect(socksOnly.isUnconfigured, isTrue);
      expect(socksOnly.info, isNull);
      // 无效候选不命中，仍会进入 gsettings 读取。
      expect(socksOnlySettings.calls, isNotEmpty);

      final socksFallsBackToGsettings = await _readWithSettings(
        _FakeGsettings(<String, String>{
          'org.gnome.system.proxy mode': "'manual'",
          'org.gnome.system.proxy.https host': "'10.9.9.9'",
          'org.gnome.system.proxy.https port': '7443',
          'org.gnome.system.proxy ignore-hosts': '@as []',
        }),
        environment: const <String, String>{
          'all_proxy': 'socks5://127.0.0.1:1080',
          'ALL_PROXY': 'socks4://127.0.0.1:1081',
        },
      );
      expect(socksFallsBackToGsettings.isConfigured, isTrue);
      expect(socksFallsBackToGsettings.info!.host, '10.9.9.9');
      expect(socksFallsBackToGsettings.info!.port, 7443);

      final httpsAndSocksOnlySettings = _FakeGsettings(<String, String>{
        'org.gnome.system.proxy mode': "'none'",
      });
      final httpsAndSocksOnly = await _readWithSettings(
        httpsAndSocksOnlySettings,
        environment: const <String, String>{
          'https_proxy': 'https://proxy:8443',
          'HTTPS_PROXY': 'socks5h://proxy:8443',
          'all_proxy': 'socks5h://proxy:1080',
        },
      );
      expect(httpsAndSocksOnly.isUnconfigured, isTrue);
      expect(httpsAndSocksOnly.info, isNull);
      expect(httpsAndSocksOnlySettings.calls, isNotEmpty);

      final ftpAndSocks = await _readWithSettings(
        _FakeGsettings(<String, String>{
          'org.gnome.system.proxy mode': "'none'",
        }),
        environment: const <String, String>{
          'http_proxy': 'ftp://proxy:2121',
          'all_proxy': 'socks5://proxy:1080',
        },
      );
      expect(ftpAndSocks.isUnconfigured, isTrue);
      expect(ftpAndSocks.info, isNull);
    });

    test('https_proxy 为 https:// scheme 时跳过并回退采用 http_proxy', () async {
      final gsettings = _FakeGsettings();
      final result = await _readWithSettings(
        gsettings,
        environment: const <String, String>{
          'https_proxy': 'https://proxy:8443',
          'http_proxy': 'http://proxy:8080',
        },
      );
      expect(gsettings.calls, isEmpty);
      expect(result.status, SystemProxyReadStatus.configured);
      expect(result.info!.host, 'proxy');
      expect(result.info!.port, 8080);
      expect(result.info!.directiveForHost('example.com'), 'PROXY proxy:8080');
    });

    test('小写候选 scheme 无效时回退同组大写候选', () async {
      final gsettings = _FakeGsettings();
      final result = await _readWithSettings(
        gsettings,
        environment: const <String, String>{
          'https_proxy': 'socks5://10.0.0.1:1080',
          'HTTPS_PROXY': 'http://10.0.0.2:8080',
        },
      );
      expect(gsettings.calls, isEmpty);
      expect(result.isConfigured, isTrue);
      expect(result.info!.host, '10.0.0.2');
      expect(result.info!.port, 8080);
    });

    test('http://（scheme 大小写不敏感）与无 scheme 仍然有效', () async {
      final upperScheme = await _readWithSettings(
        _FakeGsettings(),
        environment: const <String, String>{
          'https_proxy': 'HTTP://proxy.example.com:8080',
        },
      );
      expect(upperScheme.isConfigured, isTrue);
      expect(upperScheme.info!.host, 'proxy.example.com');
      expect(upperScheme.info!.port, 8080);

      final bare = await _readWithSettings(
        _FakeGsettings(),
        environment: const <String, String>{'all_proxy': '127.0.0.1:1080'},
      );
      expect(bare.isConfigured, isTrue);
      expect(bare.info!.host, '127.0.0.1');
      expect(bare.info!.port, 1080);
    });
  });

  group('GNOME gsettings', () {
    test('manual 模式取 https host/port，每个键分别调用 gsettings', () async {
      final gsettings = _FakeGsettings(<String, String>{
        'org.gnome.system.proxy mode': "'manual'",
        'org.gnome.system.proxy.https host': "'127.0.0.1'",
        'org.gnome.system.proxy.https port': '8080',
        'org.gnome.system.proxy.http host': "'10.0.0.1'",
        'org.gnome.system.proxy.http port': '3128',
        'org.gnome.system.proxy ignore-hosts': '@as []',
      });
      final result = await _readWithSettings(gsettings);
      expect(result.status, SystemProxyReadStatus.configured);
      expect(result.isConfigured, isTrue);
      final info = result.info!;
      expect(info.host, '127.0.0.1');
      expect(info.port, 8080);
      expect(info.pacUrl, isNull);
      expect(info.exclusionList, isEmpty);
      expect(gsettings.calls, <String>[
        'gsettings get org.gnome.system.proxy mode',
        'gsettings get org.gnome.system.proxy.https host',
        'gsettings get org.gnome.system.proxy.https port',
        'gsettings get org.gnome.system.proxy ignore-hosts',
      ]);
    });

    test('manual 模式 https 为空时回退 http host/port', () async {
      final gsettings = _FakeGsettings(<String, String>{
        'org.gnome.system.proxy mode': "'manual'",
        'org.gnome.system.proxy.https host': "''",
        'org.gnome.system.proxy.https port': '0',
        'org.gnome.system.proxy.http host': "'192.168.1.2'",
        'org.gnome.system.proxy.http port': '3128',
        'org.gnome.system.proxy ignore-hosts': '@as []',
      });
      final result = await _readWithSettings(gsettings);
      expect(result.isConfigured, isTrue);
      expect(result.info!.host, '192.168.1.2');
      expect(result.info!.port, 3128);
      expect(gsettings.calls, <String>[
        'gsettings get org.gnome.system.proxy mode',
        'gsettings get org.gnome.system.proxy.https host',
        'gsettings get org.gnome.system.proxy.http host',
        'gsettings get org.gnome.system.proxy.http port',
        'gsettings get org.gnome.system.proxy ignore-hosts',
      ]);
    });

    test('manual 模式的 ignore-hosts 映射为 exclusionList', () async {
      final gsettings = _FakeGsettings(<String, String>{
        'org.gnome.system.proxy mode': "'manual'",
        'org.gnome.system.proxy.https host': "'127.0.0.1'",
        'org.gnome.system.proxy.https port': '8080',
        'org.gnome.system.proxy ignore-hosts': "['*.local', '10.0.0.0/8']",
      });
      final result = await _readWithSettings(gsettings);
      expect(result.isConfigured, isTrue);
      final info = result.info!;
      expect(info.exclusionList, <String>['*.local', '10.0.0.0/8']);
      expect(info.isExcludedForHost('printer.local'), isTrue);
      expect(info.isExcludedForHost('example.com'), isFalse);
    });

    test('auto 模式读取 autoconfig-url 为 pacUrl', () async {
      final gsettings = _FakeGsettings(<String, String>{
        'org.gnome.system.proxy mode': "'auto'",
        'org.gnome.system.proxy autoconfig-url':
            "'http://wpad.example.com/proxy.pac'",
        'org.gnome.system.proxy ignore-hosts': "['localhost']",
      });
      final result = await _readWithSettings(gsettings);
      expect(result.status, SystemProxyReadStatus.configured);
      final info = result.info!;
      expect(info.host, isEmpty);
      expect(info.port, 0);
      expect(info.pacUrl, 'http://wpad.example.com/proxy.pac');
      expect(info.hasPac, isTrue);
      expect(info.hasHostProxy, isFalse);
      expect(info.exclusionList, <String>['localhost']);
      expect(info.directiveForHost('example.com'), 'DIRECT');
    });

    test('auto 模式 autoconfig-url 为空时 unconfigured', () async {
      final gsettings = _FakeGsettings(<String, String>{
        'org.gnome.system.proxy mode': "'auto'",
        'org.gnome.system.proxy autoconfig-url': "''",
      });
      final result = await _readWithSettings(gsettings);
      expect(result.isUnconfigured, isTrue);
      expect(result.info, isNull);
    });

    test('mode=none 时 unconfigured，且不再查询其它键', () async {
      final gsettings = _FakeGsettings(<String, String>{
        'org.gnome.system.proxy mode': "'none'",
      });
      final result = await _readWithSettings(gsettings);
      expect(result.status, SystemProxyReadStatus.unconfigured);
      expect(result.isUnconfigured, isTrue);
      expect(result.info, isNull);
      expect(gsettings.calls, <String>[
        'gsettings get org.gnome.system.proxy mode',
      ]);
    });

    test('manual 模式无有效 host/port 时 unconfigured', () async {
      final gsettings = _FakeGsettings(<String, String>{
        'org.gnome.system.proxy mode': "'manual'",
        'org.gnome.system.proxy.https host': "''",
        'org.gnome.system.proxy.https port': '0',
        'org.gnome.system.proxy.http host': "''",
        'org.gnome.system.proxy.http port': '0',
      });
      final result = await _readWithSettings(gsettings);
      expect(result.isUnconfigured, isTrue);
      expect(result.info, isNull);
    });

    test('gsettings 命令失败（runner 非 0）时 unconfigured', () async {
      final gsettings = _FakeGsettings()..failAll = true;
      final result = await _readWithSettings(gsettings);
      expect(result.status, SystemProxyReadStatus.unconfigured);
      expect(result.info, isNull);
      expect(gsettings.calls, isNotEmpty);
    });

    test('runner 抛异常时不向上抛出，返回 unconfigured', () async {
      final result = await readLinuxSystemProxy(
        runner: _throwingRunner,
        environment: const <String, String>{},
      );
      expect(result.status, SystemProxyReadStatus.unconfigured);
      expect(result.info, isNull);
    });
  });

  group('LinuxSystemProxyReader 读取器类', () {
    test('const 构造 + 注入 environment：环境变量命中即 configured，不调用 gsettings', () async {
      const reader = LinuxSystemProxyReader(
        environment: <String, String>{'https_proxy': 'http://127.0.0.1:8443'},
      );
      expect(reader, isA<SystemProxyReader>());

      final result = await reader.read();
      expect(result.status, SystemProxyReadStatus.configured);
      expect(result.isConfigured, isTrue);
      expect(result.info!.host, '127.0.0.1');
      expect(result.info!.port, 8443);
    });

    test('注入 runner：环境变量未命中时走 GNOME gsettings', () async {
      final gsettings = _FakeGsettings(<String, String>{
        'org.gnome.system.proxy mode': "'manual'",
        'org.gnome.system.proxy.https host': "'127.0.0.1'",
        'org.gnome.system.proxy.https port': '8080',
        'org.gnome.system.proxy ignore-hosts': "['*.local']",
      });
      final reader = LinuxSystemProxyReader(
        runner: gsettings.run,
        environment: const <String, String>{},
      );

      final result = await reader.read();
      expect(result.isConfigured, isTrue);
      expect(result.info!.host, '127.0.0.1');
      expect(result.info!.port, 8080);
      expect(result.info!.exclusionList, <String>['*.local']);
      expect(gsettings.calls, isNotEmpty);
    });

    test('runner 抛异常时不向上抛出，返回 unconfigured', () async {
      final reader = LinuxSystemProxyReader(
        runner: _throwingRunner,
        environment: const <String, String>{},
      );

      final result = await reader.read();
      expect(result.status, SystemProxyReadStatus.unconfigured);
      expect(result.info, isNull);
    });
  });
}
