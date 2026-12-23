import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/app/app_runtime.dart';
import 'package:legado_cross/services/agent_host/agent_host.dart';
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

  test('Android 无清单：仍装配 AndroidMobileRuntimeBackend，安装器为 null，离线创建', () async {
    final runtime = await AppRuntime.create(
      dataDirectory: temp.path,
      platformOverride: AppRuntimePlatform.android,
    );
    addTearDown(runtime.close);

    expect(runtime.runtimeManifest, isNull);
    expect(runtime.runtimeInstaller, isNull);
    expect(runtime.runtimeLocator, isA<AndroidMobileRuntimeBackend>());
    expect(runtime.runtimeLocator, isA<MobileRuntimeBackend>());
    expect(runtime.runtimeLocator, isA<RuntimeUpdateBackend>());
    expect((runtime.runtimeLocator as RuntimeUpdateBackend).isMobile, isTrue);
    expect(runtime.embeddedAgentHost.state, AgentHostState.stopped);
    // 离线创建：未配对时直接报错，不联网、不触碰任何下载目录。
    await expectLater(
      runtime.runtimeLocator!.locate,
      throwsA(
        isA<AgentHostException>().having(
          (error) => error.code,
          'code',
          AgentHostErrorCode.runtimeUnavailable,
        ),
      ),
    );
  });

  test('Android 提供 win 清单：仍用 AndroidMobileRuntimeBackend，安装器为 null，不下载 Windows 二进制', () async {
    final runtime = await AppRuntime.create(
      dataDirectory: temp.path,
      runtimeManifest: manifest,
      platformOverride: AppRuntimePlatform.android,
    );
    addTearDown(runtime.close);

    expect(runtime.runtimeManifest, same(manifest));
    expect(runtime.runtimeInstaller, isNull);
    expect(runtime.runtimeLocator, isA<AndroidMobileRuntimeBackend>());
    expect((runtime.runtimeLocator as RuntimeUpdateBackend).isMobile, isTrue);
    expect(runtime.embeddedAgentHost.state, AgentHostState.stopped);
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
