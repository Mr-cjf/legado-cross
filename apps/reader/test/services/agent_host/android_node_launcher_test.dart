import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/agent_host/agent_host_errors.dart';
import 'package:legado_cross/services/agent_host/agent_host_layout.dart';
import 'package:legado_cross/services/agent_host/agent_process_launcher.dart';
import 'package:legado_cross/services/agent_host/android_node_launcher.dart';
import 'package:legado_cross/services/agent_host/android_sdk_profile.dart';
import 'package:legado_cross/services/agent_host/android_web_profile.dart';

const String _channelName = 'legado/embedded_node';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AndroidNodeLauncher.resolveNodePath', () {
    late Directory tempDir;
    late String nativeDir;
    late String nodePath;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync(
        'legado_android_node_launcher_test_',
      );
      final native = Directory('${tempDir.path}${Platform.pathSeparator}native')
        ..createSync();
      final nodeFile = File(
        '${native.path}${Platform.pathSeparator}liblegado_node.so',
      )..writeAsStringSync('node');
      nativeDir = _forward(native.path);
      nodePath = _forward(nodeFile.path);
    });

    tearDown(() {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {
        // Windows 上符号链接/占用可能阻止清理，忽略。
      }
    });

    test('默认通过 MethodChannel 读取并校验 nodePath', () async {
      final layout = AgentHostLayout(_forward(tempDir.path));
      final calls = <MethodCall>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(const MethodChannel(_channelName), (
        call,
      ) async {
        calls.add(call);
        return nodePath;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(
          const MethodChannel(_channelName),
          null,
        ),
      );

      final launcher = AndroidNodeLauncher(layout: layout);

      expect(launcher, isA<AgentProcessLauncher>());
      expect(await launcher.resolveNodePath(), nodePath);
      expect(calls, hasLength(1));
      expect(calls.single.method, 'nodePath');
    });

    test('通道无响应时返回中文错误且不泄漏细节', () async {
      final layout = AgentHostLayout(_forward(tempDir.path));
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(const MethodChannel(_channelName), (
        call,
      ) async {
        throw PlatformException(code: 'boom', message: '/data/secret/path');
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(
          const MethodChannel(_channelName),
          null,
        ),
      );

      final launcher = AndroidNodeLauncher(layout: layout);
      final error = await _captureError(() => launcher.resolveNodePath());

      expect(error.code, AgentHostErrorCode.runtimeUnavailable);
      expect(error.message, contains('安卓内嵌 Node 运行时'));
      expect(error.message, isNot(contains('/data/secret')));
      expect(error.message, isNot(contains('boom')));
    });

    test('路径缺失/非法/文件名不符/不存在时抛中文错误且不泄漏路径', () async {
      final layout = AgentHostLayout(_forward(tempDir.path));
      final wrongFile = File(
        '${tempDir.path}${Platform.pathSeparator}other.so',
      )..writeAsStringSync('x');
      final directoryAsNode = Directory(
        '${tempDir.path}${Platform.pathSeparator}dir${Platform.pathSeparator}liblegado_node.so',
      )..createSync(recursive: true);
      final otherNamePath = _forward(wrongFile.path);
      final dirPath = _forward(directoryAsNode.path);

      final cases = <Future<String?> Function()>[
        () async => null,
        () async => '',
        () async => '   ',
        () async => throw StateError('leak /data/secret/node'),
        () async => 'liblegado_node.so',
        () async => otherNamePath,
        () async => '${nativeDir.replaceFirst(RegExp(r'[^/]+$'), '')}missing/liblegado_node.so',
        () async => '$nativeDir/liblegado_node.so\n',
        () async => dirPath,
      ];

      for (final provider in cases) {
        final launcher = AndroidNodeLauncher(
          layout: layout,
          nodePath: provider,
        );
        final error = await _captureError(() => launcher.resolveNodePath());
        expect(error.code, AgentHostErrorCode.runtimeUnavailable);
        expect(error.message, contains('安卓内嵌 Node 运行时'));
        expect(error.message, isNot(contains(tempDir.path)));
        expect(error.message, isNot(contains('liblegado_node.so')));
        expect(error.message, isNot(contains('/data/secret')));
        expect(error.message, isNot(contains('other.so')));
        expect(error.message, isNot(contains('leak')));
      }
    });
  });

  group('AndroidNodeLauncher.launch', () {
    late Directory tempDir;
    late String root;
    late AgentHostLayout layout;
    late String nativeDir;
    late String nodePath;
    late String entryPath;
    late String compatModulePath;
    late _FakeLauncher delegate;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync(
        'legado_android_node_launch_test_',
      );
      root = _forward(tempDir.path);
      layout = AgentHostLayout(root);
      final native = Directory('${tempDir.path}${Platform.pathSeparator}native')
        ..createSync();
      final nodeFile = File(
        '${native.path}${Platform.pathSeparator}liblegado_node.so',
      )..writeAsStringSync('node');
      nativeDir = _forward(native.path);
      nodePath = _forward(nodeFile.path);
      final entry = File(
        '${layout.runtimesDirectory}/android-arm64/0.3.0/entry.mjs',
      )..createSync(recursive: true);
      entry.writeAsStringSync('// entry');
      entryPath = _forward(entry.path);
      compatModulePath =
          '${layout.patchesDirectory}/android-node-compat.cjs';
      delegate = _FakeLauncher();
    });

    tearDown(() {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {
        // 忽略清理失败。
      }
    });

    AndroidNodeLauncher buildLauncher({
      Future<String?> Function()? nodePathProvider,
      AndroidNodeCompatPreparer? prepareCompat,
    }) {
      return AndroidNodeLauncher(
        layout: layout,
        nodePath: nodePathProvider ?? () async => nodePath,
        prepareAndroidNodeCompat: prepareCompat,
        delegate: delegate,
      );
    }

    List<String> sdkArgs([String? patchPath]) => <String>[
      '--profile',
      'sdk',
      '--patch',
      patchPath ?? layout.defaultPatchFile,
    ];

    String compatPatchPath() =>
        '${layout.patchesDirectory}/$androidSdkCompatPatchFileName';

    String webCompatPatchPath() =>
        '${layout.patchesDirectory}/$androidWebCompatPatchFileName';

    List<String> webArgs({String? patchPath, bool withHost = false}) =>
        <String>[
          '--profile',
          androidWebProfile,
          '--patch',
          patchPath ?? layout.defaultPatchFile,
          if (withHost) ...<String>['--host', androidWebLoopbackHost],
          '--port',
          '0',
          '--no-open',
        ];

    Map<String, String> expectedBaseEnv() => <String, String>{
      'DSH_HOME': layout.dshHomeDirectory,
      'DSH_TELEMETRY_MODE': 'DISABLED',
      'DSH_TELEMETRY_DISABLED': '1',
      'HOME': '$root/home',
      'TMPDIR': '$root/tmp',
      'PATH': '/system/bin',
      'LD_LIBRARY_PATH': nativeDir,
      'NO_PROXY': '127.0.0.1,localhost,[::1]',
    };

    test('用 node 执行 JS 入口、转换为 sdk-minimal + Android 兼容 patch + MCP patch、不经 shell', () async {
      final launcher = buildLauncher();
      final patchPath = layout.defaultPatchFile;
      final args = sdkArgs(patchPath);

      final process = await launcher.launch(
        executablePath: entryPath,
        arguments: args,
        workingDirectory: layout.workspaceDirectory,
        environment: <String, String>{
          'DEEPSEEK_API_KEY': 'sk-test-key',
          'DEEPSEEK_BASE_URL': 'https://api.example.test',
          'HTTP_PROXY': 'http://127.0.0.1:7890',
          'HTTPS_PROXY': 'http://127.0.0.1:7891',
        },
      );

      expect(process, isA<_FakeProcess>());
      expect(delegate.calls, hasLength(1));
      final call = delegate.calls.single;
      expect(call.executablePath, nodePath);
      expect(call.arguments, <String>[
        '--expose-internals',
        '--require',
        compatModulePath,
        entryPath,
        '--profile',
        androidSdkProfile,
        '--patch',
        compatPatchPath(),
        '--patch',
        patchPath,
      ]);
      // Node 选项必须在入口脚本之前，否则不会预加载兼容模块。
      expect(
        call.arguments.indexOf('--expose-internals'),
        lessThan(call.arguments.indexOf(entryPath)),
      );
      expect(
        call.arguments.indexOf('--require'),
        lessThan(call.arguments.indexOf(entryPath)),
      );
      expect(call.arguments.where((arg) => arg == '--patch'), hasLength(2));
      expect(call.arguments.join(' '), isNot(contains('sk-test-key')));
      expect(call.arguments.join(' '), isNot(contains('X-Legado-Token')));
      expect(call.workingDirectory, layout.workspaceDirectory);
      expect(call.spawnViaShell, isFalse);
      expect(call.environment, <String, String>{
        ...expectedBaseEnv(),
        'DEEPSEEK_API_KEY': 'sk-test-key',
        'DEEPSEEK_BASE_URL': 'https://api.example.test',
        'HTTP_PROXY': 'http://127.0.0.1:7890',
        'HTTPS_PROXY': 'http://127.0.0.1:7891',
      });

      final compatPatchFile = File(compatPatchPath());
      expect(compatPatchFile.existsSync(), isTrue);
      final compatPatchContent = compatPatchFile
          .readAsStringSync()
          .replaceAll('\r\n', '\n');
      for (final id in androidSdkDisabledEntryIds) {
        expect(compatPatchContent, contains('- id: $id\n  disabled: true'));
      }
      expect(compatPatchContent, isNot(contains('- set:')));
      expect(compatPatchContent, isNot(contains('insert')));
      expect(compatPatchContent, isNot(contains('sk-test-key')));
      expect(compatPatchContent, isNot(contains('X-Legado-Token')));
      final compatModuleFile = File(compatModulePath);
      expect(compatModuleFile.existsSync(), isTrue);
      expect(
        compatModuleFile.readAsStringSync(),
        contains('node-addon-require-builtin'),
      );

      // 隔离目录已创建。
      expect(Directory(layout.dshHomeDirectory).existsSync(), isTrue);
      expect(Directory('$root/home').existsSync(), isTrue);
      expect(Directory('$root/tmp').existsSync(), isTrue);
    });

    test('丢弃无关环境变量、污染变量与无关凭证，不继承父环境', () async {
      final launcher = buildLauncher();

      await launcher.launch(
        executablePath: entryPath,
        arguments: sdkArgs(),
        workingDirectory: layout.workspaceDirectory,
        environment: <String, String>{
          'DEEPSEEK_API_KEY': 'sk-test-key',
          'DEEPSEEK_BASE_URL': 'https://api.example.test',
          'GITHUB_TOKEN': 'ghp_should_not_leak',
          'NODE_OPTIONS': '--require /tmp/evil.js',
          'LD_PRELOAD': '/tmp/evil.so',
          'LD_LIBRARY_PATH': '/tmp/evil',
          'PATH': '/usr/bin:/tmp/evil',
          'HOME': '/root',
          'TMPDIR': '/tmp',
          'DSH_HOME': '/root/.dsh',
          'DSH_TELEMETRY_MODE': 'ENABLED',
          'DSH_TELEMETRY_DISABLED': '0',
          'NO_PROXY': '*',
          'no_proxy': 'example.com',
          'UNRELATED_VAR': 'value',
        },
      );

      final env = delegate.calls.single.environment!;
      expect(env, <String, String>{
        ...expectedBaseEnv(),
        'DEEPSEEK_API_KEY': 'sk-test-key',
        'DEEPSEEK_BASE_URL': 'https://api.example.test',
      });
      expect(env.containsKey('GITHUB_TOKEN'), isFalse);
      expect(env.containsKey('NODE_OPTIONS'), isFalse);
      expect(env.containsKey('LD_PRELOAD'), isFalse);
      expect(env.containsKey('no_proxy'), isFalse);
      expect(env.containsKey('UNRELATED_VAR'), isFalse);
    });

    test('environment 为 null 时只输出基线环境', () async {
      final launcher = buildLauncher();

      await launcher.launch(
        executablePath: entryPath,
        arguments: sdkArgs(),
        workingDirectory: layout.workspaceDirectory,
      );

      expect(delegate.calls.single.environment, expectedBaseEnv());
    });

    test('固定 NO_PROXY 使本机回环直连且不受宿主 NO_PROXY/no_proxy 污染', () async {
      final launcher = buildLauncher();

      await launcher.launch(
        executablePath: entryPath,
        arguments: sdkArgs(),
        workingDirectory: layout.workspaceDirectory,
        environment: const <String, String>{
          'HTTP_PROXY': 'http://127.0.0.1:7890',
          'HTTPS_PROXY': 'http://127.0.0.1:7891',
          'NO_PROXY': '*',
          'no_proxy': 'api.example.test',
        },
      );

      final env = delegate.calls.single.environment!;
      expect(env['NO_PROXY'], '127.0.0.1,localhost,[::1]');
      expect(env.containsKey('no_proxy'), isFalse);
      final entries = env['NO_PROXY']!.split(',');
      expect(
        entries,
        containsAll(<String>['127.0.0.1', 'localhost', '[::1]']),
      );
      expect(entries, isNot(contains('*')));
      expect(entries, isNot(contains('api.example.test')));
    });

    test('接受 .js/.mjs/.cjs 入口', () async {
      final launcher = buildLauncher();
      for (final ext in <String>['js', 'mjs', 'cjs']) {
        final file = File(
          '${layout.runtimesDirectory}/android-arm64/0.3.0/entry.$ext',
        )..createSync(recursive: true);
        file.writeAsStringSync('// entry');
        await launcher.launch(
          executablePath: _forward(file.path),
          arguments: sdkArgs(),
          workingDirectory: layout.workspaceDirectory,
        );
      }
      expect(delegate.calls, hasLength(3));
      for (final call in delegate.calls) {
        expect(call.spawnViaShell, isFalse);
      }
    });

    test('拒绝非法入口路径且不调用 nodePath/委托，不泄漏路径', () async {
      var nodePathCalls = 0;
      final launcher = buildLauncher(
        nodePathProvider: () async {
          nodePathCalls++;
          return nodePath;
        },
      );
      final outside = File('${tempDir.path}${Platform.pathSeparator}outside.js')
        ..writeAsStringSync('// outside');
      final outsidePath = _forward(outside.path);
      final wrongExt = File(
        '${layout.runtimesDirectory}/android-arm64/0.3.0/entry.txt',
      )..createSync(recursive: true);
      final wrongExtPath = _forward(wrongExt.path);
      final dirEntry = Directory(
        '${layout.runtimesDirectory}/android-arm64/0.3.0/dir.mjs',
      )..createSync(recursive: true);
      final dirEntryPath = _forward(dirEntry.path);
      final traversalPath =
          '$root/runtimes/../outside.js';
      final missingPath = '${layout.runtimesDirectory}/android-arm64/0.3.0/missing.mjs';
      final controlCharPath = '$entryPath\n';

      final cases = <String>[
        '',
        'entry.mjs',
        outsidePath,
        wrongExtPath,
        dirEntryPath,
        traversalPath,
        missingPath,
        controlCharPath,
      ];

      for (final path in cases) {
        final error = await _captureError(
          () => launcher.launch(
            executablePath: path,
            arguments: sdkArgs(),
            workingDirectory: layout.workspaceDirectory,
          ),
        );
        expect(error.code, AgentHostErrorCode.invalidConfig, reason: path);
        expect(error.message, contains('内嵌 Agent 运行时入口无效'));
        expect(error.message, isNot(contains('outside.js')));
        expect(error.message, isNot(contains('entry.txt')));
        expect(error.message, isNot(contains('missing.mjs')));
        expect(error.message, isNot(contains(tempDir.path)));
      }
      expect(nodePathCalls, 0);
      expect(delegate.calls, isEmpty);
    });

    test('拒绝指向根外与根内的符号链接入口（平台支持时）', () async {
      final launcher = buildLauncher();
      final outside = File('${tempDir.path}${Platform.pathSeparator}target.js')
        ..writeAsStringSync('// outside');
      final inside = File(
        '${layout.runtimesDirectory}/android-arm64/0.3.0/inside.js',
      )..writeAsStringSync('// inside');
      final outsideLink = Link(
        '${layout.runtimesDirectory}/android-arm64/0.3.0/evil.mjs',
      );
      final insideLink = Link(
        '${layout.runtimesDirectory}/android-arm64/0.3.0/link.mjs',
      );
      var created = false;
      try {
        outsideLink.createSync(outside.path);
        insideLink.createSync(inside.path);
        created = true;
      } catch (_) {
        // Windows 无符号链接权限时跳过。
      }
      if (!created) return;

      for (final path in <String>[
        _forward(outsideLink.path),
        _forward(insideLink.path),
      ]) {
        final error = await _captureError(
          () => launcher.launch(
            executablePath: path,
            arguments: sdkArgs(),
            workingDirectory: layout.workspaceDirectory,
          ),
        );
        expect(error.code, AgentHostErrorCode.invalidConfig);
        expect(error.message, contains('内嵌 Agent 运行时入口无效'));
        expect(error.message, isNot(contains('evil.mjs')));
        expect(error.message, isNot(contains('target.js')));
      }
      expect(delegate.calls, isEmpty);
    });

    test('无标准凭据时自定义凭据变量安全拒绝且不泄漏值', () async {
      final launcher = buildLauncher();
      final error = await _captureError(
        () => launcher.launch(
          executablePath: entryPath,
          arguments: sdkArgs(),
          workingDirectory: layout.workspaceDirectory,
          environment: const <String, String>{
            'CUSTOM_API_KEY': 'sk-secret-leak-value',
          },
        ),
      );

      expect(error.code, AgentHostErrorCode.credentialsInvalid);
      expect(error.message, contains('自定义凭据变量'));
      expect(error.message, contains('DEEPSEEK_API_KEY'));
      expect(error.message, isNot(contains('sk-secret-leak-value')));
      expect(error.message, isNot(contains('CUSTOM_API_KEY')));
      expect(delegate.calls, isEmpty);
    });

    test('标准凭据存在时不因无关 TOKEN 变量拒绝，但仍不转发', () async {
      final launcher = buildLauncher();
      await launcher.launch(
        executablePath: entryPath,
        arguments: sdkArgs(),
        workingDirectory: layout.workspaceDirectory,
        environment: const <String, String>{
          'DEEPSEEK_API_KEY': 'sk-test-key',
          'SOME_TOKEN': 'should-not-be-forwarded',
        },
      );

      final env = delegate.calls.single.environment!;
      expect(env['DEEPSEEK_API_KEY'], 'sk-test-key');
      expect(env.containsKey('SOME_TOKEN'), isFalse);
    });

    test('转发环境值含控制字符时拒绝且不泄漏值', () async {
      final launcher = buildLauncher();
      for (final bad in <String>['sk-bad\nvalue', 'sk-bad\rvalue', 'sk-bad\x00value']) {
        final error = await _captureError(
          () => launcher.launch(
            executablePath: entryPath,
            arguments: sdkArgs(),
            workingDirectory: layout.workspaceDirectory,
            environment: <String, String>{'DEEPSEEK_API_KEY': bad},
          ),
        );
        expect(error.code, AgentHostErrorCode.invalidConfig);
        expect(error.message, contains('模型连接配置格式无效'));
        expect(error.message, isNot(contains('sk-bad')));
      }
      expect(delegate.calls, isEmpty);
    });

    test('nodePath 不可用时启动失败且不调用委托', () async {
      final launcher = buildLauncher(nodePathProvider: () async => null);
      final error = await _captureError(
        () => launcher.launch(
          executablePath: entryPath,
          arguments: sdkArgs(),
          workingDirectory: layout.workspaceDirectory,
        ),
      );

      expect(error.code, AgentHostErrorCode.runtimeUnavailable);
      expect(error.message, contains('安卓内嵌 Node 运行时'));
      expect(delegate.calls, isEmpty);
    });

    test('委托失败转换为中文错误且不泄漏原始路径/凭据', () async {
      delegate.errorToThrow = ProcessException(
        nodePath,
        const <String>['entry.mjs'],
        'spawn /data/secret/liblegado_node.so failed with sk-secret',
        2,
      );
      final launcher = buildLauncher();

      final error = await _captureError(
        () => launcher.launch(
          executablePath: entryPath,
          arguments: sdkArgs(),
          workingDirectory: layout.workspaceDirectory,
          environment: const <String, String>{
            'DEEPSEEK_API_KEY': 'sk-secret',
          },
        ),
      );

      expect(error.code, AgentHostErrorCode.runtimeUnavailable);
      expect(error.message, contains('启动安卓内嵌运行时失败'));
      expect(error.message, isNot(contains('/data/secret')));
      expect(error.message, isNot(contains('sk-secret')));
      expect(error.message, isNot(contains(nodePath)));
    });

    test('委托抛出的 AgentHostException 原样透传', () async {
      final original = AgentHostException(
        AgentHostErrorCode.hostBusy,
        '宿主正忙，请稍后重试',
      );
      delegate.errorToThrow = original;
      final launcher = buildLauncher();

      final error = await _captureError(
        () => launcher.launch(
          executablePath: entryPath,
          arguments: sdkArgs(),
          workingDirectory: layout.workspaceDirectory,
        ),
      );

      expect(identical(error, original), isTrue);
      expect(error.code, AgentHostErrorCode.hostBusy);
      expect(error.message, '宿主正忙，请稍后重试');
    });

    test('--version 直通且不准备兼容模块、不写 patch', () async {
      var compatCalls = 0;
      final launcher = buildLauncher(
        prepareCompat: (_) async {
          compatCalls++;
          return compatModulePath;
        },
      );

      await launcher.launch(
        executablePath: entryPath,
        arguments: const <String>['--version'],
        workingDirectory: layout.workspaceDirectory,
      );

      expect(delegate.calls.single.arguments, <String>[entryPath, '--version']);
      expect(delegate.calls.single.arguments, isNot(contains('--require')));
      expect(delegate.calls.single.spawnViaShell, isFalse);
      expect(compatCalls, 0);
      expect(File(compatPatchPath()).existsSync(), isFalse);
    });

    test('接受 DshWebHost 固定 Web 序列，保持 web profile 并先叠 Android Web 兼容 patch 再叠 MCP patch', () async {
      final launcher = buildLauncher();
      final patchPath = layout.defaultPatchFile;

      final process = await launcher.launch(
        executablePath: entryPath,
        arguments: webArgs(patchPath: patchPath),
        workingDirectory: layout.workspaceDirectory,
        environment: <String, String>{
          'DEEPSEEK_API_KEY': 'sk-test-key',
          'DEEPSEEK_BASE_URL': 'https://api.example.test',
        },
      );

      expect(process, isA<_FakeProcess>());
      final call = delegate.calls.single;
      expect(call.executablePath, nodePath);
      expect(call.arguments, <String>[
        '--expose-internals',
        '--require',
        compatModulePath,
        entryPath,
        '--profile',
        androidWebProfile,
        '--patch',
        webCompatPatchPath(),
        '--patch',
        patchPath,
        '--port',
        '0',
        '--no-open',
      ]);
      // Node 预加载必须在入口之前；Web 不替换成 sdk-minimal。
      expect(
        call.arguments.indexOf('--expose-internals'),
        lessThan(call.arguments.indexOf(entryPath)),
      );
      expect(
        call.arguments.indexOf('--require'),
        lessThan(call.arguments.indexOf(entryPath)),
      );
      expect(call.arguments, isNot(contains(androidSdkProfile)));
      expect(call.arguments, isNot(contains('sdk')));
      expect(call.arguments.where((arg) => arg == '--patch'), hasLength(2));
      expect(
        call.arguments.indexOf(webCompatPatchPath()),
        lessThan(call.arguments.indexOf(patchPath)),
      );
      expect(call.arguments, isNot(contains('--host')));
      expect(call.workingDirectory, layout.workspaceDirectory);
      expect(call.spawnViaShell, isFalse);
      expect(call.environment, <String, String>{
        ...expectedBaseEnv(),
        'DEEPSEEK_API_KEY': 'sk-test-key',
        'DEEPSEEK_BASE_URL': 'https://api.example.test',
      });
      // Web 兼容 patch 落盘；SDK 兼容 patch 不被写入。
      expect(
        File(webCompatPatchPath()).readAsStringSync(),
        buildAndroidWebCompatPatch(),
      );
      expect(File(compatPatchPath()).existsSync(), isFalse);
      expect(File(compatModulePath).existsSync(), isTrue);
    });

    test('接受固定 --host 127.0.0.1 并保持固定参数顺序', () async {
      final launcher = buildLauncher();
      final patchPath = layout.defaultPatchFile;

      await launcher.launch(
        executablePath: entryPath,
        arguments: webArgs(patchPath: patchPath, withHost: true),
        workingDirectory: layout.workspaceDirectory,
      );

      final call = delegate.calls.single;
      expect(call.arguments, <String>[
        '--expose-internals',
        '--require',
        compatModulePath,
        entryPath,
        '--profile',
        androidWebProfile,
        '--patch',
        webCompatPatchPath(),
        '--patch',
        patchPath,
        '--host',
        androidWebLoopbackHost,
        '--port',
        '0',
        '--no-open',
      ]);
      expect(call.spawnViaShell, isFalse);
      expect(call.arguments, isNot(contains(androidSdkProfile)));
    });

    test('接受绝对 .yaml patch 并规范化路径，仅启动一次 Node 进程', () async {
      final launcher = buildLauncher();
      final yamlPatch = File('${layout.patchesDirectory}/mcp.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync('[]');
      final normalizedPatchPath = _forward(yamlPatch.path);
      final messyPatchPath = '$root/patches/../patches/mcp.yaml';

      final process = await launcher.launch(
        executablePath: entryPath,
        arguments: webArgs(patchPath: messyPatchPath, withHost: true),
        workingDirectory: layout.workspaceDirectory,
      );

      expect(process, isA<_FakeProcess>());
      expect(delegate.calls, hasLength(1));
      final call = delegate.calls.single;
      expect(call.executablePath, nodePath);
      expect(call.arguments, <String>[
        '--expose-internals',
        '--require',
        compatModulePath,
        entryPath,
        '--profile',
        androidWebProfile,
        '--patch',
        webCompatPatchPath(),
        '--patch',
        normalizedPatchPath,
        '--host',
        androidWebLoopbackHost,
        '--port',
        '0',
        '--no-open',
      ]);
      expect(call.arguments.where((arg) => arg == '--patch'), hasLength(2));
      expect(call.arguments, isNot(contains(androidSdkProfile)));
      expect(call.spawnViaShell, isFalse);
    });

    test('拒绝 Web 序列中的非法端口、远端地址与冒充参数，且不调用 nodePath/委托', () async {
      var nodePathCalls = 0;
      final launcher = buildLauncher(
        nodePathProvider: () async {
          nodePathCalls++;
          return nodePath;
        },
      );
      final patchPath = layout.defaultPatchFile;
      final cases = <List<String>>[
        // 非 0 端口。
        <String>[
          '--profile',
          'web',
          '--patch',
          patchPath,
          '--port',
          '1',
          '--no-open',
        ],
        <String>[
          '--profile',
          'web',
          '--patch',
          patchPath,
          '--port',
          '8080',
          '--no-open',
        ],
        // 远端/非回环监听地址。
        <String>[
          '--profile',
          'web',
          '--patch',
          patchPath,
          '--host',
          '0.0.0.0',
          '--port',
          '0',
          '--no-open',
        ],
        <String>[
          '--profile',
          'web',
          '--patch',
          patchPath,
          '--host',
          'localhost',
          '--port',
          '0',
          '--no-open',
        ],
        <String>[
          '--profile',
          'web',
          '--patch',
          patchPath,
          '--host',
          '::',
          '--port',
          '0',
          '--no-open',
        ],
        // 缺项或顺序不符。
        <String>['--profile', 'web', '--patch', patchPath, '--port', '0'],
        <String>[
          '--profile',
          'web',
          '--patch',
          patchPath,
          '--no-open',
          '--port',
          '0',
        ],
        <String>['--profile', 'web', '--port', '0', '--no-open'],
        <String>['--profile', 'web', '--patch', patchPath],
        <String>[
          '--profile',
          'web',
          '--patch',
          patchPath,
          '--host',
          androidWebLoopbackHost,
        ],
        <String>[
          '--profile',
          'web',
          '--host',
          androidWebLoopbackHost,
          '--patch',
          patchPath,
          '--port',
          '0',
          '--no-open',
        ],
        <String>[
          '--host',
          androidWebLoopbackHost,
          '--profile',
          'web',
          '--patch',
          patchPath,
          '--port',
          '0',
          '--no-open',
        ],
        <String>[
          '--profile',
          'web',
          '--patch',
          patchPath,
          '--port',
          '0',
          '--host',
          androidWebLoopbackHost,
          '--no-open',
        ],
        // 冒充或额外选项。
        <String>[
          '--profile',
          'web',
          '--patch',
          patchPath,
          '--port',
          '0',
          '--no-open',
          '--dump-config',
        ],
        <String>[
          '--profile',
          'web',
          '--patch',
          patchPath,
          '--port',
          '0',
          '--no-open',
          '--extra',
        ],
        <String>[
          '--profile',
          'web',
          '--patch',
          patchPath,
          '--port',
          '0',
          '--no-open',
          '--no-open',
        ],
        <String>[
          '--profile',
          'web',
          '--patch',
          patchPath,
          '--port',
          '0',
          '--no-open',
          '--patch',
          patchPath,
        ],
        <String>[
          '--profile',
          'web',
          '--patch',
          patchPath,
          '--host',
          '127.0.0.1',
          '--host',
          '127.0.0.1',
          '--port',
          '0',
          '--no-open',
        ],
        <String>[
          '--profile',
          'web',
          '--patch',
          patchPath,
          '--port',
          '0',
          '--no-open',
          '--host',
          '127.0.0.1',
        ],
        // 非法 patch 路径。
        <String>[
          '--profile',
          'web',
          '--patch',
          'relative.yml',
          '--port',
          '0',
          '--no-open',
        ],
        <String>[
          '--profile',
          'web',
          '--patch',
          './relative.yml',
          '--port',
          '0',
          '--no-open',
        ],
        <String>[
          '--profile',
          'web',
          '--patch',
          'patches/mcp.yml',
          '--port',
          '0',
          '--no-open',
        ],
        <String>[
          '--profile',
          'web',
          '--patch',
          '../mcp.yml',
          '--port',
          '0',
          '--no-open',
        ],
        <String>[
          '--profile',
          'web',
          '--patch',
          '$root/evil.txt',
          '--port',
          '0',
          '--no-open',
        ],
        <String>[
          '--profile',
          'web',
          '--patch',
          '$patchPath\n',
          '--port',
          '0',
          '--no-open',
        ],
        // 冒充 Web 序列的非固定 profile。
        <String>[
          '--profile',
          'sdk',
          '--patch',
          patchPath,
          '--port',
          '0',
          '--no-open',
        ],
        <String>[
          '--profile',
          'sdk-minimal',
          '--patch',
          patchPath,
          '--port',
          '0',
          '--no-open',
        ],
      ];

      for (final args in cases) {
        final error = await _captureError(
          () => launcher.launch(
            executablePath: entryPath,
            arguments: args,
            workingDirectory: layout.workspaceDirectory,
          ),
        );
        expect(
          error.code,
          AgentHostErrorCode.invalidConfig,
          reason: args.join(' '),
        );
        expect(error.message, contains('启动参数无效'));
        expect(error.message, isNot(contains(tempDir.path)));
      }
      expect(nodePathCalls, 0);
      expect(delegate.calls, isEmpty);
      expect(File(webCompatPatchPath()).existsSync(), isFalse);
    });

    test('Web 兼容 patch 原子覆盖旧文件且不遗留临时文件', () async {
      final webCompatFile = File(webCompatPatchPath())
        ..createSync(recursive: true)
        ..writeAsStringSync('stale');
      final launcher = buildLauncher();

      await launcher.launch(
        executablePath: entryPath,
        arguments: webArgs(),
        workingDirectory: layout.workspaceDirectory,
      );

      expect(webCompatFile.readAsStringSync(), isNot(contains('stale')));
      expect(
        webCompatFile.readAsStringSync(),
        buildAndroidWebCompatPatch(),
      );
      final leftovers = Directory(layout.patchesDirectory)
          .listSync()
          .where((entry) => entry.path.endsWith('.tmp'));
      expect(leftovers, isEmpty);
    });

    test('原子覆盖旧 Android 兼容 patch 且不遗留临时文件', () async {
      final compatFile = File(compatPatchPath())
        ..createSync(recursive: true)
        ..writeAsStringSync('stale');
      final launcher = buildLauncher();

      await launcher.launch(
        executablePath: entryPath,
        arguments: sdkArgs(),
        workingDirectory: layout.workspaceDirectory,
      );

      expect(compatFile.readAsStringSync(), isNot(contains('stale')));
      expect(compatFile.readAsStringSync(), buildAndroidSdkCompatPatch());
      final leftovers = Directory(layout.patchesDirectory)
          .listSync()
          .where((entry) => entry.path.endsWith('.tmp'));
      expect(leftovers, isEmpty);
    });

    test('拒绝 --version 与 SdkAgentHost 调用之外的任意 argv，且不调用 nodePath/委托', () async {
      var nodePathCalls = 0;
      final launcher = buildLauncher(
        nodePathProvider: () async {
          nodePathCalls++;
          return nodePath;
        },
      );
      final patchPath = layout.defaultPatchFile;
      final cases = <List<String>>[
        <String>[],
        <String>['--profile'],
        <String>['--profile', 'sdk'],
        <String>['--profile', 'sdk', '--patch'],
        <String>['--profile', 'sdk-minimal', '--patch', patchPath],
        <String>['--profile', 'sdk', '--patch', 'relative.yml'],
        <String>['--profile', 'sdk', '--patch', '$root/evil.txt'],
        <String>['--profile', 'sdk', '--patch', patchPath, '--extra'],
        <String>['--profile', 'sdk', '--patch', '$patchPath\n'],
        <String>['--version', 'extra'],
        <String>['--dump-config'],
        <String>[
          '--profile',
          'sdk',
          '--patch',
          '$root/a.yml',
          '--patch',
          '$root/b.yml',
        ],
      ];

      for (final args in cases) {
        final error = await _captureError(
          () => launcher.launch(
            executablePath: entryPath,
            arguments: args,
            workingDirectory: layout.workspaceDirectory,
          ),
        );
        expect(
          error.code,
          AgentHostErrorCode.invalidConfig,
          reason: args.join(' '),
        );
        expect(error.message, contains('启动参数无效'));
        expect(error.message, isNot(contains(tempDir.path)));
      }
      expect(nodePathCalls, 0);
      expect(delegate.calls, isEmpty);
      expect(File(compatPatchPath()).existsSync(), isFalse);
    });

    test('兼容模块路径非法或准备失败时拒绝启动且不泄漏路径', () async {
      final cases = <AndroidNodeCompatPreparer>[
        (_) async => '',
        (_) async => 'relative/android_node_compat.cjs',
        (_) async => '$root/android_node_compat.js',
        (_) async => '$root/missing_compat.cjs',
        (_) async => '$compatModulePath\n',
        (_) async => throw StateError('leak $compatModulePath'),
      ];

      for (final provider in cases) {
        final launcher = buildLauncher(prepareCompat: provider);
        final error = await _captureError(
          () => launcher.launch(
            executablePath: entryPath,
            arguments: sdkArgs(),
            workingDirectory: layout.workspaceDirectory,
          ),
        );
        expect(error.code, AgentHostErrorCode.runtimeUnavailable);
        expect(error.message, contains('兼容模块不可用'));
        expect(error.message, isNot(contains(compatModulePath)));
        expect(error.message, isNot(contains(root)));
      }
      expect(delegate.calls, isEmpty);
      expect(File(compatPatchPath()).existsSync(), isFalse);
    });
  });
}

String _forward(String path) => path.replaceAll('\\', '/');

Future<AgentHostException> _captureError(
  Future<Object?> Function() action,
) async {
  try {
    await action();
  } on AgentHostException catch (error) {
    return error;
  }
  fail('期望抛出 AgentHostException，但调用成功返回');
}

typedef _LaunchCall = ({
  String executablePath,
  List<String> arguments,
  String? workingDirectory,
  Map<String, String>? environment,
  bool spawnViaShell,
});

final class _FakeLauncher implements AgentProcessLauncher {
  final List<_LaunchCall> calls = <_LaunchCall>[];
  Object? errorToThrow;

  @override
  Future<AgentHostProcess> launch({
    required String executablePath,
    required List<String> arguments,
    String? workingDirectory,
    Map<String, String>? environment,
    bool spawnViaShell = false,
  }) async {
    calls.add((
      executablePath: executablePath,
      arguments: List<String>.unmodifiable(arguments),
      workingDirectory: workingDirectory,
      environment: environment == null
          ? null
          : Map<String, String>.unmodifiable(environment),
      spawnViaShell: spawnViaShell,
    ));
    final error = errorToThrow;
    if (error != null) throw error;
    return _FakeProcess();
  }
}

final class _FakeProcess implements AgentHostProcess {
  @override
  int get pid => 4242;

  @override
  bool get spawnViaShell => false;

  @override
  Stream<List<int>> get stderr => const Stream<List<int>>.empty();

  @override
  Stream<AgentStdoutFrame> get stdoutFrames =>
      const Stream<AgentStdoutFrame>.empty();

  @override
  Stream<String> get stdoutLines => const Stream<String>.empty();

  @override
  Future<int> get exitCode => Future<int>.value(0);

  @override
  void writeLine(String line) {}

  @override
  Future<void> closeStdin() async {}

  @override
  void terminate() {}

  @override
  Future<void> killTree() async {}
}
