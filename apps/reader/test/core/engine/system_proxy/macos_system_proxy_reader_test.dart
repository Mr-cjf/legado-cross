/// macOS 系统代理读取器测试。
///
/// 全部使用 fixture 字符串与假 runner，不调用真实 `scutil`，不启动任何进程。
/// 覆盖：
/// - `scutil --proxy` 输出解析：HTTP/HTTPS 启用与优先级、PAC-only、全部禁用；
/// - `ExceptionsList` 块状与内联数组形式提取，以及排除列表匹配行为；
/// - CRLF/缩进/空白/键名大小写容错、嵌套 `__SCOPED__` 不覆盖顶层；
/// - runner 返回失败退出码（-1）→ `unsupported`；其它非 0 / 抛异常 → `unconfigured`；
/// - 假 runner 校验 `scutil --proxy`。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/engine/system_proxy/macos_system_proxy_reader.dart';
import 'package:legado_cross/core/engine/system_proxy/system_proxy_reader.dart';

/// 仅启用 HTTP 代理（HTTPS 未启用），带块状 ExceptionsList。
const String _httpOnlyFixture = '''
<dictionary> {
  ExceptionsList : <array> {
    0 : *.local
    1 : 169.254/16
    2 : 127.0.0.1
  }
  FTPPassive : 1
  HTTPEnable : 1
  HTTPPort : 8888
  HTTPProxy : 192.168.1.10
  HTTPSEnable : 0
  ProxyAutoConfigEnable : 0
  ProxyAutoDiscoveryEnable : 0
  SOCKSEnable : 0
}
''';

/// HTTP 与 HTTPS 同时启用，HTTPS 优先。
const String _httpsAndHttpFixture = '''
<dictionary> {
  HTTPEnable : 1
  HTTPPort : 8080
  HTTPProxy : 10.0.0.1
  HTTPSEnable : 1
  HTTPSPort : 9443
  HTTPSProxy : 10.0.0.2
  ProxyAutoConfigEnable : 0
}
''';

/// HTTPSEnable=1 但缺少 HTTPSProxy/HTTPSPort，应回退到 HTTP。
const String _httpsIncompleteFixture = '''
<dictionary> {
  HTTPEnable : 1
  HTTPPort : 8080
  HTTPProxy : 10.0.0.1
  HTTPSEnable : 1
}
''';

/// 手动代理均未启用，仅 PAC 启用。
const String _pacOnlyFixture = '''
<dictionary> {
  ExceptionsList : <array> {
    0 : *.local
  }
  HTTPEnable : 0
  HTTPSEnable : 0
  ProxyAutoConfigEnable : 1
  ProxyAutoConfigURLString : http://192.168.1.10/proxy.pac
}
''';

/// 手动代理与 PAC 同时启用：手动代理优先且不携带 pacUrl。
const String _manualAndPacFixture = '''
<dictionary> {
  HTTPEnable : 1
  HTTPPort : 8080
  HTTPProxy : 10.0.0.7
  HTTPSEnable : 0
  ProxyAutoConfigEnable : 1
  ProxyAutoConfigURLString : http://192.168.1.10/proxy.pac
}
''';

/// 全部代理开关关闭。
const String _allDisabledFixture = '''
<dictionary> {
  ExceptionsList : <array> {
    0 : *.local
  }
  HTTPEnable : 0
  HTTPSEnable : 0
  ProxyAutoConfigEnable : 0
  ProxyAutoDiscoveryEnable : 0
  SOCKSEnable : 0
}
''';

/// CRLF 换行 + 小写键名 + 额外缩进/空白。
const String _messyCrlfFixture =
    '<dictionary> {\r\n'
    '    httpenable : 1\r\n'
    '    httpproxy :   10.1.2.3  \r\n'
    '    httpPort : 3128\r\n'
    '    httpsEnable : 0\r\n'
    '    exceptionslist : <array> {\r\n'
    '        0 : *.local\r\n'
    '        1 : .corp.example\r\n'
    '    }\r\n'
    '}\r\n';

/// 单行内联 ExceptionsList 数组。
const String _inlineExceptionsFixture = '''
<dictionary> {
  ExceptionsList : <array> { 0 : *.local, 1 : 169.254/16, 2 : localhost }
  HTTPEnable : 1
  HTTPPort : 8080
  HTTPProxy : 10.0.0.5
  HTTPSEnable : 0
}
''';

/// 含嵌套 `__SCOPED__` 字典：只取顶层配置，嵌套内容应被忽略。
const String _scopedFixture = '''
<dictionary> {
  ExceptionsList : <array> {
    0 : *.local
  }
  HTTPEnable : 1
  HTTPPort : 8888
  HTTPProxy : 10.0.0.9
  HTTPSEnable : 0
  ProxyAutoConfigEnable : 0
  __SCOPED__ : <dictionary> {
    en0 : <dictionary> {
      HTTPEnable : 1
      HTTPPort : 9999
      HTTPProxy : 172.16.0.1
    }
    en1 : <dictionary> {
      HTTPEnable : 0
    }
  }
}
''';

/// 开关启用但主机或端口无效。
const String _invalidProxyFixture = '''
<dictionary> {
  HTTPEnable : 1
  HTTPPort : 0
  HTTPProxy : 10.0.0.1
  HTTPSEnable : 1
  HTTPSPort : 8080
  HTTPSProxy :
}
''';

/// PAC 启用但 URL 为空。
const String _pacWithoutUrlFixture = '''
<dictionary> {
  HTTPEnable : 0
  HTTPSEnable : 0
  ProxyAutoConfigEnable : 1
  ProxyAutoConfigURLString :
}
''';

/// IPv6 代理主机（directiveForHost 应加方括号）。
const String _ipv6Fixture = '''
<dictionary> {
  HTTPEnable : 0
  HTTPSEnable : 1
  HTTPSPort : 8080
  HTTPSProxy : 2001:db8::1
}
''';

void main() {
  group('parseMacosSystemProxyOutput', () {
    test('HTTP 启用 → configured（主机/端口/排除列表/指示指令）', () {
      final result = parseMacosSystemProxyOutput(_httpOnlyFixture);
      expect(result.status, SystemProxyReadStatus.configured);
      expect(result.isConfigured, isTrue);
      expect(result.isUnconfigured, isFalse);
      expect(result.isUnsupported, isFalse);
      final info = result.info!;
      expect(info.host, '192.168.1.10');
      expect(info.port, 8888);
      expect(info.exclusionList, <String>[
        '*.local',
        '169.254/16',
        '127.0.0.1',
      ]);
      expect(info.pacUrl, isNull);
      expect(info.hasHostProxy, isTrue);
      expect(info.directiveForHost('example.com'), 'PROXY 192.168.1.10:8888');
    });

    test('HTTPS 与 HTTP 同时启用时优先 HTTPS', () {
      final result = parseMacosSystemProxyOutput(_httpsAndHttpFixture);
      expect(result.status, SystemProxyReadStatus.configured);
      final info = result.info!;
      expect(info.host, '10.0.0.2');
      expect(info.port, 9443);
      expect(info.directiveForHost('example.com'), 'PROXY 10.0.0.2:9443');
    });

    test('HTTPS 启用但缺少主机/端口时回退 HTTP', () {
      final result = parseMacosSystemProxyOutput(_httpsIncompleteFixture);
      expect(result.status, SystemProxyReadStatus.configured);
      final info = result.info!;
      expect(info.host, '10.0.0.1');
      expect(info.port, 8080);
      expect(info.directiveForHost('example.com'), 'PROXY 10.0.0.1:8080');
    });

    test('仅 PAC 启用 → configured 带 pacUrl，指示指令降级 DIRECT', () {
      final result = parseMacosSystemProxyOutput(_pacOnlyFixture);
      expect(result.status, SystemProxyReadStatus.configured);
      final info = result.info!;
      expect(info.hasPac, isTrue);
      expect(info.pacUrl, 'http://192.168.1.10/proxy.pac');
      expect(info.hasHostProxy, isFalse);
      expect(info.exclusionList, <String>['*.local']);
      expect(info.directiveForHost('example.com'), 'DIRECT');
    });

    test('手动代理与 PAC 同时启用时手动代理优先且不带 pacUrl', () {
      final result = parseMacosSystemProxyOutput(_manualAndPacFixture);
      expect(result.status, SystemProxyReadStatus.configured);
      final info = result.info!;
      expect(info.host, '10.0.0.7');
      expect(info.port, 8080);
      expect(info.pacUrl, isNull);
      expect(info.hasPac, isFalse);
      expect(info.directiveForHost('example.com'), 'PROXY 10.0.0.7:8080');
    });

    test('全部禁用 / 空输出 / 无关文本 → unconfigured', () {
      for (final output in <String>[
        _allDisabledFixture,
        '',
        '   \n\t\n',
        'not scutil output',
        '<dictionary> {\n}',
      ]) {
        final result = parseMacosSystemProxyOutput(output);
        expect(
          result.status,
          SystemProxyReadStatus.unconfigured,
          reason: '输出应判定为未配置: ${output.replaceAll('\n', r'\n')}',
        );
        expect(result.isUnconfigured, isTrue);
        expect(result.info, isNull);
      }
    });

    test('启用但代理主机/端口无效 → unconfigured', () {
      final result = parseMacosSystemProxyOutput(_invalidProxyFixture);
      expect(result.status, SystemProxyReadStatus.unconfigured);
      expect(result.info, isNull);
    });

    test('PAC 启用但 URL 为空 → unconfigured', () {
      final result = parseMacosSystemProxyOutput(_pacWithoutUrlFixture);
      expect(result.status, SystemProxyReadStatus.unconfigured);
      expect(result.info, isNull);
    });

    test('ExceptionsList 块状提取并遵循 exclusionList 匹配规则', () {
      final result = parseMacosSystemProxyOutput(_httpOnlyFixture);
      final info = result.info!;
      expect(info.exclusionList, <String>[
        '*.local',
        '169.254/16',
        '127.0.0.1',
      ]);
      expect(info.isExcludedForHost('printer.local'), isTrue);
      expect(info.isExcludedForHost('127.0.0.1'), isTrue);
      expect(info.isExcludedForHost('example.com'), isFalse);
      expect(info.directiveForHost('printer.local'), 'DIRECT');
      expect(info.directiveForHost('example.com'), 'PROXY 192.168.1.10:8888');
    });

    test('ExceptionsList 内联数组形式同样可提取', () {
      final result = parseMacosSystemProxyOutput(_inlineExceptionsFixture);
      expect(result.status, SystemProxyReadStatus.configured);
      final info = result.info!;
      expect(info.exclusionList, <String>[
        '*.local',
        '169.254/16',
        'localhost',
      ]);
      expect(info.isExcludedForHost('localhost'), isTrue);
      expect(info.isExcludedForHost('nas.local'), isTrue);
      expect(info.isExcludedForHost('example.com'), isFalse);
    });

    test('容忍 CRLF、缩进/空白与键名大小写', () {
      final result = parseMacosSystemProxyOutput(_messyCrlfFixture);
      expect(result.status, SystemProxyReadStatus.configured);
      final info = result.info!;
      expect(info.host, '10.1.2.3');
      expect(info.port, 3128);
      expect(info.exclusionList, <String>['*.local', '.corp.example']);
      expect(info.isExcludedForHost('a.corp.example'), isTrue);
      expect(info.directiveForHost('example.com'), 'PROXY 10.1.2.3:3128');
    });

    test('嵌套 __SCOPED__ 字典不覆盖顶层配置', () {
      final result = parseMacosSystemProxyOutput(_scopedFixture);
      expect(result.status, SystemProxyReadStatus.configured);
      final info = result.info!;
      expect(info.host, '10.0.0.9');
      expect(info.port, 8888);
      expect(info.exclusionList, <String>['*.local']);
    });

    test('IPv6 代理主机在指示指令中加方括号', () {
      final result = parseMacosSystemProxyOutput(_ipv6Fixture);
      expect(result.status, SystemProxyReadStatus.configured);
      final info = result.info!;
      expect(info.host, '2001:db8::1');
      expect(info.port, 8080);
      expect(info.directiveForHost('example.com'), 'PROXY [2001:db8::1]:8080');
    });
  });

  group('readMacosSystemProxy', () {
    test('以 scutil --proxy 调用 runner 并解析输出', () async {
      final calls = <(String, List<String>)>[];
      Future<SystemProxyCommandResult> fakeRunner(
        String executable,
        List<String> arguments,
      ) async {
        calls.add((executable, List<String>.of(arguments)));
        return const SystemProxyCommandResult(
          exitCode: 0,
          stdout: _httpOnlyFixture,
        );
      }

      final result = await readMacosSystemProxy(runner: fakeRunner);
      expect(calls, hasLength(1));
      expect(calls.single.$1, 'scutil');
      expect(calls.single.$2, <String>['--proxy']);
      expect(result.status, SystemProxyReadStatus.configured);
      expect(result.info!.host, '192.168.1.10');
      expect(result.info!.port, 8888);
    });

    test('runner 退出码非 0 → unconfigured', () async {
      final calls = <String>[];
      Future<SystemProxyCommandResult> failingRunner(
        String executable,
        List<String> arguments,
      ) async {
        calls.add(executable);
        return const SystemProxyCommandResult(
          exitCode: 1,
          stdout: _httpOnlyFixture,
          stderr: 'scutil: failed',
        );
      }

      final result = await readMacosSystemProxy(runner: failingRunner);
      expect(calls, hasLength(1));
      expect(result.status, SystemProxyReadStatus.unconfigured);
      expect(result.isUnconfigured, isTrue);
      expect(result.info, isNull);
    });

    test('runner 返回失败退出码（-1）→ unsupported', () async {
      final result = await readMacosSystemProxy(
        runner: (executable, arguments) async => const SystemProxyCommandResult(
          exitCode: kSystemProxyCommandFailureExitCode,
          stderr: 'system proxy command timed out',
        ),
      );
      expect(result.status, SystemProxyReadStatus.unsupported);
      expect(result.isUnsupported, isTrue);
      expect(result.isUnconfigured, isFalse);
      expect(result.info, isNull);
    });

    test('runner 抛出异常 → 降级 unconfigured', () async {
      Future<SystemProxyCommandResult> throwingRunner(
        String executable,
        List<String> arguments,
      ) async {
        throw StateError('runner failed');
      }

      final result = await readMacosSystemProxy(runner: throwingRunner);
      expect(result.status, SystemProxyReadStatus.unconfigured);
      expect(result.info, isNull);
    });
  });

  group('MacosSystemProxyReader', () {
    test('委托注入的 runner 读取并解析', () async {
      final reader = MacosSystemProxyReader(
        runner: (executable, arguments) async => const SystemProxyCommandResult(
          exitCode: 0,
          stdout: _pacOnlyFixture,
        ),
      );

      final result = await reader.read();
      expect(result.status, SystemProxyReadStatus.configured);
      expect(result.info!.pacUrl, 'http://192.168.1.10/proxy.pac');
      expect(result.info!.directiveForHost('example.com'), 'DIRECT');
    });

    test('runner 非 0 时返回 unconfigured', () async {
      final reader = MacosSystemProxyReader(
        runner: (executable, arguments) async =>
            const SystemProxyCommandResult(exitCode: 2),
      );

      final result = await reader.read();
      expect(result.status, SystemProxyReadStatus.unconfigured);
      expect(result.info, isNull);
    });

    test('runner 返回失败退出码（-1）时返回 unsupported', () async {
      final reader = MacosSystemProxyReader(
        runner: (executable, arguments) async => const SystemProxyCommandResult(
          exitCode: kSystemProxyCommandFailureExitCode,
        ),
      );

      final result = await reader.read();
      expect(result.status, SystemProxyReadStatus.unsupported);
      expect(result.info, isNull);
    });
  });
}
