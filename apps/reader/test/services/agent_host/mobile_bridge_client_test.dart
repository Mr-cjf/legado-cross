import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/agent_host/agent_host_errors.dart';
import 'package:legado_cross/services/agent_host/agent_host_layout.dart';
import 'package:legado_cross/services/agent_host/mobile_bridge_client.dart';

/// 本机回环 TLS 测试夹具：运行时用 openssl 生成临时自签证书，测试结束即删除，
/// 不向仓库提交证书或私钥。
final String? _opensslPath = _locateOpenssl();
String? _certPath;
String? _keyPath;
String? _pin;

final List<Directory> _tempDirs = <Directory>[];
final List<_TestCompanion> _companions = <_TestCompanion>[];
Directory? _tlsDir;

Object? get _tlsSkip => _opensslPath == null
    ? 'openssl not found in OPENSSL env, PATH or known Git/OpenSSL locations'
    : null;

String _joinPath(String a, String b) {
  final sep = Platform.pathSeparator;
  final left = a.replaceAll('/', sep).replaceAll('\\', sep);
  final trimmed = left.endsWith(sep)
      ? left.substring(0, left.length - 1)
      : left;
  return '$trimmed$sep$b';
}

String? _locateOpenssl() {
  // 仅用于验证“无 openssl 时 TLS 用例被跳过、纯单测仍执行”的测试开关。
  if (Platform.environment['LEGADO_TEST_FORCE_MISSING_OPENSSL'] == '1') {
    return null;
  }
  final env =
      Platform.environment['OPENSSL'] ?? Platform.environment['OPENSSL_BIN'];
  final candidates = <String>[
    if (env != null && env.isNotEmpty) env,
    r'C:\Program Files\Git\usr\bin\openssl.exe',
    r'C:\Program Files\Git\mingw64\bin\openssl.exe',
    r'C:\Program Files\Git\ucrt64\bin\openssl.exe',
    r'C:\Program Files\OpenSSL-Win64\bin\openssl.exe',
    r'C:\Program Files (x86)\OpenSSL-Win32\bin\openssl.exe',
    r'C:\Strawberry\c\bin\openssl.exe',
    r'C:\msys64\usr\bin\openssl.exe',
    '/usr/bin/openssl',
    '/usr/local/bin/openssl',
    '/opt/homebrew/bin/openssl',
  ];
  for (final candidate in candidates) {
    if (File(candidate).existsSync()) return candidate;
  }
  try {
    final probe = Process.runSync('openssl', <String>['version']);
    if (probe.exitCode == 0) return 'openssl';
  } catch (_) {
    // PATH 中也没有。
  }
  return null;
}

String _sha256HexOfPem(String pem) {
  final bytes = <int>[];
  final lines = pem.split(RegExp(r'\r?\n'));
  var inBlock = false;
  for (final line in lines) {
    if (line.startsWith('-----BEGIN CERTIFICATE-----')) {
      inBlock = true;
      continue;
    }
    if (line.startsWith('-----END CERTIFICATE-----')) break;
    if (inBlock) bytes.addAll(base64.decode(line.trim()));
  }
  if (bytes.isEmpty) throw StateError('empty certificate PEM');
  return sha256.convert(bytes).toString();
}

Future<void> _generateCertificate() async {
  final openssl = _opensslPath;
  if (openssl == null) return;
  final dir = await Directory.systemTemp.createTemp('legado_mobile_tls_');
  _tlsDir = dir;
  _certPath = _joinPath(dir.path, 'cert.pem');
  _keyPath = _joinPath(dir.path, 'key.pem');
  final result = await Process.run(openssl, <String>[
    'req',
    '-x509',
    '-newkey',
    'rsa:2048',
    '-keyout',
    _keyPath!,
    '-out',
    _certPath!,
    '-days',
    '2',
    '-nodes',
    '-subj',
    '/CN=legado-mobile-test',
  ]);
  if (result.exitCode != 0) {
    throw StateError('openssl failed: ${result.stderr}');
  }
  _pin = _sha256HexOfPem(File(_certPath!).readAsStringSync());
}

Future<void>? _tlsCertificateFuture;

/// 仅由需要证书的 TLS 用例组调用：openssl 缺失时静默返回（用例会 skip），
/// openssl 存在但生成失败时把错误抛给这些组，真实报告失败。
Future<void> _ensureCertificate() =>
    _tlsCertificateFuture ??= _generateCertificate();

Future<AgentHostLayout> _newLayout() async {
  final dir = await Directory.systemTemp.createTemp('legado_mobile_bridge_');
  _tempDirs.add(dir);
  final root = Directory(_joinPath(dir.path, 'agent_host'));
  await root.create(recursive: true);
  return AgentHostLayout(root.path);
}

Future<_TestCompanion> _startCompanion() async {
  final companion = await _TestCompanion.start();
  _companions.add(companion);
  return companion;
}

File _pairingFile(AgentHostLayout layout) =>
    File(_joinPath(layout.rootDirectory, 'mobile-pairing.v1.json'));

List<String> _fixedArgs(AgentHostLayout layout) => <String>[
  '--profile',
  'sdk',
  '--patch',
  layout.defaultPatchFile,
];

Future<AgentHostException?> _expectHostError(
  Future<Object?> Function() action,
) async {
  try {
    await action();
  } on AgentHostException catch (error) {
    return error;
  }
  return null;
}

Future<void> _writePatchFile(AgentHostLayout layout, String content) async {
  final file = File(layout.defaultPatchFile);
  await file.parent.create(recursive: true);
  await file.writeAsString(content);
}

String _token(String unit) => List<String>.filled(64, unit).join();

void main() {
  tearDownAll(() async {
    final dir = _tlsDir;
    if (dir != null) {
      try {
        if (dir.existsSync()) await dir.delete(recursive: true);
      } catch (_) {
        // 临时 TLS 目录清理失败不影响结果。
      }
    }
  });

  tearDown(() async {
    for (final companion in _companions) {
      await companion.close();
    }
    _companions.clear();
    for (final dir in _tempDirs) {
      try {
        if (dir.existsSync()) await dir.delete(recursive: true);
      } catch (_) {
        // 临时目录清理失败不影响结果。
      }
    }
    _tempDirs.clear();
  });

  group('executablePath', () {
    test('生成稳定绝对虚拟路径并拒绝非安全版本号', () {
      expect(
        MobileBridgeClient.executablePath('0.3.0-rc.2'),
        '/legado-mobile/0.3.0-rc.2/dsh',
      );
      expect(
        MobileBridgeClient.executablePath('0.4.0'),
        '/legado-mobile/0.4.0/dsh',
      );
      expect(
        MobileBridgeClient.executablePath('0.0.0-interop'),
        '/legado-mobile/0.0.0-interop/dsh',
      );
      expect(
        MobileBridgeClient.executablePath('0.3.0-rc.2'),
        MobileBridgeClient.executablePath('0.3.0-rc.2'),
      );
      final tooLong = List<String>.filled(65, '0').join();
      for (final bad in <String>[
        '',
        ' ',
        '..',
        '../0.3.0',
        '0.3.0/../x',
        '0.3.0/0.4.0',
        '0.3.0 rc',
        '0.3.0\n',
        '/0.3.0',
        '0.3.0.',
        '.0.3.0',
        '-0.3.0',
        r'0.3.0\x',
        '0.3.0+meta',
        tooLong,
      ]) {
        String error() => MobileBridgeClient.executablePath(bad);
        expect(
          error,
          throwsA(
            isA<AgentHostException>().having(
              (e) => e.code,
              'code',
              AgentHostErrorCode.invalidArgument,
            ),
          ),
          reason: 'bad version: $bad',
        );
      }
    });
  });

  group('pairing code 校验', () {
    test('格式不合法时直接拒绝且不连接、不写配对文件', () async {
      final layout = await _newLayout();
      final client = MobileBridgeClient(layout: layout, port: 1);
      final pin = _pin ?? _token('a');
      final token = _token('b');
      final badCodes = <String>[
        '',
        'LD1.$pin',
        'LD1.$pin.$token.extra',
        'LD2.$pin.$token',
        'LD1.${pin.toUpperCase()}.$token',
        'LD1.$pin.${token.toUpperCase()}',
        'LD1.${pin.substring(1)}.$token',
        'LD1.$pin.${token.substring(1)}',
        ' LD1.$pin.$token',
        'LD1.$pin.$token\n',
      ];
      for (final code in badCodes) {
        final error = await _expectHostError(() => client.pair(code));
        expect(error, isNotNull, reason: code);
        expect(error!.code, AgentHostErrorCode.invalidArgument, reason: code);
        expect(error.message, isNot(contains(token)));
      }
      expect(_pairingFile(layout).existsSync(), isFalse);
      expect(await client.isPaired(), isFalse);
    });
  });

  group('launch 启动参数与白名单', () {
    test('拒绝非虚拟路径、非固定 argv、非法环境变量，未配对时不连网', () async {
      final layout = await _newLayout();
      final client = MobileBridgeClient(layout: layout, port: 1);
      final version = MobileBridgeClient.executablePath('0.3.0-rc.2');
      final args = _fixedArgs(layout);

      for (final path in <String>[
        '/usr/bin/dsh',
        r'C:\legado\dsh.exe',
        '/legado-mobile/0.3.0/dsh/../evil/dsh',
        '/legado-mobile/0.3.0/dsh ',
        '/legado-mobile/0.3.0/sub/dsh',
        '/legado-mobile//dsh',
        'legado-mobile/0.3.0/dsh',
      ]) {
        final error = await _expectHostError(
          () => client.launch(executablePath: path, arguments: args),
        );
        expect(error?.code, AgentHostErrorCode.invalidConfig, reason: path);
        expect(error?.message, isNot(contains('/usr/bin')));
      }

      final badArgs = <List<String>>[
        <String>[],
        <String>['--profile', 'sdk'],
        <String>['--profile', 'sdk', '--patch'],
        <String>['--profile', 'prod', '--patch', layout.defaultPatchFile],
        <String>[
          '--profile',
          'sdk',
          '--patch',
          '${layout.defaultPatchFile}.bak',
        ],
        <String>['--profile', 'sdk', '--patch', '/tmp/other.yaml'],
        <String>['--profile', 'sdk', '--patch', ''],
        <String>['--profile', 'sdk', '--patch', layout.defaultPatchFile, '--x'],
        <String>[
          '--profile',
          'sdk',
          '--patch',
          layout.defaultPatchFile,
          layout.defaultPatchFile,
        ],
      ];
      for (final candidate in badArgs) {
        final error = await _expectHostError(
          () => client.launch(executablePath: version, arguments: candidate),
        );
        expect(
          error?.code,
          AgentHostErrorCode.invalidConfig,
          reason: candidate.join('|'),
        );
        expect(error?.message, isNot(contains('/tmp/other.yaml')));
      }

      final customCredentialError = await _expectHostError(
        () => client.launch(
          executablePath: version,
          arguments: args,
          environment: <String, String>{'CUSTOM_API_KEY': 'secret-value'},
        ),
      );
      expect(
        customCredentialError?.code,
        AgentHostErrorCode.credentialsInvalid,
      );
      expect(customCredentialError?.message, contains('自定义凭据'));
      expect(customCredentialError?.message, isNot(contains('secret-value')));

      final badEnvValue = await _expectHostError(
        () => client.launch(
          executablePath: version,
          arguments: args,
          environment: <String, String>{'DEEPSEEK_API_KEY': 'line1\nline2'},
        ),
      );
      expect(badEnvValue?.code, AgentHostErrorCode.invalidConfig);

      final notPaired = await _expectHostError(
        () => client.launch(
          executablePath: version,
          arguments: args,
          environment: <String, String>{'DEEPSEEK_API_KEY': 'sk-test'},
        ),
      );
      expect(notPaired?.code, AgentHostErrorCode.credentialsInvalid);
      expect(notPaired?.message, contains('尚未'));
    });
  });

  group('配对、请求与协议（真实回环 TLS + 自签证书 pin）', () {
    setUpAll(() async {
      await _ensureCertificate();
    });

    test('pair 经 status 验证后原子写入配对文件，request 固定字段不可覆盖', () async {
      final layout = await _newLayout();
      final companion = await _startCompanion();
      final token = _token('a');
      final pairingCode = 'LD1.${companion.pin}.$token';
      companion.onRequest = (ch, request) async {
        if (request['op'] == 'rollback') {
          ch.send(
            '{"ok":true,"arch":"x64","current":"0.2.0","previous":null}\n',
          );
        } else if (request['op'] == 'stage') {
          ch.send(
            '{"ok":true,"arch":"x64","current":"0.3.0","previous":null,'
            '"staged":"0.4.0"}\n',
          );
        } else {
          ch.send(
            '{"ok":true,"arch":"x64","current":"0.3.0","previous":null}\n',
          );
        }
        await ch.close();
      };
      final client = MobileBridgeClient(layout: layout, port: companion.port);

      // 未配对：isPaired 为 false 且完全不发起连接。
      expect(await client.isPaired(), isFalse);
      expect(companion.channels, isEmpty);

      final unpairedRequest = await _expectHostError(
        () => client.request('status'),
      );
      expect(unpairedRequest?.code, AgentHostErrorCode.credentialsInvalid);
      expect(unpairedRequest?.message, contains('尚未'));
      expect(companion.channels, isEmpty);

      await client.pair(pairingCode);
      expect(companion.requests, hasLength(1));
      final pairRequest = companion.requests.single;
      expect(pairRequest['v'], 1);
      expect(pairRequest['op'], 'status');
      expect(pairRequest['token'], token);
      expect(pairRequest.keys.toSet(), <String>{'v', 'token', 'op'});

      final file = _pairingFile(layout);
      expect(file.existsSync(), isTrue);
      final raw = file.readAsStringSync();
      expect(raw, isNot(contains(pairingCode)));
      expect(jsonDecode(raw), <String, dynamic>{
        'schemaVersion': 1,
        'pin': companion.pin,
        'token': token,
      });
      expect(File('${file.path}.tmp').existsSync(), isFalse);
      expect(File('${file.path}.bak').existsSync(), isFalse);
      // 配对文件独立，不写入模型凭据或主机配置。
      expect(File(layout.modelCredentialsFile).existsSync(), isFalse);
      expect(File(layout.configFile).existsSync(), isFalse);

      // isPaired 只反映本地保存的配对记录，不发起连接或向伴侣验证。
      expect(await client.isPaired(), isTrue);
      expect(companion.requests, hasLength(1));

      // request 返回原始 map；fields 中的 v/token/op 无法覆盖固定字段。
      final response = await client.request(
        'status',
        fields: <String, dynamic>{
          'token': 'evil',
          'v': 9,
          'op': 'launch',
          'extra': 7,
        },
      );
      expect(response['ok'], isTrue);
      expect(response['arch'], 'x64');
      expect(response['current'], '0.3.0');
      final sent = companion.requests.last;
      expect(sent['token'], token);
      expect(sent['v'], 1);
      expect(sent['op'], 'status');
      expect(sent['extra'], 7);
      expect(sent.keys.toSet(), <String>{'v', 'token', 'op', 'extra'});

      // 允许的操作集合与 launch 保持分离。
      final stage = await client.request(
        'stage',
        fields: <String, dynamic>{
          'release': <String, dynamic>{'x': 1},
        },
      );
      expect(stage['staged'], '0.4.0');
      expect(companion.requests.last['op'], 'stage');
      final rolled = await client.request('rollback');
      expect(rolled['current'], '0.2.0');
      expect(companion.requests.last['op'], 'rollback');

      final requestCount = companion.requests.length;
      for (final op in <String>['launch', 'delete', '', 'STATUS', ' status']) {
        final error = await _expectHostError(() => client.request(op));
        expect(error?.code, AgentHostErrorCode.invalidArgument, reason: op);
      }
      final badFields = await _expectHostError(
        () => client.request(
          'status',
          fields: <String, dynamic>{'bad': Object()},
        ),
      );
      expect(badFields?.code, AgentHostErrorCode.invalidArgument);
      final oversized = await _expectHostError(
        () => client.request(
          'status',
          fields: <String, dynamic>{
            'blob': List<String>.filled(66 * 1024, 'x').join(),
          },
        ),
      );
      expect(oversized?.code, AgentHostErrorCode.invalidArgument);
      expect(companion.requests, hasLength(requestCount));

      await client.unpair();
      expect(file.existsSync(), isFalse);
      expect(await client.isPaired(), isFalse);
      expect(companion.requests, hasLength(requestCount));
      await client.unpair();
      expect(file.existsSync(), isFalse);
    }, skip: _tlsSkip);

    test('配对失败（ok:false、pin 不匹配、连接失败）保留旧配对且不回显服务端错误', () async {
      final layout = await _newLayout();
      final companion = await _startCompanion();
      final oldToken = _token('1');
      final newToken = _token('2');
      companion.onRequest = (ch, request) async {
        if (request['token'] == oldToken) {
          ch.send(
            '{"ok":true,"arch":"x64","current":"0.3.0","previous":null}\n',
          );
        } else {
          ch.send(
            '{"ok":false,"error":"unauthorized /secret/path token=$newToken"}\n',
          );
        }
        await ch.close();
      };
      final client = MobileBridgeClient(layout: layout, port: companion.port);
      await client.pair('LD1.${companion.pin}.$oldToken');
      final file = _pairingFile(layout);
      final before = file.readAsStringSync();

      final rejected = await _expectHostError(
        () => client.pair('LD1.${companion.pin}.$newToken'),
      );
      expect(rejected, isNotNull);
      expect(rejected!.code, AgentHostErrorCode.rpcError);
      expect(rejected.message, contains('配对'));
      expect(rejected.message, isNot(contains('unauthorized')));
      expect(rejected.message, isNot(contains('/secret')));
      expect(rejected.message, isNot(contains(oldToken)));
      expect(rejected.message, isNot(contains(newToken)));
      expect(file.readAsStringSync(), before);
      expect(await client.isPaired(), isTrue);

      // pin 不匹配：TLS 阶段即拒绝，不写出令牌，也不改动旧配对。
      final wrongPin = List<String>.filled(64, '0').join();
      expect(wrongPin, isNot(companion.pin));
      final requestsBefore = companion.requests.length;
      final badPin = await _expectHostError(
        () => client.pair('LD1.$wrongPin.$newToken'),
      );
      expect(badPin?.code, AgentHostErrorCode.credentialsInvalid);
      expect(badPin?.message, isNot(contains(newToken)));
      expect(badPin?.message, isNot(contains(wrongPin)));
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(companion.requests, hasLength(requestsBefore));
      expect(file.readAsStringSync(), before);

      // 连接失败（端口未监听）：保留旧配对。
      final closedCompanion = await _startCompanion();
      final closedPort = closedCompanion.port;
      await closedCompanion.close();
      final offlineClient = MobileBridgeClient(
        layout: layout,
        port: closedPort,
      );
      final offline = await _expectHostError(
        () => offlineClient.pair('LD1.${companion.pin}.$newToken'),
      );
      expect(offline?.code, AgentHostErrorCode.credentialsInvalid);
      expect(offline?.message, isNot(contains(newToken)));
      expect(file.readAsStringSync(), before);
      // isPaired 只反映本地保存的配对记录：伴侣离线时旧记录仍在。
      expect(await offlineClient.isPaired(), isTrue);
    }, skip: _tlsSkip);

    test('存储的 pin 与证书不匹配时不写令牌；损坏的配对记录被删除且不当作凭证', () async {
      final layout = await _newLayout();
      final companion = await _startCompanion();
      final token = _token('c');
      companion.onRequest = (ch, request) async {
        ch.send('{"ok":true,"arch":"x64","current":"0.3.0","previous":null}\n');
        await ch.close();
      };
      final file = _pairingFile(layout);
      await file.writeAsString(
        jsonEncode(<String, dynamic>{
          'schemaVersion': 1,
          'pin': List<String>.filled(64, '0').join(),
          'token': token,
        }),
      );
      final client = MobileBridgeClient(layout: layout, port: companion.port);
      // 本地记录格式有效即视为已配对，但 isPaired 不联网，也不放宽真实鉴权。
      expect(await client.isPaired(), isTrue);
      expect(companion.channels, isEmpty);
      expect(companion.requests, isEmpty);
      final error = await _expectHostError(() => client.request('status'));
      expect(error?.code, AgentHostErrorCode.credentialsInvalid);
      expect(error?.message, isNot(contains(token)));
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(companion.requests, isEmpty);

      await file.writeAsString('{not-json');
      expect(await client.isPaired(), isFalse);
      expect(file.existsSync(), isFalse);
      final corrupted = await _expectHostError(() => client.request('status'));
      expect(corrupted?.code, AgentHostErrorCode.credentialsInvalid);
      expect(corrupted?.message, contains('尚未'));
      expect(companion.channels, isEmpty);

      // 结构不完整或字段非法的记录同样被删除，绝不向伴侣发送。
      await file.writeAsString(
        jsonEncode(<String, dynamic>{
          'schemaVersion': 1,
          'pin': 'not-a-hex-pin',
          'token': token,
        }),
      );
      expect(await client.isPaired(), isFalse);
      expect(file.existsSync(), isFalse);
      final malformed = await _expectHostError(() => client.request('status'));
      expect(malformed?.code, AgentHostErrorCode.credentialsInvalid);
      expect(malformed?.message, contains('尚未'));
      expect(malformed?.message, isNot(contains(token)));
      expect(companion.channels, isEmpty);
      expect(companion.requests, isEmpty);
    }, skip: _tlsSkip);

    test('配对文件暂时无法读取时保留原文件且不发起请求；可完整读取的非法内容才清理', () async {
      final layout = await _newLayout();
      final companion = await _startCompanion();
      companion.onRequest = (ch, request) async {
        ch.send(
          '{"ok":true,"arch":"x64","current":"0.3.0",'
          '"previous":null}\n',
        );
        await ch.close();
      };
      final client = MobileBridgeClient(layout: layout, port: companion.port);
      final file = _pairingFile(layout);

      // 用同名目录模拟配对路径暂时不可读/读取失败：这不是损坏证据，
      // 目录及其中数据必须保留，且不能连接伴侣或发送任何内容。
      final blocked = Directory(file.path)..createSync(recursive: true);
      final sentinel = File('${blocked.path}/sentinel.txt')
        ..writeAsStringSync('keep');
      expect(await client.isPaired(), isFalse);
      expect(blocked.existsSync(), isTrue);
      expect(sentinel.readAsStringSync(), 'keep');
      final unreadable = await _expectHostError(() => client.request('status'));
      expect(unreadable?.code, AgentHostErrorCode.credentialsInvalid);
      expect(unreadable?.message, contains('尚未'));
      expect(unreadable?.message, isNot(contains(file.path)));
      expect(blocked.existsSync(), isTrue);
      expect(sentinel.readAsStringSync(), 'keep');
      expect(companion.channels, isEmpty);
      expect(companion.requests, isEmpty);
      blocked.deleteSync(recursive: true);

      // 内容已完整读取但编码不是合法 UTF-8/JSON：属于损坏，确认后清理。
      file.writeAsBytesSync(<int>[0xff, 0xfe, 0x00, 0x7b]);
      expect(await client.isPaired(), isFalse);
      expect(file.existsSync(), isFalse);
      final corrupted = await _expectHostError(() => client.request('status'));
      expect(corrupted?.code, AgentHostErrorCode.credentialsInvalid);
      expect(companion.channels, isEmpty);
      expect(companion.requests, isEmpty);

      // 之后正常配对不受影响，配对文件完整保留。
      final token = _token('b');
      await client.pair('LD1.${companion.pin}.$token');
      expect(await client.isPaired(), isTrue);
      expect(file.existsSync(), isTrue);
      final restored = await client.request('status');
      expect(restored['ok'], isTrue);
      expect(await client.isPaired(), isTrue);
    }, skip: _tlsSkip);

    test('request 对失败响应与协议异常只报安全中文，不泄漏服务端原文', () async {
      final layout = await _newLayout();
      final companion = await _startCompanion();
      final token = _token('d');
      final client = MobileBridgeClient(layout: layout, port: companion.port);
      companion.onRequest = (ch, request) async {
        ch.send('{"ok":true,"arch":"x64","current":"0.3.0","previous":null}\n');
        await ch.close();
      };
      await client.pair('LD1.${companion.pin}.$token');
      final requestsBefore = companion.requests.length;

      final serverError = await _expectHostError(() {
        companion.onRequest = (ch, request) async {
          ch.send(
            '{"ok":false,"error":"stage_failed: /home/user/.secret/dsh '
            'token=$token key=abc"}\n',
          );
          await ch.close();
        };
        return client.request('stage');
      });
      expect(serverError?.code, AgentHostErrorCode.rpcError);
      expect(serverError?.message, contains('本机伴侣'));
      for (final leak in <String>[
        'stage_failed',
        '/home/user',
        'secret',
        token,
        'key=abc',
        'error',
      ]) {
        expect(serverError?.message, isNot(contains(leak)), reason: leak);
      }

      final malformedResponses = <String, String>{
        'extra-line': '{"ok":true,"arch":"x64"}\n{"ok":true,"arch":"x64"}\n',
        'extra-garbage': '{"ok":true,"arch":"x64"}\nnot json\n',
        'invalid-json': '{"ok":true,"arch":\n',
        'non-bool-ok': '{"ok":"yes"}\n',
        'not-object': '[1,2,3]\n',
        'empty-line': '\n',
      };
      for (final entry in malformedResponses.entries) {
        final error = await _expectHostError(() {
          companion.onRequest = (ch, request) async {
            ch.send(entry.value);
            await ch.close();
          };
          return client.request('status');
        });
        expect(
          error?.code,
          AgentHostErrorCode.protocolError,
          reason: entry.key,
        );
        expect(error?.message, contains('本机伴侣'), reason: entry.key);
        expect(error?.message, isNot(contains('arch')), reason: entry.key);
      }

      final closedEarly = await _expectHostError(() {
        companion.onRequest = (ch, request) async {
          ch.send('{"ok":true,"arch":"x64"}');
          await ch.close();
        };
        return client.request('status');
      });
      expect(closedEarly?.code, AgentHostErrorCode.protocolError);

      final oversized = await _expectHostError(() {
        companion.onRequest = (ch, request) async {
          ch.send(
            '{"ok":true,"pad":"${List<String>.filled(64 * 1024, 'x').join()}',
          );
          await ch.close();
        };
        return client.request('status');
      });
      expect(oversized?.code, AgentHostErrorCode.protocolError);
      expect(oversized?.message, contains('本机伴侣'));

      // 失败尝试之后旧配对仍可用。
      companion.onRequest = (ch, request) async {
        ch.send('{"ok":true,"arch":"x64","current":"0.3.0","previous":null}\n');
        await ch.close();
      };
      final ok = await client.request('status');
      expect(ok['ok'], isTrue);
      expect(companion.requests.length, greaterThan(requestsBefore));
    }, skip: _tlsSkip);

    test('未配对时 request 不发起连接', () async {
      final layout = await _newLayout();
      final companion = await _startCompanion();
      final client = MobileBridgeClient(layout: layout, port: companion.port);
      final error = await _expectHostError(() => client.request('status'));
      expect(error?.code, AgentHostErrorCode.credentialsInvalid);
      expect(companion.channels, isEmpty);
    }, skip: _tlsSkip);

    test('request 失败仍保留配对且响应后多余数据立即断开', () async {
      final layout = await _newLayout();
      final companion = await _startCompanion();
      final client = MobileBridgeClient(layout: layout, port: companion.port);
      companion.onRequest = (ch, request) async {
        ch.send('{"ok":false,"error":"unauthorized"}\n');
        await ch.close();
      };
      // 直接写入配对文件（模拟此前已配对），令牌错误时 request 失败但文件保留。
      await _pairingFile(layout).writeAsString(
        jsonEncode(<String, dynamic>{
          'schemaVersion': 1,
          'pin': companion.pin,
          'token': _token('f'),
        }),
      );
      final error = await _expectHostError(() => client.request('status'));
      expect(error?.code, AgentHostErrorCode.rpcError);
      expect(error?.message, isNot(contains('unauthorized')));
      expect(_pairingFile(layout).existsSync(), isTrue);
      // 令牌被伴侣拒绝时本地记录仍保留，供用户离线或在线解除配对。
      expect(await client.isPaired(), isTrue);
    }, skip: _tlsSkip);

    test('离线时可解除本地配对；旧令牌失效仍能清除本地且真实请求照常鉴权', () async {
      final layout = await _newLayout();
      final companion = await _startCompanion();
      final oldToken = _token('7');
      final newToken = _token('8');
      companion.onRequest = (ch, request) async {
        if (request['op'] == 'status' && request['token'] == oldToken) {
          ch.send(
            '{"ok":true,"arch":"x64","current":"0.3.0",'
            '"previous":null}\n',
          );
        } else {
          ch.send('{"ok":false,"error":"unauthorized /secret/path"}\n');
        }
        await ch.close();
      };
      final client = MobileBridgeClient(layout: layout, port: companion.port);
      final file = _pairingFile(layout);
      await client.pair('LD1.${companion.pin}.$oldToken');
      expect(await client.isPaired(), isTrue);
      final requestsWhileOnline = companion.requests.length;
      final channelsWhileOnline = companion.channels.length;

      // 伴侣停止后：isPaired 仍为 true、不发起任何连接，unpair 可清除本地记录。
      await companion.close();
      expect(await client.isPaired(), isTrue);
      expect(companion.requests, hasLength(requestsWhileOnline));
      expect(companion.channels, hasLength(channelsWhileOnline));
      // 离线时真实请求仍尝试连接并失败，不会因本地记录而放宽。
      final offlineRequest = await _expectHostError(
        () => client.request('status'),
      );
      expect(offlineRequest?.code, AgentHostErrorCode.credentialsInvalid);
      expect(offlineRequest?.message, isNot(contains(oldToken)));
      await client.unpair();
      expect(file.existsSync(), isFalse);
      expect(await client.isPaired(), isFalse);
      await client.unpair();
      expect(file.existsSync(), isFalse);

      // 重新配对后伴侣轮换令牌：旧码失效，isPaired 只表示本地有记录，
      // status/launch 等真实请求仍被伴侣鉴权拒绝，之后仍可清除本地配对。
      final rotated = await _startCompanion();
      rotated.onRequest = (ch, request) async {
        if (request['op'] == 'status' && request['token'] == oldToken) {
          ch.send(
            '{"ok":true,"arch":"x64","current":"0.3.0",'
            '"previous":null}\n',
          );
        } else {
          ch.send('{"ok":false,"error":"unauthorized token=$newToken"}\n');
        }
        await ch.close();
      };
      final rotatedClient = MobileBridgeClient(
        layout: layout,
        port: rotated.port,
      );
      await rotatedClient.pair('LD1.${rotated.pin}.$oldToken');
      expect(await rotatedClient.isPaired(), isTrue);
      final requestsBefore = rotated.requests.length;

      // 模拟伙伴端轮换了令牌：旧令牌的 status/launch 均被拒绝。
      rotated.onRequest = (ch, request) async {
        ch.send(
          '{"ok":false,"error":"unauthorized /secret/path token=$newToken"}\n',
        );
        await ch.close();
      };
      final rejectedStatus = await _expectHostError(
        () => rotatedClient.request('status'),
      );
      expect(rejectedStatus?.code, AgentHostErrorCode.rpcError);
      expect(rejectedStatus?.message, isNot(contains('unauthorized')));
      expect(rejectedStatus?.message, isNot(contains('/secret')));
      expect(rejectedStatus?.message, isNot(contains(oldToken)));
      expect(rejectedStatus?.message, isNot(contains(newToken)));
      expect(rotated.requests, hasLength(requestsBefore + 1));
      expect(rotated.requests.last['token'], oldToken);

      await _writePatchFile(layout, 'version: 1\n');
      final rejectedLaunch = await _expectHostError(
        () => rotatedClient.launch(
          executablePath: MobileBridgeClient.executablePath('0.3.0'),
          arguments: _fixedArgs(layout),
          environment: <String, String>{'DEEPSEEK_API_KEY': 'sk-test'},
        ),
      );
      expect(rejectedLaunch?.code, AgentHostErrorCode.rpcError);
      expect(rejectedLaunch?.message, contains('Agent 运行时'));
      expect(rejectedLaunch?.message, isNot(contains(newToken)));
      expect(rotated.requests.last['op'], 'launch');
      expect(rotated.requests.last['token'], oldToken);

      // 旧码已失效，但本地配对仍可清除。
      expect(await rotatedClient.isPaired(), isTrue);
      expect(file.existsSync(), isTrue);
      await rotatedClient.unpair();
      expect(file.existsSync(), isFalse);
      expect(await rotatedClient.isPaired(), isFalse);
      final afterUnpairRequests = rotated.requests.length;
      final afterUnpair = await _expectHostError(
        () => rotatedClient.request('status'),
      );
      expect(afterUnpair?.code, AgentHostErrorCode.credentialsInvalid);
      expect(afterUnpair?.message, contains('尚未'));
      expect(rotated.requests, hasLength(afterUnpairRequests));
    }, skip: _tlsSkip);
  });

  group('launch 全链路（sdio 透传）', () {
    setUpAll(() async {
      await _ensureCertificate();
    });

    test('同包 {ok:true}+首帧不丢帧、半包帧正确拼接、写行透传与安全环境', () async {
      final layout = await _newLayout();
      final companion = await _startCompanion();
      final token = _token('9');
      final client = MobileBridgeClient(layout: layout, port: companion.port);
      companion.onRequest = (ch, request) async {
        ch.send(
          '{"ok":true,"arch":"x64","current":"0.3.0-rc.2",'
          '"previous":null}\n',
        );
        await ch.close();
      };
      await client.pair('LD1.${companion.pin}.$token');
      final patchYaml =
          'version: 1\npatch:\n  - target: "mcp"\n    value: "a\\tb"\n';
      await _writePatchFile(layout, patchYaml);

      final serverSawLines = <String>[];
      companion.onRequest = (ch, request) async {
        if (request['op'] != 'launch') {
          ch.send('{"ok":false,"error":"unknown_op"}\n');
          await ch.close();
          return;
        }
        // 同一次写入：{ok:true} 首行 + 完整第一帧 + 第二帧前半。
        ch.send(
          '{"ok":true}\n'
          '{"jsonrpc":"2.0","id":1,"result":{"serverInfo":{"name":"stub"}}}\n'
          '{"jsonrpc":"2.0","method":"note"',
        );
        await Future<void>.delayed(const Duration(milliseconds: 30));
        ch.send(',"params":{"text":"中文"}}\n');
        final line = await ch.nextLine();
        serverSawLines.add(line);
        // 第三帧再按半包发送。
        ch.send('{"jsonrpc":"2.0","method":"half"');
        await Future<void>.delayed(const Duration(milliseconds: 20));
        ch.send('}\n');
        await ch.close();
      };

      final process = await client.launch(
        executablePath: MobileBridgeClient.executablePath('0.3.0-rc.2'),
        arguments: _fixedArgs(layout),
        workingDirectory: r'C:\Users\someone\private-project',
        environment: <String, String>{
          'DEEPSEEK_API_KEY': 'sk-test',
          'DEEPSEEK_BASE_URL': 'https://api.example.test/v1',
          'HTTP_PROXY': 'http://127.0.0.1:7890',
          'HTTPS_PROXY': 'http://127.0.0.1:7890',
          'PATH': r'C:\Windows\system32',
          'HOME': '/home/secret',
          'DSH_HOME': '/home/secret/.dsh',
          'DSH_TELEMETRY_MODE': 'ENABLED',
          'CUSTOM_TOKEN': 'should-not-forward',
        },
        spawnViaShell: true,
      );
      expect(process.pid, 0);
      expect(process.spawnViaShell, isFalse);

      final linesFuture = process.stdoutFrames.map((f) => f.line).toList();
      expect(await process.stderr.toList(), isEmpty);
      process.writeLine(
        '{"jsonrpc":"2.0","id":2,"method":"initialize",'
        '"params":{"cwd":"/wrong"}}',
      );
      final lines = await linesFuture;
      expect(lines, <String>[
        '{"jsonrpc":"2.0","id":1,"result":{"serverInfo":{"name":"stub"}}}',
        '{"jsonrpc":"2.0","method":"note","params":{"text":"中文"}}',
        '{"jsonrpc":"2.0","method":"half"}',
      ]);
      expect(await process.exitCode, 0);
      expect(serverSawLines, <String>[
        '{"jsonrpc":"2.0","id":2,"method":"initialize",'
            '"params":{"cwd":"/wrong"}}',
      ]);

      expect(companion.requests, hasLength(2));
      final launchRequest = companion.requests.last;
      expect(launchRequest['v'], 1);
      expect(launchRequest['token'], token);
      expect(launchRequest['op'], 'launch');
      expect(launchRequest['version'], '0.3.0-rc.2');
      expect(launchRequest['patch'], patchYaml);
      expect(launchRequest['env'], <String, dynamic>{
        'DEEPSEEK_API_KEY': 'sk-test',
        'DEEPSEEK_BASE_URL': 'https://api.example.test/v1',
        'HTTP_PROXY': 'http://127.0.0.1:7890',
        'HTTPS_PROXY': 'http://127.0.0.1:7890',
      });
      expect(launchRequest.containsKey('cwd'), isFalse);
      expect(launchRequest.containsKey('workingDirectory'), isFalse);
      expect(launchRequest.keys.toSet(), <String>{
        'v',
        'token',
        'op',
        'version',
        'patch',
        'env',
      });
    }, skip: _tlsSkip);

    test('launch 拒绝时返回安全中文错误，不泄漏服务端原文', () async {
      final layout = await _newLayout();
      final companion = await _startCompanion();
      final token = _token('8');
      final client = MobileBridgeClient(layout: layout, port: companion.port);
      companion.onRequest = (ch, request) async {
        ch.send('{"ok":true,"arch":"x64","current":"0.3.0","previous":null}\n');
        await ch.close();
      };
      await client.pair('LD1.${companion.pin}.$token');
      await _writePatchFile(layout, 'version: 1\n');
      companion.onRequest = (ch, request) async {
        ch.send(
          '{"ok":false,"error":"launch_failed: /home/secret/.dsh missing '
          'token=$token"}\n',
        );
        await ch.close();
      };
      final error = await _expectHostError(
        () => client.launch(
          executablePath: MobileBridgeClient.executablePath('0.3.0-rc.2'),
          arguments: _fixedArgs(layout),
          environment: <String, String>{'DEEPSEEK_API_KEY': 'sk-test'},
        ),
      );
      expect(error?.code, AgentHostErrorCode.rpcError);
      expect(error?.message, contains('本机伴侣'));
      expect(error?.message, isNot(contains('launch_failed')));
      expect(error?.message, isNot(contains('/home/secret')));
      expect(error?.message, isNot(contains(token)));
    }, skip: _tlsSkip);

    test('补丁文件缺失或非 UTF-8 时明确失败', () async {
      final layout = await _newLayout();
      final companion = await _startCompanion();
      final token = _token('7');
      final client = MobileBridgeClient(layout: layout, port: companion.port);
      companion.onRequest = (ch, request) async {
        ch.send('{"ok":true,"arch":"x64","current":"0.3.0","previous":null}\n');
        await ch.close();
      };
      await client.pair('LD1.${companion.pin}.$token');
      final requestsAfterPair = companion.requests.length;

      final missing = await _expectHostError(
        () => client.launch(
          executablePath: MobileBridgeClient.executablePath('0.3.0'),
          arguments: _fixedArgs(layout),
          environment: <String, String>{'DEEPSEEK_API_KEY': 'sk-test'},
        ),
      );
      expect(missing?.code, AgentHostErrorCode.invalidConfig);
      expect(companion.requests, hasLength(requestsAfterPair));

      final patchFile = File(layout.defaultPatchFile);
      await patchFile.parent.create(recursive: true);
      await patchFile.writeAsBytes(<int>[0xC3, 0x28, 0xFF]);
      final invalidUtf8 = await _expectHostError(
        () => client.launch(
          executablePath: MobileBridgeClient.executablePath('0.3.0'),
          arguments: _fixedArgs(layout),
          environment: <String, String>{'DEEPSEEK_API_KEY': 'sk-test'},
        ),
      );
      expect(invalidUtf8?.code, AgentHostErrorCode.invalidConfig);
      expect(companion.requests, hasLength(requestsAfterPair));

      await patchFile.writeAsBytes(List<int>.filled(48 * 1024 + 1, 0x61));
      final tooLarge = await _expectHostError(
        () => client.launch(
          executablePath: MobileBridgeClient.executablePath('0.3.0'),
          arguments: _fixedArgs(layout),
          environment: <String, String>{'DEEPSEEK_API_KEY': 'sk-test'},
        ),
      );
      expect(tooLarge?.code, AgentHostErrorCode.invalidConfig);
      expect(companion.requests, hasLength(requestsAfterPair));
    }, skip: _tlsSkip);

    test('仅 DSH_HOME/PATH 等非凭据变量时 env 为空且可启动', () async {
      final layout = await _newLayout();
      final companion = await _startCompanion();
      final token = _token('6');
      final client = MobileBridgeClient(layout: layout, port: companion.port);
      companion.onRequest = (ch, request) async {
        if (request['op'] == 'status') {
          ch.send(
            '{"ok":true,"arch":"arm64","current":"0.3.0",'
            '"previous":null}\n',
          );
          await ch.close();
          return;
        }
        ch.send('{"ok":true}\n');
        await ch.close();
      };
      await client.pair('LD1.${companion.pin}.$token');
      await _writePatchFile(layout, 'version: 1\n');
      final process = await client.launch(
        executablePath: MobileBridgeClient.executablePath('0.3.0'),
        arguments: _fixedArgs(layout),
        environment: <String, String>{
          'DSH_HOME': '/tmp/evil-home',
          'DSH_TELEMETRY_MODE': 'ENABLED',
          'PATH': '/usr/bin',
        },
      );
      expect(await process.exitCode, 0);
      final req = companion.requests.last;
      expect(req['op'], 'launch');
      expect(req['env'], <String, dynamic>{});
      expect(req['version'], '0.3.0');
    }, skip: _tlsSkip);

    test('terminate/killTree 只关闭 socket，幂等且 exitCode 可靠完成 0', () async {
      final layout = await _newLayout();
      final companion = await _startCompanion();
      final token = _token('5');
      final client = MobileBridgeClient(layout: layout, port: companion.port);
      companion.onRequest = (ch, request) async {
        if (request['op'] == 'status') {
          ch.send(
            '{"ok":true,"arch":"x64","current":"0.3.0",'
            '"previous":null}\n',
          );
          await ch.close();
          return;
        }
        ch.send('{"ok":true}\n');
        // 保持连接打开，等待客户端断开。
        await ch.done.future;
        await ch.close();
      };
      await client.pair('LD1.${companion.pin}.$token');
      await _writePatchFile(layout, 'version: 1\n');
      final process = await client.launch(
        executablePath: MobileBridgeClient.executablePath('0.3.0'),
        arguments: _fixedArgs(layout),
        environment: <String, String>{'DEEPSEEK_API_KEY': 'sk-test'},
      );
      final framesFuture = process.stdoutFrames.toList();
      final exitFuture = process.exitCode;
      final channel = companion.channels.last;
      process.terminate();
      process.terminate();
      await process.killTree();
      expect(await exitFuture.timeout(const Duration(seconds: 5)), 0);
      expect(await framesFuture, isEmpty);
      expect(() => process.writeLine('{"jsonrpc":"2.0"}'), throwsStateError);
      await channel.done.future.timeout(const Duration(seconds: 5));
    }, skip: _tlsSkip);

    test('closeStdin 幂等，断线后 exitCode 完成且写操作被拒绝', () async {
      final layout = await _newLayout();
      final companion = await _startCompanion();
      final token = _token('4');
      final client = MobileBridgeClient(layout: layout, port: companion.port);
      companion.onRequest = (ch, request) async {
        if (request['op'] == 'status') {
          ch.send(
            '{"ok":true,"arch":"x64","current":"0.3.0",'
            '"previous":null}\n',
          );
          await ch.close();
          return;
        }
        ch.send('{"ok":true}\n');
        await ch.done.future;
        await ch.close();
      };
      await client.pair('LD1.${companion.pin}.$token');
      await _writePatchFile(layout, 'version: 1\n');
      final process = await client.launch(
        executablePath: MobileBridgeClient.executablePath('0.3.0'),
        arguments: _fixedArgs(layout),
        environment: <String, String>{'DEEPSEEK_API_KEY': 'sk-test'},
      );
      final framesFuture = process.stdoutFrames.toList();
      final exitFuture = process.exitCode;
      final closeFuture = process.closeStdin();
      // 再次关闭是幂等的。
      final secondClose = process.closeStdin();
      final channel = companion.channels.last;
      await channel.done.future.timeout(const Duration(seconds: 5));
      await channel.close();
      expect(await exitFuture.timeout(const Duration(seconds: 5)), 0);
      await closeFuture.timeout(const Duration(seconds: 5));
      await secondClose.timeout(const Duration(seconds: 5));
      expect(await framesFuture, isEmpty);
      expect(() => process.writeLine('{"jsonrpc":"2.0"}'), throwsStateError);
      expect(() => process.writeLine('a\nb'), throwsStateError);
      // 重复 terminate 幂等。
      process.terminate();
      await process.killTree();
    }, skip: _tlsSkip);
  });
}

// -----------------------------------------------------------------------------
// 测试用回环 TLS 伴侣与通道
// -----------------------------------------------------------------------------

final class _TestCompanion {
  _TestCompanion._(this._server, this.pin);

  final SecureServerSocket _server;
  final String pin;
  final List<_ServerChannel> channels = <_ServerChannel>[];
  final List<Map<String, dynamic>> requests = <Map<String, dynamic>>[];
  Future<void> Function(_ServerChannel channel, Map<String, dynamic> request)?
  onRequest;

  int get port => _server.port;

  static Future<_TestCompanion> start() async {
    final context = SecurityContext()
      ..useCertificateChain(_certPath!)
      ..usePrivateKey(_keyPath!);
    final server = await SecureServerSocket.bind(
      InternetAddress.loopbackIPv4,
      0,
      context,
    );
    final companion = _TestCompanion._(server, _pin!);
    server.listen(companion._accept, onError: (Object _) {});
    return companion;
  }

  void _accept(SecureSocket socket) {
    final channel = _ServerChannel(socket);
    channels.add(channel);
    unawaited(_handle(channel));
  }

  Future<void> _handle(_ServerChannel channel) async {
    final String line;
    try {
      line = await channel.nextLine();
    } catch (_) {
      return;
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(line);
    } catch (_) {
      channel.destroy();
      return;
    }
    if (decoded is! Map) {
      channel.destroy();
      return;
    }
    final request = <String, dynamic>{};
    for (final entry in decoded.entries) {
      request['${entry.key}'] = entry.value;
    }
    requests.add(request);
    final handler = onRequest;
    if (handler == null) {
      channel.destroy();
      return;
    }
    try {
      await handler(channel, request);
    } catch (_) {
      // 处理器面向的客户端可能已提前断开：忽略写入失败。
    }
  }

  Future<void> close() async {
    for (final channel in channels) {
      channel.destroy();
    }
    try {
      await _server.close();
    } catch (_) {
      // 已关闭。
    }
  }
}

final class _ServerChannel {
  _ServerChannel(this.socket) {
    unawaited(socket.done.catchError((Object _) {}));
    _subscription = socket.listen(
      _onData,
      onError: (Object _) => _finish(),
      onDone: _finish,
      cancelOnError: false,
    );
  }

  final SecureSocket socket;
  late final StreamSubscription<Uint8List> _subscription;
  final List<int> _line = <int>[];
  final List<String> _lines = <String>[];
  final List<Completer<String>> _waiters = <Completer<String>>[];
  final Completer<void> done = Completer<void>();
  bool _closed = false;

  Future<String> nextLine() {
    if (_lines.isNotEmpty) {
      return Future<String>.value(_lines.removeAt(0));
    }
    if (_closed) {
      return Future<String>.error(StateError('connection closed'));
    }
    final completer = Completer<String>();
    _waiters.add(completer);
    return completer.future;
  }

  void send(String text) {
    try {
      socket.add(utf8.encode(text));
    } catch (_) {
      // 对端已断开。
    }
  }

  Future<void> close() async {
    try {
      await socket.close();
    } catch (_) {
      // 已断开。
    }
  }

  void destroy() {
    try {
      socket.destroy();
    } catch (_) {
      // 已断开。
    }
    unawaited(_cancel());
  }

  Future<void> _cancel() async {
    try {
      await _subscription.cancel();
    } catch (_) {
      // 已取消。
    }
  }

  void _onData(Uint8List chunk) {
    for (final byte in chunk) {
      if (byte == 0x0A) {
        final line = utf8.decode(_line, allowMalformed: true);
        _line.clear();
        if (_waiters.isNotEmpty) {
          _waiters.removeAt(0).complete(line);
        } else {
          _lines.add(line);
        }
      } else {
        _line.add(byte);
      }
    }
  }

  void _finish() {
    if (_closed) return;
    _closed = true;
    if (!done.isCompleted) done.complete();
    while (_waiters.isNotEmpty) {
      _waiters.removeAt(0).completeError(StateError('connection closed'));
    }
  }
}
