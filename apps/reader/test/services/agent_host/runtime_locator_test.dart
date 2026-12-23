import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/agent_host/agent_host_errors.dart';
import 'package:legado_cross/services/agent_host/agent_runtime.dart';
import 'package:legado_cross/services/agent_host/runtime_locator_impl.dart';

void main() {
  late Directory tempRoot;

  setUp(() {
    tempRoot = Directory.systemTemp.createTempSync('runtime-locator-test-');
  });

  tearDown(() {
    if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
  });

  final manifest = _manifest(platform: 'win', arch: 'x64');
  final downloadedRuntime = ResolvedRuntime(
    source: AgentRuntimeSource.downloaded,
    platform: 'win',
    arch: 'x64',
    executablePath: 'C:/data/agent_host/runtimes/win-x64/0.3.0-rc.2/runtime/dsh.exe',
    version: '0.3.0-rc.2',
    distributionVersion: '0.3.0rc2',
    verification: AgentRuntimeVerification.verified,
  );

  Matcher throwsRuntimeError(AgentHostErrorCode code) => throwsA(
        isA<AgentRuntimeException>().having(
          (e) => e.runtimeCode,
          'runtimeCode',
          code,
        ),
      );

  String pathIn(String dir, String name) =>
      '$dir${Platform.pathSeparator}$name';

  DefaultAgentRuntimeLocator locator({
    AgentRuntimeManifest? runtimeManifest,
    AgentRuntimeInstaller? installer,
    String platform = 'win',
    String arch = 'x64',
    Map<String, String>? environment,
    String? resolvedPathDsh,
  }) {
    return DefaultAgentRuntimeLocator(
      manifest: runtimeManifest ?? manifest,
      installer: installer ?? _FakeInstaller(downloadedRuntime),
      platform: platform,
      arch: arch,
      environment: environment ?? const <String, String>{},
      resolvedPathDsh: resolvedPathDsh,
    );
  }

  group('LEGADO_DSH_PATH（env）', () {
    test('有效文件 → env 来源、unverified、version unknown', () async {
      final exe = File(pathIn(tempRoot.path, 'dsh-env.exe'))
        ..writeAsStringSync('stub');
      final installer = _FakeInstaller(downloadedRuntime);
      final result = await locator(
        installer: installer,
        environment: {'LEGADO_DSH_PATH': exe.path},
      ).locate();
      expect(
        result,
        ResolvedRuntime(
          source: AgentRuntimeSource.env,
          platform: 'win',
          arch: 'x64',
          executablePath: exe.path,
          version: 'unknown',
          distributionVersion: null,
          verification: AgentRuntimeVerification.unverified,
        ),
      );
      expect(installer.findInstalledCalls, 0);
    });

    test('环境变量常量名固定为 LEGADO_DSH_PATH', () {
      expect(DefaultAgentRuntimeLocator.environmentPathKey, 'LEGADO_DSH_PATH');
    });

    test('已设置但指向目录 → 抛 runtimeEnvironmentPathInvalid 且不回退', () async {
      final installer = _FakeInstaller(downloadedRuntime);
      final pathDir = Directory(pathIn(tempRoot.path, 'a-dir'))..createSync();
      await expectLater(
        locator(
          installer: installer,
          environment: {'LEGADO_DSH_PATH': pathDir.path},
        ).locate(),
        throwsRuntimeError(AgentHostErrorCode.runtimeEnvironmentPathInvalid),
      );
      expect(installer.findInstalledCalls, 0);
    });

    test('已设置但文件不存在 → 抛 runtimeEnvironmentPathInvalid 且不回退到下载/PATH', () async {
      final binDir = Directory(pathIn(tempRoot.path, 'binPATH'))..createSync();
      File(pathIn(binDir.path, 'dsh.cmd')).writeAsStringSync('@echo off');
      final installer = _FakeInstaller(downloadedRuntime);
      await expectLater(
        locator(
          installer: installer,
          environment: {
            'LEGADO_DSH_PATH': pathIn(tempRoot.path, 'missing-dsh.exe'),
            'Path': binDir.path,
          },
        ).locate(),
        throwsRuntimeError(AgentHostErrorCode.runtimeEnvironmentPathInvalid),
      );
      expect(installer.findInstalledCalls, 0);
    });

    test('环境变量为空字符串视为未设置，继续后续步骤', () async {
      final installer = _FakeInstaller(downloadedRuntime);
      final result = await locator(
        installer: installer,
        environment: const {'LEGADO_DSH_PATH': '   '},
      ).locate();
      expect(result, downloadedRuntime);
      expect(installer.findInstalledCalls, 1);
    });

    test('env 优先于已安装下载 runtime', () async {
      final exe = File(pathIn(tempRoot.path, 'env-priority.exe'))
        ..writeAsStringSync('stub');
      final installer = _FakeInstaller(downloadedRuntime);
      final result = await locator(
        installer: installer,
        environment: {'LEGADO_DSH_PATH': exe.path},
      ).locate();
      expect(result!.source, AgentRuntimeSource.env);
      expect(installer.findInstalledCalls, 0);
    });
  });

  group('已校验下载 runtime', () {
    test('manifest 平台/架构与当前一致且 installer 返回实例 → 直接返回', () async {
      final installer = _FakeInstaller(downloadedRuntime);
      final result = await locator(installer: installer).locate();
      expect(result, downloadedRuntime);
      expect(installer.findInstalledCalls, 1);
      expect(installer.lastManifest, same(manifest));
    });

    test('manifest 平台与当前不一致 → 跳过下载步骤（即使 installer 有结果）', () async {
      final installer = _FakeInstaller(downloadedRuntime);
      final result = await locator(
        runtimeManifest: _manifest(platform: 'linux', arch: 'x64'),
        installer: installer,
      ).locate();
      expect(result, isNull);
      expect(installer.findInstalledCalls, 0);
    });

    test('manifest 架构与当前不一致 → 跳过下载步骤', () async {
      final installer = _FakeInstaller(downloadedRuntime);
      final result = await locator(
        runtimeManifest: _manifest(platform: 'win', arch: 'arm64'),
        installer: installer,
      ).locate();
      expect(result, isNull);
      expect(installer.findInstalledCalls, 0);
    });

    test('installer 返回 null 且 PATH 无 dsh → 返回 null', () async {
      final installer = _FakeInstaller(null);
      final result = await locator(
        installer: installer,
        environment: {'PATH': pathIn(tempRoot.path, 'empty-bin')},
      ).locate();
      expect(result, isNull);
      expect(installer.findInstalledCalls, 1);
    });
  });

  group('开发期 PATH 查找 dsh', () {
    test('Windows：PATH 中带引号目录里的 dsh.cmd 被找到 → pathDev/unverified', () async {
      final binDir = Directory(pathIn(tempRoot.path, 'win-bin'))..createSync();
      final cmd = File(pathIn(binDir.path, 'dsh.cmd'))
        ..writeAsStringSync('@echo off');
      final installer = _FakeInstaller(null);
      final result = await locator(
        installer: installer,
        platform: 'win',
        arch: 'x64',
        environment: {
          'Path': '"${binDir.path}";${pathIn(tempRoot.path, 'missing-dir')}',
        },
      ).locate();
      expect(
        result,
        ResolvedRuntime(
          source: AgentRuntimeSource.pathDev,
          platform: 'win',
          arch: 'x64',
          executablePath: cmd.path,
          version: 'unknown',
          distributionVersion: null,
          verification: AgentRuntimeVerification.unverified,
        ),
      );
      expect(installer.findInstalledCalls, 1);
    });

    test('Windows：同一目录候选顺序 dsh.exe > dsh.cmd > dsh.bat', () async {
      final binDir = Directory(pathIn(tempRoot.path, 'win-order'))..createSync();
      File(pathIn(binDir.path, 'dsh.bat')).writeAsStringSync('@echo off');
      File(pathIn(binDir.path, 'dsh.cmd')).writeAsStringSync('@echo off');
      final result = await locator(
        installer: _FakeInstaller(null),
        environment: {'PATH': binDir.path},
      ).locate();
      expect(result!.executablePath, pathIn(binDir.path, 'dsh.cmd'));

      File(pathIn(binDir.path, 'dsh.exe')).writeAsStringSync('MZ');
      final withExe = await locator(
        installer: _FakeInstaller(null),
        environment: {'PATH': binDir.path},
      ).locate();
      expect(withExe!.executablePath, pathIn(binDir.path, 'dsh.exe'));
    });

    test('Windows：遍历 PATH 取首个命中目录', () async {
      final firstDir = Directory(pathIn(tempRoot.path, 'first'))..createSync();
      final secondDir = Directory(pathIn(tempRoot.path, 'second'))..createSync();
      File(pathIn(firstDir.path, 'dsh.bat')).writeAsStringSync('@echo off');
      File(pathIn(secondDir.path, 'dsh.exe')).writeAsStringSync('MZ');
      final result = await locator(
        installer: _FakeInstaller(null),
        environment: {'PATH': '${firstDir.path};${secondDir.path}'},
      ).locate();
      expect(result!.executablePath, pathIn(firstDir.path, 'dsh.bat'));
    });

    test('POSIX：冒号分隔 PATH 中可执行文件 dsh 被找到', () async {
      final binDir = Directory(pathIn(tempRoot.path, 'posix-bin'))..createSync();
      final dsh = File(pathIn(binDir.path, 'dsh'))..writeAsStringSync('#!/bin/sh');
      final result = await locator(
        installer: _FakeInstaller(null),
        platform: 'linux',
        arch: 'arm64',
        environment: {'PATH': '/nonexistent-dir:${binDir.path}:/usr/bin'},
      ).locate();
      expect(
        result,
        ResolvedRuntime(
          source: AgentRuntimeSource.pathDev,
          platform: 'linux',
          arch: 'arm64',
          executablePath: dsh.path,
          version: 'unknown',
          distributionVersion: null,
          verification: AgentRuntimeVerification.unverified,
        ),
      );
    }, skip: Platform.isWindows
        ? 'Windows 主机上临时目录绝对路径含盘符冒号，与 POSIX PATH 分隔符冲突；该行为在 POSIX 主机由本用例覆盖'
        : false);

    test('PATH 存在但只有其他命令名 → null', () async {
      final binDir = Directory(pathIn(tempRoot.path, 'other-bin'))..createSync();
      File(pathIn(binDir.path, 'dsh-other.exe')).writeAsStringSync('MZ');
      final result = await locator(
        installer: _FakeInstaller(null),
        environment: {'PATH': binDir.path},
      ).locate();
      expect(result, isNull);
    });

    test('PATH 中的相对路径项被跳过（不解析为 cwd 下的 dsh）', () async {
      final binDir = Directory(pathIn(tempRoot.path, 'rel-bin'))..createSync();
      File(pathIn(binDir.path, 'dsh.exe')).writeAsStringSync('MZ');
      final relative = _relativePath(Directory.current.path, binDir.path);
      expect(relative, isNot(matches(RegExp(r'^([A-Za-z]:)?[\\/]'))));
      final result = await locator(
        installer: _FakeInstaller(null),
        environment: {'PATH': relative},
      ).locate();
      expect(result, isNull);
    });

    test('PATH 为空且无任何候选 → null', () async {
      final result = await locator(
        installer: _FakeInstaller(null),
        environment: const {},
      ).locate();
      expect(result, isNull);
    });
  });

  group('默认平台/架构映射（不注入时的宿主映射）', () {
    test('env 命中时 platform/arch 为当前宿主映射值', () async {
      final exe = File(pathIn(tempRoot.path, 'host-default.exe'))
        ..writeAsStringSync('stub');
      final locatorDefault = DefaultAgentRuntimeLocator(
        manifest: manifest,
        installer: _FakeInstaller(null),
        environment: {'LEGADO_DSH_PATH': exe.path},
      );
      final result = await locatorDefault.locate();
      final expectedPlatform = Platform.isWindows
          ? 'win'
          : Platform.isLinux
              ? 'linux'
              : Platform.isMacOS
                  ? 'macos'
                  : Platform.operatingSystem;
      expect(result!.platform, expectedPlatform);
      expect(result.arch, anyOf('x64', 'arm64'));
      expect(result.source, AgentRuntimeSource.env);
    });
  });
}

/// 计算 [to] 相对 [from] 目录的路径（用于构造 PATH 中的相对项测试）。
String _relativePath(String from, String to) {
  final separator = Platform.pathSeparator;
  final normalizedFrom = from.endsWith(separator) ? from : '$from$separator';
  List<String> segments(String path) =>
      Uri.file(path).pathSegments.where((segment) => segment.isNotEmpty).toList();
  final fromSegments = segments(normalizedFrom);
  final toSegments = segments(to);
  var common = 0;
  while (common < fromSegments.length &&
      common < toSegments.length &&
      fromSegments[common].toLowerCase() == toSegments[common].toLowerCase()) {
    common++;
  }
  final parts = <String>[
    for (var i = common; i < fromSegments.length; i++) '..',
    ...toSegments.sublist(common),
  ];
  return parts.join(separator);
}

AgentRuntimeManifest _manifest({required String platform, required String arch}) {
  final sha = List<String>.filled(64, 'a').join();
  return AgentRuntimeManifest.fromJson(<String, Object?>{
    'schemaVersion': 1,
    'distributionVersion': '0.3.0rc2',
    'runtimeVersion': '0.3.0-rc.2',
    'platform': platform,
    'arch': arch,
    'artifact': <String, Object?>{
      'kind': 'wheel',
      'packageName': 'deepseek-harness-runtime-bin',
      'version': '0.3.0rc2',
      'fileName': 'deepseek_harness_runtime_bin-0.3.0rc2-py3-none-win_amd64.whl',
      'url': 'https://files.pythonhosted.org/packages/x/y/runtime.whl',
      'sizeBytes': 1024,
      'sha256': sha,
    },
    'entry': <String, Object?>{
      'path': 'runtime/dsh.exe',
      'sizeBytes': 10,
      'sha256': sha,
    },
    'companions': <Object?>[],
    'payload': <Object?>[],
    'licenses': <String, Object?>{
      'expression': 'MIT',
      'licensePath': 'licenses/LICENSE',
      'thirdPartyNoticesPath': 'licenses/THIRD_PARTY_NOTICES.md',
    },
    'source': <String, Object?>{
      'registry': 'pypi',
      'indexUrl': 'https://pypi.org/pypi/deepseek-harness-runtime-bin/json',
    },
  });
}

final class _FakeInstaller implements AgentRuntimeInstaller {
  _FakeInstaller(this.result);

  final ResolvedRuntime? result;
  int findInstalledCalls = 0;
  AgentRuntimeManifest? lastManifest;

  @override
  Future<ResolvedRuntime?> findInstalled(AgentRuntimeManifest manifest) async {
    findInstalledCalls++;
    lastManifest = manifest;
    return result;
  }

  @override
  Future<void> install(
    AgentRuntimeManifest manifest, {
    void Function(AgentRuntimeInstallProgress progress)? onProgress,
  }) async {}
}
