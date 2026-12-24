import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/app/app_runtime.dart';
import 'package:legado_cross/services/agent_host/agent_host.dart';
import 'package:legado_cross/services/agent_host/android_embedded_runtime_backend.dart';
import 'package:legado_cross/services/agent_host/mobile_runtime_backend.dart';
import 'package:legado_cross/services/agent_host/runtime_installer_impl.dart';
import 'package:legado_cross/services/agent_host/runtime_locator_impl.dart';
import 'package:legado_cross/services/agent_host/runtime_update_backend.dart';
import 'package:legado_cross/services/agent_host/windows_runtime_update_backend.dart';

void main() {
  late Directory temp;
  late AgentRuntimeManifest manifest;

  setUpAll(() {
    manifest = AgentRuntimeManifest.parse(
      File('assets/dsh/runtime-manifest.json').readAsStringSync(),
    );
  });

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('legado_wiring_');
  });

  tearDown(() async {
    if (await temp.exists()) await temp.delete(recursive: true);
  });

  test('Windows x64 且提供清单：DefaultAgentRuntimeLocator 包装为 WindowsRuntimeUpdateBackend', () async {
    final runtime = await AppRuntime.create(
      dataDirectory: temp.path,
      runtimeManifest: manifest,
      platformOverride: AppRuntimePlatform.windowsX64,
    );
    addTearDown(runtime.close);

    expect(runtime.runtimeManifest, same(manifest));
    expect(runtime.runtimeInstaller, isA<DefaultAgentRuntimeInstaller>());
    expect(runtime.runtimeLocator, isA<WindowsRuntimeUpdateBackend>());
    expect(runtime.runtimeLocator, isA<RuntimeUpdateBackend>());
    expect((runtime.runtimeLocator as RuntimeUpdateBackend).isMobile, isFalse);
    expect(runtime.embeddedAgentHost.state, AgentHostState.stopped);
  });

  test('Windows x64 无清单：维持原样（定位器与安装器均为 null）', () async {
    final runtime = await AppRuntime.create(
      dataDirectory: temp.path,
      platformOverride: AppRuntimePlatform.windowsX64,
    );
    addTearDown(runtime.close);

    expect(runtime.runtimeManifest, isNull);
    expect(runtime.runtimeInstaller, isNull);
    expect(runtime.runtimeLocator, isNull);
    expect(runtime.embeddedAgentHost.state, AgentHostState.stopped);
  });

  test('Android 无清单：装配 AndroidEmbeddedRuntimeBackend，安装器为 null，离线创建且不依赖本机伴侣', () async {
    final runtime = await AppRuntime.create(
      dataDirectory: temp.path,
      platformOverride: AppRuntimePlatform.android,
    );
    addTearDown(runtime.close);

    expect(runtime.runtimeManifest, isNull);
    expect(runtime.runtimeInstaller, isNull);
    expect(runtime.runtimeLocator, isA<AndroidEmbeddedRuntimeBackend>());
    expect(runtime.runtimeLocator, isNot(isA<MobileRuntimeBackend>()));
    expect(runtime.runtimeLocator, isNot(isA<AndroidMobileRuntimeBackend>()));
    expect(runtime.runtimeLocator, isA<RuntimeUpdateBackend>());
    expect((runtime.runtimeLocator as RuntimeUpdateBackend).isMobile, isTrue);
    expect(runtime.embeddedAgentHost.state, AgentHostState.stopped);
    // 无伴侣：不生成配对记录。
    final sep = Platform.pathSeparator;
    expect(
      File(
        '${runtime.agentHostLayout.rootDirectory}${sep}mobile-pairing.v1.json',
      ).existsSync(),
      isFalse,
    );
  });

  test('Android 提供 win 清单：仍用 AndroidEmbeddedRuntimeBackend，安装器为 null，不下载 Windows 二进制', () async {
    final runtime = await AppRuntime.create(
      dataDirectory: temp.path,
      runtimeManifest: manifest,
      platformOverride: AppRuntimePlatform.android,
    );
    addTearDown(runtime.close);

    expect(runtime.runtimeManifest, same(manifest));
    expect(runtime.runtimeInstaller, isNull);
    expect(runtime.runtimeLocator, isA<AndroidEmbeddedRuntimeBackend>());
    expect(runtime.runtimeLocator, isNot(isA<MobileRuntimeBackend>()));
    expect((runtime.runtimeLocator as RuntimeUpdateBackend).isMobile, isTrue);
    expect(runtime.embeddedAgentHost.state, AgentHostState.stopped);
  });

  test('Android 内嵌宿主经 AndroidNodeLauncher 解析 nodePath，不触碰伴侣桥接', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final calls = <String>[];
    const channel = MethodChannel('legado/embedded_node');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final runtime = await AppRuntime.create(
      dataDirectory: temp.path,
      platformOverride: AppRuntimePlatform.android,
    );
    addTearDown(runtime.close);

    final sep = Platform.pathSeparator;
    final entryPath = '${runtime.agentHostLayout.runtimesDirectory}/entry.js';
    final entry = File(entryPath);
    await entry.create(recursive: true);
    await entry.writeAsString('// entry', flush: true);

    final config = ResolvedAgentLaunchConfig(
      runtime: ResolvedRuntime(
        source: AgentRuntimeSource.env,
        platform: 'android',
        arch: 'arm64',
        executablePath: entryPath,
        version: '0.3.0',
        verification: AgentRuntimeVerification.unverified,
      ),
      model: const AgentModelConfig(),
      dshHome: '${temp.path}${sep}dsh_home',
      workingDirectory: '${temp.path}${sep}work',
      patchesDirectory: '${temp.path}${sep}patches',
      mcpEndpoint: 'http://127.0.0.1:1236/mcp',
      mcpToken: 'mcp-secret',
      apiKey: 'sk-secret',
      environment: const <String, String>{},
    );

    await expectLater(
      runtime.embeddedAgentHost.start(config),
      throwsA(
        isA<AgentHostException>().having(
          (error) => error.code,
          'code',
          AgentHostErrorCode.runtimeUnavailable,
        ),
      ),
    );
    expect(calls, contains('nodePath'));
    expect(runtime.embeddedAgentHost.state, AgentHostState.stopped);
    expect(
      File(
        '${runtime.agentHostLayout.rootDirectory}${sep}mobile-pairing.v1.json',
      ).existsSync(),
      isFalse,
    );
  });

  test('其它平台维持原样：提供清单时使用 DefaultAgentRuntimeLocator', () async {
    final runtime = await AppRuntime.create(
      dataDirectory: temp.path,
      runtimeManifest: manifest,
      platformOverride: AppRuntimePlatform.other,
    );
    addTearDown(runtime.close);

    expect(runtime.runtimeInstaller, isA<DefaultAgentRuntimeInstaller>());
    expect(runtime.runtimeLocator, isA<DefaultAgentRuntimeLocator>());
    expect(runtime.runtimeLocator, isNot(isA<WindowsRuntimeUpdateBackend>()));
    expect(runtime.runtimeLocator, isNot(isA<AndroidMobileRuntimeBackend>()));
    expect(runtime.runtimeLocator, isNot(isA<AndroidEmbeddedRuntimeBackend>()));
  });

  test('其它平台无清单：定位器与安装器保持 null', () async {
    final runtime = await AppRuntime.create(
      dataDirectory: temp.path,
      platformOverride: AppRuntimePlatform.other,
    );
    addTearDown(runtime.close);

    expect(runtime.runtimeInstaller, isNull);
    expect(runtime.runtimeLocator, isNull);
  });
}
