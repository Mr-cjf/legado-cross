/// Windows 系统代理读取器测试。
///
/// 全部使用 fixture 字符串与假 runner，不调用真实 `reg`，不启动任何进程。
/// 覆盖：
/// - `reg query` 输出解析：`ProxyEnable` 开关语义、`host:port` 与分协议写法、
///   `ProxyOverride` 分号列表与 `<local>`、`AutoConfigURL`（PAC-only / 并存）；
/// - CRLF/缩进/空白/键名大小写容错，错误文本与空输出降级；
/// - runner 非 0 退出码（键不存在等）与抛异常 → `unconfigured`；降级退出码
///   （启动失败/超时）→ `unsupported`；
/// - 假 runner 校验 executable 为 `reg`、参数为 `query <Internet Settings 键>`；
/// - `WindowsSystemProxyReader` 实现 `SystemProxyReader` 并透传注入的 runner。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/engine/system_proxy/system_proxy_reader.dart';
import 'package:legado_cross/core/engine/system_proxy/windows_system_proxy_reader.dart';

/// `reg query` 输出的键路径行；同时用于校验 runner 参数与实际查询目标一致。
const String _keyHeader =
    r'HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Internet Settings';

/// 拼装 `reg query` 风格输出：键路径行 + 4 空格缩进的值行（CRLF 换行）。
String _regOutput(List<String> valueLines) {
  final buffer = StringBuffer()
    ..write(_keyHeader)
    ..write('\r\n');
  for (final line in valueLines) {
    buffer
      ..write('    ')
      ..write(line)
      ..write('\r\n');
  }
  return buffer.toString();
}

/// 记录调用参数并返回固定结果的假 runner（不启动任何真实进程）。
class _FakeRunner {
  _FakeRunner(this.result);

  /// 每次调用返回的固定结果。
  final SystemProxyCommandResult result;

  /// 依次收到的可执行文件名。
  final List<String> executables = <String>[];

  /// 依次收到的参数列表（拷贝保存，避免调用方复用可变列表）。
  final List<List<String>> argumentLists = <List<String>>[];

  Future<SystemProxyCommandResult> call(
    String executable,
    List<String> arguments,
  ) async {
    executables.add(executable);
    argumentLists.add(List<String>.of(arguments));
    return result;
  }
}

void main() {
  group('parseWindowsSystemProxyOutput', () {
    test('ProxyEnable=0x0 时即使存在 ProxyServer 也返回 unconfigured', () {
      final result = parseWindowsSystemProxyOutput(
        _regOutput(<String>[
          'ProxyEnable    REG_DWORD    0x0',
          'ProxyServer    REG_SZ    127.0.0.1:7890',
        ]),
      );
      expect(result.status, SystemProxyReadStatus.unconfigured);
      expect(result.isUnconfigured, isTrue);
      expect(result.isConfigured, isFalse);
      expect(result.info, isNull);
    });

    test('ProxyEnable 缺失/非 1/非 REG_DWORD 都不启用手动代理', () {
      for (final enableLine in <String?>[
        'ProxyEnable    REG_DWORD    0x0',
        'ProxyEnable    REG_DWORD    0x2',
        'ProxyEnable    REG_DWORD    0x00000000',
        'ProxyEnable    REG_SZ    0x1',
        null,
      ]) {
        final result = parseWindowsSystemProxyOutput(
          _regOutput(<String>[
            ?enableLine,
            'ProxyServer    REG_SZ    127.0.0.1:7890',
          ]),
        );
        expect(
          result.status,
          SystemProxyReadStatus.unconfigured,
          reason: 'enableLine=$enableLine',
        );
        expect(result.info, isNull, reason: 'enableLine=$enableLine');
      }
    });

    test('简单 host:port → configured，校验 host/port 与代理指令', () {
      final result = parseWindowsSystemProxyOutput(
        _regOutput(<String>[
          'ProxyEnable    REG_DWORD    0x1',
          'ProxyServer    REG_SZ    127.0.0.1:7890',
        ]),
      );
      expect(result.status, SystemProxyReadStatus.configured);
      expect(result.isConfigured, isTrue);
      final info = result.info!;
      expect(info.host, '127.0.0.1');
      expect(info.port, 7890);
      expect(info.exclusionList, isEmpty);
      expect(info.pacUrl, isNull);
      expect(info.hasPac, isFalse);
      expect(info.hasHostProxy, isTrue);
      expect(info.directiveForHost('example.com'), 'PROXY 127.0.0.1:7890');
    });

    test('分协议 ProxyServer 优先 https=，其次 http=，忽略 socks=', () {
      final preferHttps = parseWindowsSystemProxyOutput(
        _regOutput(<String>[
          'ProxyEnable    REG_DWORD    0x1',
          'ProxyServer    REG_SZ    '
              'http=10.0.0.1:8080;https=10.0.0.2:8443;socks=10.0.0.3:1080',
        ]),
      );
      expect(preferHttps.isConfigured, isTrue);
      expect(preferHttps.info!.host, '10.0.0.2');
      expect(preferHttps.info!.port, 8443);
      expect(
        preferHttps.info!.directiveForHost('example.com'),
        'PROXY 10.0.0.2:8443',
      );

      final httpOnly = parseWindowsSystemProxyOutput(
        _regOutput(<String>[
          'ProxyEnable    REG_DWORD    0x1',
          'ProxyServer    REG_SZ    http=10.0.0.5:3128',
        ]),
      );
      expect(httpOnly.isConfigured, isTrue);
      expect(httpOnly.info!.host, '10.0.0.5');
      expect(httpOnly.info!.port, 3128);

      // 只有 socks=：HttpClient 的 PROXY 指令不承载 SOCKS，视为无手动代理。
      final socksOnly = parseWindowsSystemProxyOutput(
        _regOutput(<String>[
          'ProxyEnable    REG_DWORD    0x1',
          'ProxyServer    REG_SZ    socks=10.0.0.3:1080',
        ]),
      );
      expect(socksOnly.status, SystemProxyReadStatus.unconfigured);
      expect(socksOnly.info, isNull);
    });

    test('分协议条目容忍 http:// 前缀与空格，缺端口时用默认端口', () {
      final result = parseWindowsSystemProxyOutput(
        _regOutput(<String>[
          'ProxyEnable    REG_DWORD    0x1',
          'ProxyServer    REG_SZ    '
              'http = http://10.0.0.9:3128 ; https = http://10.0.0.8:8443',
        ]),
      );
      expect(result.isConfigured, isTrue);
      expect(result.info!.host, '10.0.0.8');
      expect(result.info!.port, 8443);

      final defaultPorts = parseWindowsSystemProxyOutput(
        _regOutput(<String>[
          'ProxyEnable    REG_DWORD    0x1',
          'ProxyServer    REG_SZ    https=proxy.example.com',
        ]),
      );
      expect(defaultPorts.isConfigured, isTrue);
      expect(defaultPorts.info!.host, 'proxy.example.com');
      expect(defaultPorts.info!.port, 443);
    });

    test('ProxyOverride 含 *.example.com;<local> → exclusionList 与本地直连', () {
      final result = parseWindowsSystemProxyOutput(
        _regOutput(<String>[
          'ProxyEnable    REG_DWORD    0x1',
          'ProxyServer    REG_SZ    127.0.0.1:7890',
          'ProxyOverride    REG_SZ    *.example.com;<local>',
        ]),
      );
      expect(result.isConfigured, isTrue);
      final info = result.info!;
      // <local> 按 SystemProxyInfo 现有规则保守映射为 localhost。
      expect(info.exclusionList, <String>['*.example.com', 'localhost']);
      expect(info.isExcludedForHost('example.com'), isTrue);
      expect(info.isExcludedForHost('api.example.com'), isTrue);
      expect(info.isExcludedForHost('localhost'), isTrue);
      expect(info.isExcludedForHost('example.org'), isFalse);
      expect(info.directiveForHost('api.example.com'), 'DIRECT');
      expect(info.directiveForHost('localhost'), 'DIRECT');
      expect(info.directiveForHost('example.org'), 'PROXY 127.0.0.1:7890');
    });

    test('ProxyOverride 去空白、大小写不敏感去重，其余条目原样保留', () {
      final result = parseWindowsSystemProxyOutput(
        _regOutput(<String>[
          'ProxyEnable    REG_DWORD    0x1',
          'ProxyServer    REG_SZ    127.0.0.1:7890',
          'ProxyOverride    REG_SZ    '
              'localhost; *.corp.example ;<LOCAL>;10.0.0.0/8;localhost',
        ]),
      );
      expect(result.info!.exclusionList, <String>[
        'localhost',
        '*.corp.example',
        '10.0.0.0/8',
      ]);
      expect(result.info!.directiveForHost('localhost'), 'DIRECT');
      expect(result.info!.directiveForHost('git.corp.example'), 'DIRECT');
    });

    test('仅 AutoConfigURL → configured 并携带 pacUrl，指令 DIRECT', () {
      final result = parseWindowsSystemProxyOutput(
        _regOutput(<String>[
          'AutoConfigURL    REG_SZ    http://192.168.1.10/proxy.pac',
        ]),
      );
      expect(result.status, SystemProxyReadStatus.configured);
      expect(result.isConfigured, isTrue);
      final info = result.info!;
      expect(info.pacUrl, 'http://192.168.1.10/proxy.pac');
      expect(info.hasPac, isTrue);
      expect(info.host, isEmpty);
      expect(info.port, 0);
      expect(info.hasHostProxy, isFalse);
      expect(info.directiveForHost('example.com'), 'DIRECT');
    });

    test('ProxyEnable=0x0 + AutoConfigURL → PAC-only（忽略 ProxyServer）', () {
      final result = parseWindowsSystemProxyOutput(
        _regOutput(<String>[
          'ProxyEnable    REG_DWORD    0x0',
          'ProxyServer    REG_SZ    127.0.0.1:7890',
          'AutoConfigURL    REG_SZ    http://192.168.1.10/proxy.pac',
        ]),
      );
      expect(result.isConfigured, isTrue);
      final info = result.info!;
      expect(info.pacUrl, 'http://192.168.1.10/proxy.pac');
      expect(info.hasPac, isTrue);
      expect(info.hasHostProxy, isFalse);
      expect(info.host, isEmpty);
      expect(info.port, 0);
      expect(info.directiveForHost('example.com'), 'DIRECT');
    });

    test('手动代理与 PAC 并存：手动代理优先，不携带 pacUrl', () {
      final result = parseWindowsSystemProxyOutput(
        _regOutput(<String>[
          'ProxyEnable    REG_DWORD    0x1',
          'ProxyServer    REG_SZ    127.0.0.1:7890',
          'AutoConfigURL    REG_SZ    http://192.168.1.10/proxy.pac',
        ]),
      );
      expect(result.isConfigured, isTrue);
      final info = result.info!;
      expect(info.host, '127.0.0.1');
      expect(info.port, 7890);
      // 与 macOS 一致：手动代理有效时不携带 pacUrl，避免被降级为 DIRECT。
      expect(info.pacUrl, isNull);
      expect(info.hasPac, isFalse);
      expect(info.hasHostProxy, isTrue);
      expect(info.directiveForHost('example.com'), 'PROXY 127.0.0.1:7890');
    });

    test('ProxyEnable=0x1 但 ProxyServer 缺失/空/非法 → unconfigured', () {
      for (final serverLine in <String?>[
        null,
        'ProxyServer    REG_SZ',
        'ProxyServer    REG_SZ    127.0.0.1:0',
        'ProxyServer    REG_SZ    127.0.0.1:99999',
        'ProxyServer    REG_SZ    :',
        'ProxyServer    REG_SZ    http=',
      ]) {
        final result = parseWindowsSystemProxyOutput(
          _regOutput(<String>['ProxyEnable    REG_DWORD    0x1', ?serverLine]),
        );
        expect(
          result.status,
          SystemProxyReadStatus.unconfigured,
          reason: 'serverLine=$serverLine',
        );
        expect(result.info, isNull, reason: 'serverLine=$serverLine');
      }
    });

    test('ProxyServer 容忍 http:// 前缀与 IPv6 方括号写法', () {
      final withScheme = parseWindowsSystemProxyOutput(
        _regOutput(<String>[
          'ProxyEnable    REG_DWORD    0x1',
          'ProxyServer    REG_SZ    http://10.1.2.3:3128/',
        ]),
      );
      expect(withScheme.isConfigured, isTrue);
      expect(withScheme.info!.host, '10.1.2.3');
      expect(withScheme.info!.port, 3128);

      final ipv6 = parseWindowsSystemProxyOutput(
        _regOutput(<String>[
          'ProxyEnable    REG_DWORD    0x1',
          'ProxyServer    REG_SZ    [::1]:8080',
        ]),
      );
      expect(ipv6.isConfigured, isTrue);
      expect(ipv6.info!.host, '::1');
      expect(ipv6.info!.port, 8080);
      expect(ipv6.info!.directiveForHost('example.com'), 'PROXY [::1]:8080');
    });

    test('容错 CRLF/前后空白/键名大小写/空行', () {
      final result = parseWindowsSystemProxyOutput(
        '\r\n'
        '$_keyHeader\r\n'
        '   pRoXyEnAbLe    REG_DWORD    0x1  \r\n'
        '  proxyserver  REG_SZ   http://10.1.2.3:3128   \r\n'
        '  ProxyOverride  REG_SZ   LocalHost ; *.Intranet.Example \r\n'
        '\r\n',
      );
      expect(result.isConfigured, isTrue);
      final info = result.info!;
      expect(info.host, '10.1.2.3');
      expect(info.port, 3128);
      expect(info.exclusionList, <String>['LocalHost', '*.Intranet.Example']);
      expect(info.directiveForHost('localhost'), 'DIRECT');
      expect(info.directiveForHost('api.intranet.example'), 'DIRECT');
      expect(info.directiveForHost('example.org'), 'PROXY 10.1.2.3:3128');
    });

    test('空输出、键路径行与错误文本 → unconfigured', () {
      for (final output in <String>[
        '',
        '   \r\n',
        '$_keyHeader\r\n',
        'ERROR: The system was unable to find the specified registry key or value.\r\n',
      ]) {
        final result = parseWindowsSystemProxyOutput(output);
        expect(
          result.status,
          SystemProxyReadStatus.unconfigured,
          reason: 'output=$output',
        );
        expect(result.info, isNull, reason: 'output=$output');
      }
    });
  });

  group('readWindowsSystemProxy 与 WindowsSystemProxyReader', () {
    test('通过 runner 执行 reg query 并解析 configured 结果', () async {
      final fake = _FakeRunner(
        SystemProxyCommandResult(
          exitCode: 0,
          stdout: _regOutput(<String>[
            'ProxyEnable    REG_DWORD    0x1',
            'ProxyServer    REG_SZ    127.0.0.1:7890',
          ]),
        ),
      );

      final result = await readWindowsSystemProxy(runner: fake.call);

      // 校验 runner 收到的 executable 与 args 完全正确。
      expect(fake.executables, <String>['reg']);
      expect(fake.argumentLists, <List<String>>[
        <String>[
          'query',
          r'HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings',
        ],
      ]);
      expect(result.isConfigured, isTrue);
      expect(result.info!.host, '127.0.0.1');
      expect(result.info!.port, 7890);
    });

    test('runner 退出码非 0 → unconfigured（即使 stdout 含有效配置）', () async {
      final fake = _FakeRunner(
        SystemProxyCommandResult(
          exitCode: 1,
          stdout: _regOutput(<String>[
            'ProxyEnable    REG_DWORD    0x1',
            'ProxyServer    REG_SZ    127.0.0.1:7890',
          ]),
          stderr: 'ERROR: The system was unable to find the specified registry key or value.',
        ),
      );

      final result = await readWindowsSystemProxy(runner: fake.call);

      expect(fake.executables, <String>['reg']);
      expect(fake.argumentLists, hasLength(1));
      expect(result.status, SystemProxyReadStatus.unconfigured);
      expect(result.isUnconfigured, isTrue);
      expect(result.isUnsupported, isFalse);
      expect(result.info, isNull);
    });

    test('降级退出码（超时/启动失败）→ unsupported', () async {
      final fake = _FakeRunner(
        const SystemProxyCommandResult(
          exitCode: kSystemProxyCommandFailureExitCode,
          stderr: 'system proxy command timed out',
        ),
      );

      final result = await readWindowsSystemProxy(runner: fake.call);

      expect(result.status, SystemProxyReadStatus.unsupported);
      expect(result.isUnsupported, isTrue);
      expect(result.info, isNull);
    });

    test('runner 抛出异常 → unconfigured，不向上抛', () async {
      Future<SystemProxyCommandResult> throwingRunner(
        String executable,
        List<String> arguments,
      ) async {
        throw StateError('runner boom');
      }

      final result = await readWindowsSystemProxy(runner: throwingRunner);
      expect(result.status, SystemProxyReadStatus.unconfigured);
      expect(result.info, isNull);
    });

    test('退出码 0 但输出无有效配置 → unconfigured', () async {
      final fake = _FakeRunner(
        SystemProxyCommandResult(
          exitCode: 0,
          stdout: _regOutput(<String>[
            'ProxyEnable    REG_DWORD    0x0',
            'ProxyServer    REG_SZ    127.0.0.1:7890',
          ]),
        ),
      );

      final result = await readWindowsSystemProxy(runner: fake.call);
      expect(result.isUnconfigured, isTrue);
      expect(result.info, isNull);
    });

    test(
      'WindowsSystemProxyReader 实现 SystemProxyReader 并透传注入的 runner',
      () async {
        final fake = _FakeRunner(
          SystemProxyCommandResult(
            exitCode: 0,
            stdout: _regOutput(<String>[
              'AutoConfigURL    REG_SZ    http://192.168.1.10/proxy.pac',
            ]),
          ),
        );

        final SystemProxyReader reader = WindowsSystemProxyReader(
          runner: fake.call,
        );
        final result = await reader.read();

        expect(fake.executables, <String>['reg']);
        expect(fake.argumentLists, <List<String>>[
          <String>[
            'query',
            r'HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings',
          ],
        ]);
        expect(result.isConfigured, isTrue);
        expect(result.info!.pacUrl, 'http://192.168.1.10/proxy.pac');
        expect(result.info!.hasPac, isTrue);
        expect(result.info!.directiveForHost('example.com'), 'DIRECT');
      },
    );

    test('导出的常量与命令约定一致', () {
      expect(kWindowsSystemProxyExecutable, 'reg');
      // 查询用的简写 HKCU 与 reg query 输出里的 HKEY_CURRENT_USER 等价。
      expect(
        kWindowsInternetSettingsKey,
        r'HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings',
      );
      expect(kWindowsSystemProxyArguments, <String>[
        'query',
        r'HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings',
      ]);
    });
  });
}
