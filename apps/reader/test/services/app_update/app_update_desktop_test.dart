import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/app_update/app_update_desktop.dart';
import 'package:legado_cross/services/app_update/app_update_models.dart';

String _join(String base, String name) =>
    '$base${Platform.pathSeparator}$name';

Future<void> _writeFile(String path, String content) async {
  final file = File(path);
  await file.parent.create(recursive: true);
  await file.writeAsString(content);
}

Future<void> _mkdir(String path) => Directory(path).create(recursive: true);

/// 创建指向 [target] 的目录链接（Windows 用无需管理员权限的目录联接，POSIX 用
/// 符号链接）；环境不支持时返回 `false`。
Future<bool> _createDirLink(String linkPath, String target) async {
  if (Platform.isWindows) {
    final result = await Process.run('cmd', <String>[
      '/c',
      'mklink',
      '/J',
      linkPath,
      target,
    ]);
    return result.exitCode == 0;
  }
  try {
    await Link(linkPath).create(target);
    return true;
  } catch (_) {
    return false;
  }
}

int _crc32(List<int> bytes) {
  var crc = 0xFFFFFFFF;
  for (final byte in bytes) {
    crc ^= byte;
    for (var i = 0; i < 8; i++) {
      if ((crc & 1) != 0) {
        crc = (crc >> 1) ^ 0xEDB88320;
      } else {
        crc >>= 1;
      }
    }
  }
  return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}

void _addUint16(List<int> out, int value) {
  out.add(value & 0xFF);
  out.add((value >> 8) & 0xFF);
}

void _addUint32(List<int> out, int value) {
  out.add(value & 0xFF);
  out.add((value >> 8) & 0xFF);
  out.add((value >> 16) & 0xFF);
  out.add((value >> 24) & 0xFF);
}

/// 手工构造 stored（无压缩）zip 字节；成员名可含 `../` 等路径穿越形式。
List<int> _buildStoredZip(Map<String, String> entries) {
  final out = <int>[];
  final central = <int>[];
  var offset = 0;
  for (final entry in entries.entries) {
    final name = utf8.encode(entry.key);
    final data = utf8.encode(entry.value);
    final crc = _crc32(data);
    final local = <int>[0x50, 0x4B, 0x03, 0x04];
    _addUint16(local, 20); // version needed
    _addUint16(local, 0x0800); // UTF-8 名称标志
    _addUint16(local, 0); // stored
    _addUint16(local, 0); // mod time
    _addUint16(local, 0); // mod date
    _addUint32(local, crc);
    _addUint32(local, data.length);
    _addUint32(local, data.length);
    _addUint16(local, name.length);
    _addUint16(local, 0);
    local.addAll(name);
    local.addAll(data);
    out.addAll(local);

    central.addAll(<int>[0x50, 0x4B, 0x01, 0x02]);
    _addUint16(central, 20); // version made by
    _addUint16(central, 20); // version needed
    _addUint16(central, 0x0800);
    _addUint16(central, 0);
    _addUint16(central, 0);
    _addUint16(central, 0);
    _addUint32(central, crc);
    _addUint32(central, data.length);
    _addUint32(central, data.length);
    _addUint16(central, name.length);
    _addUint16(central, 0);
    _addUint16(central, 0);
    _addUint16(central, 0);
    _addUint16(central, 0);
    _addUint32(central, 0);
    _addUint32(central, offset);
    central.addAll(name);
    offset += local.length;
  }
  out.addAll(central);
  final end = <int>[0x50, 0x4B, 0x05, 0x06];
  _addUint16(end, 0);
  _addUint16(end, 0);
  _addUint16(end, entries.length);
  _addUint16(end, entries.length);
  _addUint32(end, central.length);
  _addUint32(end, offset);
  _addUint16(end, 0);
  out.addAll(end);
  return out;
}

const String _samplePlist = r'''<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>$(DEVELOPMENT_LANGUAGE)</string>
	<key>CFBundleShortVersionString</key>
	<string>1.0.14</string>
	<key>CFBundleVersion</key>
	<string>15</string>
</dict>
</plist>
''';

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp(
      'app_update_desktop_test_',
    );
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  // -------------------------------------------------------------------------
  // 版本读取
  // -------------------------------------------------------------------------
  group('版本读取', () {
    test('macOS 解析 Info.plist 的短版本与构建号', () {
      expect(parseMacOsBundleVersion(_samplePlist), const AppVersion('1.0.14', 15));
    });

    test('macOS 解析宽容：缺构建号、缺段补 0、多余空白', () {
      const plist = '''
<dict>
  <key>CFBundleShortVersionString</key>
  <string>  2.3  </string>
</dict>
''';
      expect(parseMacOsBundleVersion(plist), const AppVersion('2.3.0', null));

      const plistWithBadBuild = '''
<dict>
  <key>CFBundleShortVersionString</key>
  <string>1.2.3</string>
  <key>CFBundleVersion</key>
  <string>build-abc</string>
</dict>
''';
      expect(
        parseMacOsBundleVersion(plistWithBadBuild),
        const AppVersion('1.2.3', null),
      );

      const plistFullVersionAsBuild = '''
<dict>
  <key>CFBundleShortVersionString</key>
  <string>1.2.3</string>
  <key>CFBundleVersion</key>
  <string>1.2.3</string>
</dict>
''';
      expect(
        parseMacOsBundleVersion(plistFullVersionAsBuild),
        const AppVersion('1.2.3', null),
      );
    });

    test('macOS 解析缺少版本信息时抛中文异常', () {
      expect(
        () => parseMacOsBundleVersion('<plist><dict></dict></plist>'),
        throwsA(
          isA<DesktopUpdateException>().having(
            (e) => e.message,
            'message',
            '无法读取当前版本信息',
          ),
        ),
      );
    });

    test('从可执行文件路径推出 Info.plist 路径', () {
      expect(
        macOsInfoPlistPathFromExecutable(
          '/Applications/legado_cross.app/Contents/MacOS/legado_cross',
        ),
        '/Applications/legado_cross.app/Contents/Info.plist',
      );
      expect(
        macOsInfoPlistPathFromExecutable(
          r'C:\Applications\legado_cross.app\Contents\MacOS\legado_cross',
        ),
        'C:/Applications/legado_cross.app/Contents/Info.plist',
      );
      expect(
        macOsInfoPlistPathFromExecutable('/opt/legado/Contents/MacOS/legado_cross'),
        '/opt/legado/Contents/Info.plist',
      );
      expect(macOsInfoPlistPathFromExecutable('/usr/bin/foo'), isNull);
      expect(macOsInfoPlistPathFromExecutable(''), isNull);
    });

    test('macOS 读取临时 .app 夹具的版本', () async {
      final appDir = Directory(_join(tempDir.path, 'legado_cross.app'));
      await _writeFile(
        _join(_join(appDir.path, 'Contents'), 'Info.plist'),
        _samplePlist,
      );
      final executable = '${appDir.path}/Contents/MacOS/legado_cross';
      expect(
        await readMacOsAppVersion(executablePath: executable),
        const AppVersion('1.0.14', 15),
      );
      expect(
        await readDesktopAppVersion(
          platform: AppUpdatePlatform.macos,
          executablePath: executable,
        ),
        const AppVersion('1.0.14', 15),
      );
    });

    test('macOS 缺少 Info.plist 时抛中文异常', () async {
      final appDir = Directory(_join(tempDir.path, 'legado_cross.app'));
      await _mkdir(_join(appDir.path, 'Contents'));
      final executable = '${appDir.path}/Contents/MacOS/legado_cross';
      await expectLater(
        readMacOsAppVersion(executablePath: executable),
        throwsA(
          isA<DesktopUpdateException>().having(
            (e) => e.message,
            'message',
            '无法读取当前版本信息',
          ),
        ),
      );
    });

    test('Linux 版本文本宽容解析', () {
      expect(parseDesktopVersionText('1.0.14+15'), const AppVersion('1.0.14', 15));
      expect(parseDesktopVersionText('v1.2.3'), const AppVersion('1.2.3', null));
      expect(parseDesktopVersionText('1.2'), const AppVersion('1.2.0', null));
      expect(parseDesktopVersionText(' 3 '), const AppVersion('3.0.0', null));
      expect(parseDesktopVersionText(''), const AppVersion('0.0.0', null));
      expect(parseDesktopVersionText('未知版本'), const AppVersion('0.0.0', null));
      expect(parseDesktopVersionText('+7'), const AppVersion('0.0.0', 7));
    });

    test('Linux 版本读取使用 APP_VERSION 定义（默认 0.0.0）', () async {
      final version = await readDesktopAppVersion(
        platform: AppUpdatePlatform.linux,
      );
      expect(version, parseDesktopVersionText(desktopLinuxAppVersionDefine));
      expect(version.version, matches(RegExp(r'^\d+\.\d+\.\d+$')));
      if (desktopLinuxAppVersionDefine == '0.0.0') {
        expect(version, const AppVersion('0.0.0', null));
      }
    });

    test('Windows / iOS 不走桌面版本读取', () async {
      for (final platform in <AppUpdatePlatform>[
        AppUpdatePlatform.windows,
        AppUpdatePlatform.ios,
      ]) {
        await expectLater(
          readDesktopAppVersion(platform: platform),
          throwsA(
            isA<DesktopUpdateException>().having(
              (e) => e.message,
              'message',
              '当前平台不支持桌面更新版本读取',
            ),
          ),
        );
      }
    });
  });

  // -------------------------------------------------------------------------
  // 解压
  // -------------------------------------------------------------------------
  group('解压命令与解压', () {
    test('Windows 主命令为 PowerShell Expand-Archive，兜底 tar', () {
      final commands = buildExtractCommands(
        platform: AppUpdatePlatform.windows,
        archivePath: r"C:\Users\张 三\更新 包\legado.zip",
        destinationDir: r"C:\Temp\暂存 目录",
      );
      expect(commands, hasLength(2));
      expect(commands.first.executable, 'powershell');
      expect(
        commands.first.arguments,
        containsAll(<String>[
          '-NoProfile',
          '-NonInteractive',
          '-ExecutionPolicy',
          'Bypass',
          '-Command',
        ]),
      );
      expect(
        commands.first.arguments.last,
        contains(r"Expand-Archive -LiteralPath 'C:\Users\张 三\更新 包\legado.zip'"),
      );
      expect(
        commands.first.arguments.last,
        contains(r"-DestinationPath 'C:\Temp\暂存 目录' -Force"),
      );
      expect(commands.last.executable, 'tar');
      expect(commands.last.arguments, <String>[
        '-xf',
        r"C:\Users\张 三\更新 包\legado.zip",
        '-C',
        r'C:\Temp\暂存 目录',
      ]);
    });

    test('Windows PowerShell 路径单引号转义', () {
      final commands = buildExtractCommands(
        platform: AppUpdatePlatform.windows,
        archivePath: r"C:\a'b.zip",
        destinationDir: r"C:\c'd",
      );
      expect(
        commands.first.arguments.last,
        contains(r"Expand-Archive -LiteralPath 'C:\a''b.zip'"),
      );
      expect(
        commands.first.arguments.last,
        contains(r"-DestinationPath 'C:\c''d' -Force"),
      );
    });

    test('macOS 主命令为 ditto，兜底 unzip', () {
      final commands = buildExtractCommands(
        platform: AppUpdatePlatform.macos,
        archivePath: '/Users/张 三/下载/更新 包.zip',
        destinationDir: '/Users/张 三/Library/Application Support/legado/staging',
      );
      expect(commands, hasLength(2));
      expect(commands.first.executable, 'ditto');
      expect(commands.first.arguments, <String>[
        '-x',
        '-k',
        '/Users/张 三/下载/更新 包.zip',
        '/Users/张 三/Library/Application Support/legado/staging',
      ]);
      expect(commands.last.executable, 'unzip');
      expect(commands.last.arguments, <String>[
        '-o',
        '-q',
        '/Users/张 三/下载/更新 包.zip',
        '-d',
        '/Users/张 三/Library/Application Support/legado/staging',
      ]);
    });

    test('Linux 使用 tar -xzf', () {
      final commands = buildExtractCommands(
        platform: AppUpdatePlatform.linux,
        archivePath: '/home/张 三/legado-cross-linux-x64.tar.gz',
        destinationDir: '/home/张 三/.local/share/legado/staging',
      );
      expect(commands, hasLength(1));
      expect(commands.single.executable, 'tar');
      expect(commands.single.arguments, <String>[
        '-xzf',
        '/home/张 三/legado-cross-linux-x64.tar.gz',
        '-C',
        '/home/张 三/.local/share/legado/staging',
      ]);
    });

    test('Android / iOS 不支持桌面解压', () {
      for (final platform in <AppUpdatePlatform>[
        AppUpdatePlatform.android,
        AppUpdatePlatform.ios,
      ]) {
        expect(
          () => buildExtractCommands(
            platform: platform,
            archivePath: '/tmp/a.zip',
            destinationDir: '/tmp/staging',
          ),
          throwsA(
            isA<DesktopUpdateException>().having(
              (e) => e.message,
              'message',
              '当前平台不支持解压桌面更新包',
            ),
          ),
        );
      }
    });

    test('压缩包不存在时抛中文异常且不调用系统命令', () async {
      final calls = <String>[];
      await expectLater(
        extractDesktopUpdateArchive(
          platform: AppUpdatePlatform.linux,
          archivePath: _join(tempDir.path, 'missing.tar.gz'),
          stagingDir: Directory(_join(tempDir.path, 'staging')),
          runner: (executable, arguments) async {
            calls.add(executable);
            return ProcessResult(0, 0, '', '');
          },
        ),
        throwsA(
          isA<DesktopUpdateException>().having(
            (e) => e.message,
            'message',
            '更新压缩包不存在，请重新下载',
          ),
        ),
      );
      expect(calls, isEmpty);
    });

    test('首个命令失败后回退到兜底命令并清空暂存目录', () async {
      final archive = File(_join(tempDir.path, 'a.zip'));
      await archive.writeAsString('zip-bytes');
      final staging = Directory(_join(tempDir.path, 'staging'));
      await _writeFile(_join(staging.path, 'stale.txt'), 'stale');
      final calls = <String>[];
      await extractDesktopUpdateArchive(
        platform: AppUpdatePlatform.windows,
        archivePath: archive.path,
        stagingDir: staging,
        runner: (executable, arguments) async {
          calls.add(executable);
          if (executable == 'powershell') {
            return ProcessResult(1, 1, '', 'Expand-Archive failed');
          }
          await _writeFile(_join(staging.path, 'legado_cross.exe'), 'exe');
          return ProcessResult(2, 0, '', '');
        },
      );
      expect(calls, <String>['powershell', 'tar']);
      expect(await File(_join(staging.path, 'stale.txt')).exists(), isFalse);
      expect(await File(_join(staging.path, 'legado_cross.exe')).exists(), isTrue);
    });

    test('全部命令失败时抛异常并保留诊断信息', () async {
      final archive = File(_join(tempDir.path, 'a.zip'));
      await archive.writeAsString('zip-bytes');
      final staging = Directory(_join(tempDir.path, 'staging'));
      final calls = <String>[];
      await expectLater(
        extractDesktopUpdateArchive(
          platform: AppUpdatePlatform.windows,
          archivePath: archive.path,
          stagingDir: staging,
          runner: (executable, arguments) async {
            calls.add(executable);
            return ProcessResult(1, 1, '', 'boom');
          },
        ),
        throwsA(
          isA<DesktopUpdateException>()
              .having((e) => e.message, 'message', '无法解压更新包，请重新下载')
              .having((e) => e.details, 'details', contains('boom')),
        ),
      );
      expect(calls, <String>['powershell', 'tar']);
      expect(await staging.exists(), isTrue);
    });

    test(
      'Windows 主机实跑：Expand-Archive 解压到含中文与空格的暂存目录',
      () async {
        final sourceDir = Directory(_join(tempDir.path, '源 目录'));
        await _writeFile(_join(sourceDir.path, 'legado_cross.exe'), 'exe');
        await _writeFile(
          _join(
            _join(_join(sourceDir.path, 'data'), 'flutter_assets'),
            'AssetManifest.bin',
          ),
          'manifest',
        );
        final archivePath = _join(tempDir.path, '更新 包.zip');
        final compress = await Process.run('powershell', <String>[
          '-NoProfile',
          '-NonInteractive',
          '-ExecutionPolicy',
          'Bypass',
          '-Command',
          "Compress-Archive -Path '${sourceDir.path}\\*' "
              "-DestinationPath '$archivePath' -Force",
        ]);
        expect(compress.exitCode, 0, reason: '${compress.stderr}');
        final staging = Directory(_join(tempDir.path, '暂存 目录'));
        await extractDesktopUpdateArchive(
          platform: AppUpdatePlatform.windows,
          archivePath: archivePath,
          stagingDir: staging,
        );
        expect(await File(_join(staging.path, 'legado_cross.exe')).exists(), isTrue);
        final staged = await validateDesktopStagingLayout(
          platform: AppUpdatePlatform.windows,
          stagingDir: staging,
        );
        expect(staged.executablePath, endsWith('legado_cross.exe'));
      },
      skip: Platform.isWindows ? false : '仅 Windows 主机可执行 PowerShell 命令',
    );
  });

  // -------------------------------------------------------------------------
  // 暂存目录越界校验（归档成员路径穿越 / 符号链接逃逸）
  // -------------------------------------------------------------------------
  group('暂存目录越界校验', () {
    test('普通文件与目录全部位于暂存目录内时通过', () async {
      final staging = Directory(_join(tempDir.path, 'staging'));
      await _writeFile(_join(staging.path, 'legado_cross.exe'), 'exe');
      await _writeFile(_join(_join(staging.path, 'data'), 'a.txt'), 'a');
      await validateDesktopStagingContainment(staging);
      expect(await staging.exists(), isTrue);
    });

    test('指向暂存目录之外的目录链接：拒绝并删除暂存目录', () async {
      final probeTarget = Directory(_join(tempDir.path, 'probe_target'));
      await _mkdir(probeTarget.path);
      final canLink = await _createDirLink(
        _join(tempDir.path, 'probe_link'),
        probeTarget.path,
      );
      if (!canLink) return; // 环境无法创建目录链接时跳过该场景。

      final external = Directory(_join(tempDir.path, '外部 目录'));
      await _writeFile(_join(external.path, 'secret.txt'), 'secret');
      final staging = Directory(_join(tempDir.path, 'staging'));
      await _writeFile(_join(staging.path, 'legado_cross.exe'), 'exe');
      final created = await _createDirLink(
        _join(staging.path, 'escape'),
        external.path,
      );
      expect(created, isTrue);

      await expectLater(
        validateDesktopStagingContainment(staging),
        throwsA(
          isA<DesktopUpdateException>().having(
            (e) => e.message,
            'message',
            '更新包包含越界条目，已拒绝安装',
          ),
        ),
      );
      expect(await staging.exists(), isFalse);
      expect(await File(_join(external.path, 'secret.txt')).exists(), isTrue);
    });

    test('解压工具在暂存目录内创建越界链接：解压失败并清理暂存目录', () async {
      final probeTarget = Directory(_join(tempDir.path, 'probe_target'));
      await _mkdir(probeTarget.path);
      final canLink = await _createDirLink(
        _join(tempDir.path, 'probe_link'),
        probeTarget.path,
      );
      if (!canLink) return; // 环境无法创建目录链接时跳过该场景。

      final archive = File(_join(tempDir.path, 'a.zip'));
      await archive.writeAsString('zip-bytes');
      final external = Directory(_join(tempDir.path, '外部 目录'));
      await _writeFile(_join(external.path, 'secret.txt'), 'secret');
      final staging = Directory(_join(tempDir.path, 'staging'));
      final calls = <String>[];
      await expectLater(
        extractDesktopUpdateArchive(
          platform: AppUpdatePlatform.windows,
          archivePath: archive.path,
          stagingDir: staging,
          runner: (executable, arguments) async {
            calls.add(executable);
            await _writeFile(_join(staging.path, 'legado_cross.exe'), 'exe');
            await _createDirLink(
              _join(staging.path, 'escape'),
              external.path,
            );
            return ProcessResult(1, 0, '', '');
          },
        ),
        throwsA(
          isA<DesktopUpdateException>().having(
            (e) => e.message,
            'message',
            '更新包包含越界条目，已拒绝安装',
          ),
        ),
      );
      // 越界后不再尝试兜底解压命令。
      expect(calls, <String>['powershell']);
      expect(await staging.exists(), isFalse);
    });

    test('含 ../ 成员的 zip 夹具：解压前拒绝并删除暂存目录', () async {
      final archive = File(_join(tempDir.path, 'traversal.zip'));
      await archive.writeAsBytes(
        _buildStoredZip(<String, String>{
          '../escape.txt': 'evil',
          'legado_cross.exe': 'exe',
        }),
        flush: true,
      );
      final staging = Directory(_join(tempDir.path, 'staging'));
      await expectLater(
        extractDesktopUpdateArchive(
          platform: AppUpdatePlatform.windows,
          archivePath: archive.path,
          stagingDir: staging,
        ),
        throwsA(
          isA<DesktopUpdateException>().having(
            (e) => e.message,
            'message',
            '更新包包含越界条目，已拒绝安装',
          ),
        ),
      );
      // 成员校验发生在解压之前：暂存目录被清理，暂存目录之外没有写出任何文件。
      expect(await staging.exists(), isFalse);
      expect(await File(_join(tempDir.path, 'escape.txt')).exists(), isFalse);
    });

    test('含绝对路径成员的 zip 夹具：解压前拒绝', () async {
      final archive = File(_join(tempDir.path, 'absolute.zip'));
      await archive.writeAsBytes(
        _buildStoredZip(<String, String>{
          '/tmp/legado_escape.txt': 'evil',
          'legado_cross.exe': 'exe',
        }),
        flush: true,
      );
      final staging = Directory(_join(tempDir.path, 'staging'));
      await expectLater(
        extractDesktopUpdateArchive(
          platform: AppUpdatePlatform.macos,
          archivePath: archive.path,
          stagingDir: staging,
        ),
        throwsA(
          isA<DesktopUpdateException>().having(
            (e) => e.message,
            'message',
            '更新包包含越界条目，已拒绝安装',
          ),
        ),
      );
      expect(await staging.exists(), isFalse);
    });
  });

  // -------------------------------------------------------------------------
  // 布局校验
  // -------------------------------------------------------------------------
  group('布局校验', () {
    test('Windows 正例：含 legado_cross.exe 与 AssetManifest.bin', () async {
      final staging = Directory(_join(tempDir.path, 'staging'));
      await _writeFile(_join(staging.path, 'legado_cross.exe'), 'exe');
      await _writeFile(
        _join(
          _join(_join(staging.path, 'data'), 'flutter_assets'),
          'AssetManifest.bin',
        ),
        'manifest',
      );
      final staged = await validateDesktopStagingLayout(
        platform: AppUpdatePlatform.windows,
        stagingDir: staging,
      );
      expect(staged.platform, AppUpdatePlatform.windows);
      expect(staged.executablePath, _join(staging.path, 'legado_cross.exe'));
      expect(staged.appBundleName, isNull);
    });

    test('Windows 反例：缺少主程序 / 缺少资源清单', () async {
      final noExe = Directory(_join(tempDir.path, 'no_exe'));
      await _writeFile(
        _join(
          _join(_join(noExe.path, 'data'), 'flutter_assets'),
          'AssetManifest.bin',
        ),
        'manifest',
      );
      await expectLater(
        validateDesktopStagingLayout(
          platform: AppUpdatePlatform.windows,
          stagingDir: noExe,
        ),
        throwsA(
          isA<DesktopUpdateException>().having(
            (e) => e.message,
            'message',
            '更新包内容不完整：缺少 legado_cross.exe',
          ),
        ),
      );

      final noManifest = Directory(_join(tempDir.path, 'no_manifest'));
      await _writeFile(_join(noManifest.path, 'legado_cross.exe'), 'exe');
      await expectLater(
        validateDesktopStagingLayout(
          platform: AppUpdatePlatform.windows,
          stagingDir: noManifest,
        ),
        throwsA(
          isA<DesktopUpdateException>().having(
            (e) => e.message,
            'message',
            '更新包内容不完整：缺少 Flutter 资源清单',
          ),
        ),
      );
    });

    test('macOS 正例：顶层恰含一个 .app 且结构完整', () async {
      final staging = Directory(_join(tempDir.path, 'staging'));
      final appDir = _join(staging.path, 'legado_cross.app');
      await _writeFile(_join(appDir, 'Contents/Info.plist'), _samplePlist);
      await _writeFile(_join(appDir, 'Contents/MacOS/legado_cross'), 'bin');
      final staged = await validateDesktopStagingLayout(
        platform: AppUpdatePlatform.macos,
        stagingDir: staging,
      );
      expect(staged.appBundleName, 'legado_cross.app');
      expect(
        staged.executablePath.replaceAll('\\', '/'),
        endsWith('legado_cross.app/Contents/MacOS/legado_cross'),
      );
    });

    test('macOS 反例：无 .app / 多个 .app / 结构不完整', () async {
      final empty = Directory(_join(tempDir.path, 'empty'));
      await _mkdir(empty.path);
      await expectLater(
        validateDesktopStagingLayout(
          platform: AppUpdatePlatform.macos,
          stagingDir: empty,
        ),
        throwsA(
          isA<DesktopUpdateException>().having(
            (e) => e.message,
            'message',
            '更新包内容不完整：未找到唯一的 .app 应用包',
          ),
        ),
      );

      final twoApps = Directory(_join(tempDir.path, 'two_apps'));
      await _mkdir(_join(twoApps.path, 'a.app/Contents'));
      await _mkdir(_join(twoApps.path, 'b.app/Contents'));
      await expectLater(
        validateDesktopStagingLayout(
          platform: AppUpdatePlatform.macos,
          stagingDir: twoApps,
        ),
        throwsA(
          isA<DesktopUpdateException>().having(
            (e) => e.message,
            'message',
            '更新包内容不完整：未找到唯一的 .app 应用包',
          ),
        ),
      );

      final broken = Directory(_join(tempDir.path, 'broken_app'));
      await _writeFile(
        _join(_join(broken.path, 'legado_cross.app'), 'Contents/Info.plist'),
        _samplePlist,
      );
      await expectLater(
        validateDesktopStagingLayout(
          platform: AppUpdatePlatform.macos,
          stagingDir: broken,
        ),
        throwsA(
          isA<DesktopUpdateException>().having(
            (e) => e.message,
            'message',
            '更新包内容不完整：macOS 应用包缺少可执行文件或 Info.plist',
          ),
        ),
      );
    });

    test('Linux 正例与反例', () async {
      final staging = Directory(_join(tempDir.path, 'linux_ok'));
      await _writeFile(_join(staging.path, 'legado_cross'), 'bin');
      await _mkdir(_join(staging.path, 'data'));
      await _mkdir(_join(staging.path, 'lib'));
      final staged = await validateDesktopStagingLayout(
        platform: AppUpdatePlatform.linux,
        stagingDir: staging,
      );
      expect(staged.executablePath, _join(staging.path, 'legado_cross'));

      final noLib = Directory(_join(tempDir.path, 'linux_no_lib'));
      await _writeFile(_join(noLib.path, 'legado_cross'), 'bin');
      await _mkdir(_join(noLib.path, 'data'));
      await expectLater(
        validateDesktopStagingLayout(
          platform: AppUpdatePlatform.linux,
          stagingDir: noLib,
        ),
        throwsA(
          isA<DesktopUpdateException>().having(
            (e) => e.message,
            'message',
            '更新包内容不完整：缺少 data 或 lib 目录',
          ),
        ),
      );

      final noExe = Directory(_join(tempDir.path, 'linux_no_exe'));
      await _mkdir(_join(noExe.path, 'data'));
      await _mkdir(_join(noExe.path, 'lib'));
      await expectLater(
        validateDesktopStagingLayout(
          platform: AppUpdatePlatform.linux,
          stagingDir: noExe,
        ),
        throwsA(
          isA<DesktopUpdateException>().having(
            (e) => e.message,
            'message',
            '更新包内容不完整：缺少 legado_cross',
          ),
        ),
      );
    });

    test('暂存目录不存在与不支持平台', () async {
      await expectLater(
        validateDesktopStagingLayout(
          platform: AppUpdatePlatform.windows,
          stagingDir: Directory(_join(tempDir.path, 'missing')),
        ),
        throwsA(
          isA<DesktopUpdateException>().having(
            (e) => e.message,
            'message',
            '更新暂存目录不存在',
          ),
        ),
      );
      await expectLater(
        validateDesktopStagingLayout(
          platform: AppUpdatePlatform.android,
          stagingDir: tempDir,
        ),
        throwsA(
          isA<DesktopUpdateException>().having(
            (e) => e.message,
            'message',
            '当前平台不支持桌面更新',
          ),
        ),
      );
    });
  });

  // -------------------------------------------------------------------------
  // 脚本生成（纯函数）
  // -------------------------------------------------------------------------
  group('替换脚本生成', () {
    DesktopApplyRequest windowsRequest({String executable = r'C:\Program Files\Legado Cross\legado_cross.exe'}) =>
        DesktopApplyRequest(
          platform: AppUpdatePlatform.windows,
          appPid: 4321,
          stagingDir: r'C:\Users\张 三\AppData\Roaming\legado\app_updates\staging',
          targetPath: r'C:\Program Files\Legado Cross',
          backupDir: r'C:\Users\张 三\AppData\Roaming\legado\app_updates\backup',
          executablePath: executable,
          resultPath:
              r'C:\Users\张 三\AppData\Roaming\legado\app_updates\apply_result.json',
        );

    test('Windows 脚本文本与启动参数', () {
      final request = windowsRequest();
      final scriptPath =
          r'C:\Users\张 三\AppData\Roaming\legado\app_updates\apply_update.ps1';
      final script = buildDesktopApplyScript(
        request: request,
        scriptPath: scriptPath,
      );
      final content = script.scriptContent;
      expect(content, contains('param('));
      expect(content, contains(r'[int]$AppPid'));
      expect(content, contains(r'[string]$StagingDir'));
      expect(content, contains(r'[string]$InstallDir'));
      expect(content, contains(r'[string]$BackupDir'));
      expect(content, contains(r'[string]$Executable'));
      expect(content, contains(r'[string]$ResultPath'));
      expect(content, contains(r'Get-Process -Id $AppPid'));
      expect(content, contains(r'Start-Sleep -Milliseconds $WaitIntervalMs'));
      expect(content, contains(r'$WaitTimeoutSeconds = 60'));
      expect(content, contains(r'$WaitIntervalMs = 250'));
      expect(content, contains('Copy-Item'));
      expect(content, contains('Restore-Backup'));
      expect(content, contains(r'Start-Process -FilePath $Executable'));
      expect(content, contains('ConvertTo-Json -Compress'));
      expect(content, contains(r'status = $Status'));
      expect(content, contains(r'error = $ErrorText'));
      expect(content, contains('at ='));
      expect(content, contains('exit 1'));
      // 回滚失败写入 error；启动失败不回滚、仅记录 warning。
      expect(content, contains('回滚失败：'));
      expect(content, contains(r'$rollbackError'));
      expect(content, contains(r'$launchWarning'));
      expect(content, contains(r'warning = $WarningText'));
      expect(
        content,
        contains(
          r"Write-Result -Status 'success' -ErrorText '' -WarningText $launchWarning",
        ),
      );
      expect(
        content,
        contains(
          r'Remove-Item -LiteralPath $item.FullName -Recurse -Force -ErrorAction Stop',
        ),
      );
      expect(
        content,
        isNot(
          contains(
            r'Remove-Item -LiteralPath $item.FullName -Recurse -Force -ErrorAction SilentlyContinue',
          ),
        ),
      );
      // Start-Process 位于主 try/catch 之后：其失败不会进入 Restore-Backup 回滚分支。
      final rollbackMarkerIndex = content.indexOf('回滚失败：');
      final launchIndex = content.indexOf(r'Start-Process -FilePath $Executable');
      final successWriteIndex = content.indexOf(
        "Write-Result -Status 'success' -ErrorText '' -WarningText \$launchWarning",
      );
      expect(rollbackMarkerIndex, greaterThan(0));
      expect(launchIndex, greaterThan(rollbackMarkerIndex));
      expect(successWriteIndex, greaterThan(launchIndex));

      expect(script.launcherExecutable, 'powershell');
      expect(script.launcherArguments, <String>[
        '-NoProfile',
        '-NonInteractive',
        '-ExecutionPolicy',
        'Bypass',
        '-File',
        scriptPath,
        '-AppPid',
        '4321',
        '-StagingDir',
        request.stagingDir,
        '-InstallDir',
        request.targetPath,
        '-BackupDir',
        request.backupDir,
        '-Executable',
        request.executablePath,
        '-ResultPath',
        request.resultPath,
      ]);
      // 路径只通过参数传递，不写入脚本正文（避免引号/中文/空格注入）。
      for (final path in <String>[
        request.stagingDir,
        request.targetPath,
        request.backupDir,
        request.executablePath,
        request.resultPath,
        scriptPath,
      ]) {
        expect(content.contains(path), isFalse, reason: '脚本正文不应包含路径 $path');
      }
    });

    test('macOS 脚本文本与启动参数', () {
      final request = DesktopApplyRequest(
        platform: AppUpdatePlatform.macos,
        appPid: 123,
        stagingDir:
            '/Users/张 三/Library/Application Support/legado/app_updates/staging',
        targetPath: '/Applications/legado_cross.app',
        backupDir:
            '/Users/张 三/Library/Application Support/legado/app_updates/backup',
        executablePath: '/Applications/legado_cross.app/Contents/MacOS/legado_cross',
        resultPath:
            '/Users/张 三/Library/Application Support/legado/app_updates/apply_result.json',
        stagedAppName: 'legado_cross.app',
      );
      final scriptPath = '/tmp/apply_update.sh';
      final script = buildDesktopApplyScript(
        request: request,
        scriptPath: scriptPath,
      );
      final content = script.scriptContent;
      expect(content, contains('codesign --verify --deep --strict'));
      expect(content, contains('command -v codesign'));
      expect(content, contains('warn: 未找到 codesign'));
      expect(content, contains('xattr -dr com.apple.quarantine'));
      expect(content, contains(r'open "$TARGET_PATH"'));
      expect(content, contains(r'mv "$SOURCE_APP" "$TARGET_PATH"'));
      expect(content, contains(r'mv "$TARGET_PATH" "$BACKUP_DIR/previous"'));
      expect(content, contains('rollback()'));
      expect(content, contains(r'write_result "failed"'));
      expect(content, contains('WAIT_TICKS=240'));
      expect(content, contains('WAIT_INTERVAL_SECONDS=0.25'));
      expect(content, contains(r'kill -0 "$APP_PID"'));
      expect(content, contains('json_escape'));
      expect(content, contains(r'{"status":"%s","error":"%s","at":"%s"}'));
      expect(content, contains('APP_NAME="\${7:-}"'));

      expect(script.launcherExecutable, '/bin/sh');
      expect(script.launcherArguments, <String>[
        scriptPath,
        '123',
        request.stagingDir,
        request.targetPath,
        request.backupDir,
        request.executablePath,
        request.resultPath,
        'legado_cross.app',
      ]);
      for (final path in <String>[
        request.stagingDir,
        request.targetPath,
        request.backupDir,
        request.executablePath,
        request.resultPath,
      ]) {
        expect(content.contains(path), isFalse, reason: '脚本正文不应包含路径 $path');
      }
    });

    test('macOS 未显式给出 stagedAppName 时取 targetPath 的 basename', () {
      final request = DesktopApplyRequest(
        platform: AppUpdatePlatform.macos,
        appPid: 7,
        stagingDir: '/tmp/staging',
        targetPath: '/Applications/Legado Cross.app/',
        backupDir: '/tmp/backup',
        executablePath: '/Applications/Legado Cross.app/Contents/MacOS/legado_cross',
        resultPath: '/tmp/apply_result.json',
      );
      final script = buildDesktopApplyScript(
        request: request,
        scriptPath: '/tmp/apply_update.sh',
      );
      expect(script.launcherArguments.last, 'Legado Cross.app');
      expect(script.launcherArguments, hasLength(8));
    });

    test('Linux 脚本文本与启动参数', () {
      final request = DesktopApplyRequest(
        platform: AppUpdatePlatform.linux,
        appPid: 88,
        stagingDir: '/home/张 三/.local/share/legado/app_updates/staging',
        targetPath: '/home/张 三/应用/legado-cross',
        backupDir: '/home/张 三/.local/share/legado/app_updates/backup',
        executablePath: '/home/张 三/应用/legado-cross/legado_cross',
        resultPath: '/home/张 三/.local/share/legado/app_updates/apply_result.json',
      );
      final scriptPath = '/home/张 三/.local/share/legado/app_updates/apply_update.sh';
      final script = buildDesktopApplyScript(
        request: request,
        scriptPath: scriptPath,
      );
      final content = script.scriptContent;
      expect(content, contains(r'nohup "$EXECUTABLE" >/dev/null 2>&1 &'));
      expect(content, contains(r'cp -R "$STAGING_DIR/." "$TARGET_PATH/"'));
      expect(content, contains(r'cp -R "$TARGET_PATH/." "$BACKUP_DIR/previous/"'));
      expect(content, contains(r'chmod +x "$EXECUTABLE"'));
      expect(content, contains('rollback()'));
      expect(content, contains(r'write_result "failed"'));
      expect(content, contains('WAIT_TICKS=240'));
      expect(content, contains(r'kill -0 "$APP_PID"'));
      expect(content, contains(r'{"status":"%s","error":"%s","at":"%s"}'));

      expect(script.launcherExecutable, '/bin/sh');
      expect(script.launcherArguments, <String>[
        scriptPath,
        '88',
        request.stagingDir,
        request.targetPath,
        request.backupDir,
        request.executablePath,
        request.resultPath,
      ]);
      for (final path in <String>[
        request.stagingDir,
        request.targetPath,
        request.backupDir,
        request.executablePath,
        request.resultPath,
        scriptPath,
      ]) {
        expect(content.contains(path), isFalse, reason: '脚本正文不应包含路径 $path');
      }
    });

    test('Android / iOS 不生成桌面替换脚本', () {
      final request = DesktopApplyRequest(
        platform: AppUpdatePlatform.android,
        appPid: 1,
        stagingDir: '/tmp/staging',
        targetPath: '/tmp/install',
        backupDir: '/tmp/backup',
        executablePath: '/tmp/install/legado_cross',
        resultPath: '/tmp/apply_result.json',
      );
      expect(
        () => buildDesktopApplyScript(request: request, scriptPath: '/tmp/a.sh'),
        throwsA(
          isA<DesktopUpdateException>().having(
            (e) => e.message,
            'message',
            '当前平台不支持桌面更新',
          ),
        ),
      );
    });
  });

  // -------------------------------------------------------------------------
  // 脚本写入与启动
  // -------------------------------------------------------------------------
  group('脚本写入与启动', () {
    test('Windows 脚本以 UTF-8 BOM 写入并自动创建父目录', () async {
      final scriptPath = _join(
        _join(_join(tempDir.path, 'support'), 'app_updates'),
        'apply_update.ps1',
      );
      final request = DesktopApplyRequest(
        platform: AppUpdatePlatform.windows,
        appPid: 5,
        stagingDir: _join(tempDir.path, '暂存 目录'),
        targetPath: _join(tempDir.path, '安装 目录'),
        backupDir: _join(tempDir.path, '备份 目录'),
        executablePath: _join(_join(tempDir.path, '安装 目录'), 'legado_cross.exe'),
        resultPath: _join(
          _join(_join(tempDir.path, 'support'), 'app_updates'),
          'apply_result.json',
        ),
      );
      final script = await writeDesktopApplyScript(
        request: request,
        scriptPath: scriptPath,
      );
      final bytes = await File(scriptPath).readAsBytes();
      expect(bytes.sublist(0, 3), <int>[0xEF, 0xBB, 0xBF]);
      expect(utf8.decode(bytes.sublist(3)), script.scriptContent);
      expect(script.launcherArguments, contains(request.stagingDir));
    });

    test('macOS / Linux 脚本以无 BOM 的 UTF-8 写入', () async {
      for (final platform in <AppUpdatePlatform>[
        AppUpdatePlatform.macos,
        AppUpdatePlatform.linux,
      ]) {
        final scriptPath = _join(
          _join(tempDir.path, platform.name),
          'apply_update.sh',
        );
        final request = DesktopApplyRequest(
          platform: platform,
          appPid: 6,
          stagingDir: '/tmp/staging',
          targetPath: platform == AppUpdatePlatform.macos
              ? '/Applications/legado_cross.app'
              : '/opt/legado',
          backupDir: '/tmp/backup',
          executablePath: '/tmp/install/legado_cross',
          resultPath: '/tmp/apply_result.json',
        );
        final script = await writeDesktopApplyScript(
          request: request,
          scriptPath: scriptPath,
        );
        final bytes = await File(scriptPath).readAsBytes();
        expect(bytes.sublist(0, 3), isNot(<int>[0xEF, 0xBB, 0xBF]));
        expect(await File(scriptPath).readAsString(), script.scriptContent);
        expect(script.scriptContent, startsWith('#!/bin/sh'));
      }
    });

    test('脚本路径不可写时抛中文异常', () async {
      final directoryPath = _join(tempDir.path, 'not_a_file');
      await _mkdir(directoryPath);
      final request = DesktopApplyRequest(
        platform: AppUpdatePlatform.linux,
        appPid: 9,
        stagingDir: '/tmp/staging',
        targetPath: '/opt/legado',
        backupDir: '/tmp/backup',
        executablePath: '/opt/legado/legado_cross',
        resultPath: '/tmp/apply_result.json',
      );
      await expectLater(
        writeDesktopApplyScript(request: request, scriptPath: directoryPath),
        throwsA(
          isA<DesktopUpdateException>().having(
            (e) => e.message,
            'message',
            '无法写入更新脚本',
          ),
        ),
      );
    });

    test('startApplyScript 用分离启动器与完整参数启动', () async {
      final request = DesktopApplyRequest(
        platform: AppUpdatePlatform.linux,
        appPid: 77,
        stagingDir: '/tmp/暂存 目录',
        targetPath: '/opt/legado',
        backupDir: '/tmp/backup',
        executablePath: '/opt/legado/legado_cross',
        resultPath: '/tmp/apply_result.json',
      );
      final script = buildDesktopApplyScript(
        request: request,
        scriptPath: '/tmp/apply_update.sh',
      );
      String? startedExecutable;
      List<String>? startedArguments;
      await startApplyScript(
        script,
        starter: (executable, arguments) async {
          startedExecutable = executable;
          startedArguments = arguments;
        },
      );
      expect(startedExecutable, '/bin/sh');
      expect(startedArguments, script.launcherArguments);
    });

    test('启动失败时抛中文异常', () async {
      final request = DesktopApplyRequest(
        platform: AppUpdatePlatform.linux,
        appPid: 78,
        stagingDir: '/tmp/staging',
        targetPath: '/opt/legado',
        backupDir: '/tmp/backup',
        executablePath: '/opt/legado/legado_cross',
        resultPath: '/tmp/apply_result.json',
      );
      final script = buildDesktopApplyScript(
        request: request,
        scriptPath: '/tmp/apply_update.sh',
      );
      await expectLater(
        startApplyScript(
          script,
          starter: (executable, arguments) async {
            throw ProcessException(executable, arguments, 'spawn failed');
          },
        ),
        throwsA(
          isA<DesktopUpdateException>().having(
            (e) => e.message,
            'message',
            '无法启动更新替换程序',
          ),
        ),
      );
    });

    test('startDesktopApply 写入脚本并启动', () async {
      final scriptPath = _join(tempDir.path, 'apply_update.ps1');
      final request = DesktopApplyRequest(
        platform: AppUpdatePlatform.windows,
        appPid: 11,
        stagingDir: _join(tempDir.path, 'staging'),
        targetPath: _join(tempDir.path, 'install'),
        backupDir: _join(tempDir.path, 'backup'),
        executablePath: _join(_join(tempDir.path, 'install'), 'legado_cross.exe'),
        resultPath: _join(tempDir.path, 'apply_result.json'),
      );
      var started = false;
      final script = await startDesktopApply(
        request: request,
        scriptPath: scriptPath,
        starter: (executable, arguments) async {
          started = true;
          expect(executable, 'powershell');
          expect(arguments, contains('-File'));
          expect(arguments, contains(scriptPath));
        },
      );
      expect(started, isTrue);
      expect(await File(scriptPath).exists(), isTrue);
      expect(script.launcherExecutable, 'powershell');
    });
  });

  // -------------------------------------------------------------------------
  // 结果读取与清理
  // -------------------------------------------------------------------------
  group('结果读取与清理', () {
    test('路径约定：<support>/app_updates/...', () {
      final sep = Platform.pathSeparator;
      expect(
        desktopUpdateRootPath(tempDir),
        '${tempDir.path}${sep}app_updates',
      );
      expect(
        desktopUpdateStagingPath(tempDir),
        '${tempDir.path}${sep}app_updates${sep}staging',
      );
      expect(
        desktopUpdateBackupPath(tempDir),
        '${tempDir.path}${sep}app_updates${sep}backup',
      );
      expect(
        desktopApplyResultPath(tempDir),
        '${tempDir.path}${sep}app_updates${sep}apply_result.json',
      );
      expect(
        desktopApplyScriptPath(tempDir, platform: AppUpdatePlatform.windows),
        '${tempDir.path}${sep}app_updates${sep}apply_update.ps1',
      );
      expect(
        desktopApplyScriptPath(tempDir, platform: AppUpdatePlatform.macos),
        '${tempDir.path}${sep}app_updates${sep}apply_update.sh',
      );
      expect(
        desktopApplyScriptPath(tempDir, platform: AppUpdatePlatform.linux),
        '${tempDir.path}${sep}app_updates${sep}apply_update.sh',
      );
    });

    test('读取成功结果', () async {
      final path = desktopApplyResultPath(tempDir);
      await _writeFile(
        path,
        '{"status":"success","error":"","at":"2027-01-01T01:02:03.456Z"}',
      );
      final result = await readApplyResult(tempDir);
      expect(result, isNotNull);
      expect(result!.status, desktopApplySuccessStatus);
      expect(result.isSuccess, isTrue);
      expect(result.isFailure, isFalse);
      expect(result.error, isEmpty);
      expect(result.warning, isEmpty);
      expect(result.at, DateTime.utc(2027, 1, 1, 1, 2, 3, 456));
    });

    test('读取成功结果中的 warning 字段', () async {
      final path = desktopApplyResultPath(tempDir);
      final payload = jsonEncode(<String, Object?>{
        'status': 'success',
        'error': '',
        'warning': '新版本已替换，但启动失败：拒绝访问',
        'at': '2027-01-01T01:02:03.456Z',
      });
      await _writeFile(path, payload);
      final result = await readApplyResult(tempDir);
      expect(result, isNotNull);
      expect(result!.isSuccess, isTrue);
      expect(result.error, isEmpty);
      expect(result.warning, '新版本已替换，但启动失败：拒绝访问');
    });

    test('读取失败结果与 BOM 前缀', () async {
      final path = desktopApplyResultPath(tempDir);
      final payload = jsonEncode(<String, Object?>{
        'status': 'failed',
        'error': '无法替换应用：文件被占用',
        'at': '2027-01-01T02:00:00Z',
      });
      await _writeFile(path, '\uFEFF$payload');
      final result = await readApplyResult(tempDir);
      expect(result, isNotNull);
      expect(result!.isFailure, isTrue);
      expect(result.error, '无法替换应用：文件被占用');
      expect(result.at, DateTime.utc(2027, 1, 1, 2));
    });

    test('结果缺失或损坏时返回 null', () async {
      expect(await readApplyResult(tempDir), isNull);

      final path = desktopApplyResultPath(tempDir);
      await _writeFile(path, '{oops');
      expect(await readApplyResult(tempDir), isNull);

      await _writeFile(path, '[]');
      expect(await readApplyResult(tempDir), isNull);

      await _writeFile(path, '{"error":"x"}');
      expect(await readApplyResult(tempDir), isNull);

      await _writeFile(path, '{"status":""}');
      expect(await readApplyResult(tempDir), isNull);
    });

    test('clearApplyResult 删除结果与 .tmp 残留', () async {
      final path = desktopApplyResultPath(tempDir);
      await _writeFile(path, '{"status":"success","error":"","at":null}');
      await _writeFile('$path.tmp', 'partial');
      await clearApplyResult(tempDir);
      expect(await File(path).exists(), isFalse);
      expect(await File('$path.tmp').exists(), isFalse);
      // 缺失时为空操作。
      await clearApplyResult(tempDir);
    });

    test('清理暂存目录与备份目录', () async {
      final staging = Directory(desktopUpdateStagingPath(tempDir));
      final backup = Directory(desktopUpdateBackupPath(tempDir));
      await _writeFile(_join(staging.path, 'a.txt'), 'a');
      await _writeFile(_join(backup.path, 'b.txt'), 'b');
      await cleanupDesktopUpdateStaging(tempDir);
      expect(await staging.exists(), isFalse);
      expect(await backup.exists(), isTrue);
      await cleanupDesktopUpdateBackup(tempDir);
      expect(await backup.exists(), isFalse);
      // 缺失时为空操作。
      await cleanupDesktopUpdateWorkDirs(tempDir);
      await deleteDesktopUpdateDirectory(_join(tempDir.path, 'missing'));
    });
  });

  // -------------------------------------------------------------------------
  // Windows PowerShell 助手实跑（仅 Windows 主机）
  // -------------------------------------------------------------------------
  group('Windows PowerShell 助手实跑', () {
    Future<int> deadPid() async {
      final process = await Process.start('cmd', <String>['/c', 'exit', '0']);
      final pid = process.pid;
      await process.exitCode;
      return pid;
    }

    Future<DesktopApplyResult?> waitForApplyResult(
      Directory support, {
      Duration timeout = const Duration(seconds: 60),
    }) async {
      final deadline = DateTime.now().add(timeout);
      while (DateTime.now().isBefore(deadline)) {
        final result = await readApplyResult(support);
        if (result != null) return result;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      return null;
    }

    String harmlessExecutable() {
      final systemRoot = Platform.environment['SystemRoot'] ?? r'C:\Windows';
      return _join(_join(systemRoot, 'System32'), 'hostname.exe');
    }

    Future<Directory> createStaging(Directory root) async {
      final staging = Directory(_join(root.path, '暂存 目录'));
      await _writeFile(_join(staging.path, 'legado_cross.exe'), 'new-exe');
      await _writeFile(
        _join(
          _join(_join(staging.path, 'data'), 'flutter_assets'),
          'AssetManifest.bin',
        ),
        'manifest',
      );
      await _writeFile(_join(staging.path, 'new_only.txt'), 'new');
      return staging;
    }

    Future<Directory> createInstall(Directory root) async {
      final install = Directory(_join(root.path, '安装 目录'));
      await _writeFile(_join(install.path, 'old_only.txt'), 'old');
      await _writeFile(_join(install.path, 'legado_cross.exe'), 'old-exe');
      return install;
    }

    test(
      '成功路径：备份旧目录、复制新文件、写 success 结果并启动新程序',
      () async {
        final support = Directory(_join(tempDir.path, 'support'));
        final staging = await createStaging(tempDir);
        final install = await createInstall(tempDir);
        final backup = Directory(_join(tempDir.path, '备份 目录'));
        final launcher = harmlessExecutable();
        expect(await File(launcher).exists(), isTrue, reason: '缺少 $launcher');

        final request = DesktopApplyRequest(
          platform: AppUpdatePlatform.windows,
          appPid: await deadPid(),
          stagingDir: staging.path,
          targetPath: install.path,
          backupDir: backup.path,
          executablePath: launcher,
          resultPath: desktopApplyResultPath(support),
        );
        final scriptPath = desktopApplyScriptPath(
          support,
          platform: AppUpdatePlatform.windows,
        );
        await startDesktopApply(request: request, scriptPath: scriptPath);

        final result = await waitForApplyResult(support);
        expect(result, isNotNull, reason: '脚本未在超时内写出 apply_result.json');
        expect(result!.status, desktopApplySuccessStatus);
        expect(result.error, isEmpty);
        expect(result.warning, isEmpty);
        expect(result.at, isNotNull);

        expect(await File(_join(install.path, 'new_only.txt')).exists(), isTrue);
        expect(
          await File(_join(install.path, 'legado_cross.exe')).readAsString(),
          'new-exe',
        );
        expect(
          await File(
            _join(
              _join(_join(install.path, 'data'), 'flutter_assets'),
              'AssetManifest.bin',
            ),
          ).exists(),
          isTrue,
        );
        // 复制覆盖不删除旧目录中未冲突的旧文件。
        expect(await File(_join(install.path, 'old_only.txt')).exists(), isTrue);
        // 备份目录保留替换前的旧内容。
        expect(await File(_join(backup.path, 'old_only.txt')).exists(), isTrue);
        expect(
          await File(_join(backup.path, 'legado_cross.exe')).readAsString(),
          'old-exe',
        );
      },
      skip: Platform.isWindows ? false : '仅 Windows 主机可执行 PowerShell 助手',
    );

    test(
      '失败路径：新版本可执行文件缺失时回滚安装目录并写 failed 结果',
      () async {
        final support = Directory(_join(tempDir.path, 'support'));
        final staging = await createStaging(tempDir);
        final install = await createInstall(tempDir);
        final backup = Directory(_join(tempDir.path, '备份 目录'));

        final request = DesktopApplyRequest(
          platform: AppUpdatePlatform.windows,
          appPid: await deadPid(),
          stagingDir: staging.path,
          targetPath: install.path,
          backupDir: backup.path,
          executablePath: _join(tempDir.path, '不存在的程序.exe'),
          resultPath: desktopApplyResultPath(support),
        );
        final scriptPath = desktopApplyScriptPath(
          support,
          platform: AppUpdatePlatform.windows,
        );
        await startDesktopApply(request: request, scriptPath: scriptPath);

        final result = await waitForApplyResult(support);
        expect(result, isNotNull, reason: '脚本未在超时内写出 apply_result.json');
        expect(result!.status, desktopApplyFailedStatus);
        expect(result.error, isNotEmpty);
        expect(result.error, contains('未找到新版本可执行文件'));
        expect(result.warning, isEmpty);

        // 回滚后安装目录恢复为替换前内容。
        expect(
          await File(_join(install.path, 'legado_cross.exe')).readAsString(),
          'old-exe',
        );
        expect(await File(_join(install.path, 'old_only.txt')).exists(), isTrue);
        expect(await File(_join(install.path, 'new_only.txt')).exists(), isFalse);
        expect(
          await Directory(
            _join(_join(install.path, 'data'), 'flutter_assets'),
          ).exists(),
          isFalse,
        );
        // 备份仍保留旧内容。
        expect(
          await File(_join(backup.path, 'legado_cross.exe')).readAsString(),
          'old-exe',
        );
      },
      skip: Platform.isWindows ? false : '仅 Windows 主机可执行 PowerShell 助手',
    );

    test(
      '默认启动器消费子进程输出：脚本大量输出不阻塞并完成',
      () async {
        final scriptPath = _join(tempDir.path, 'noisy.ps1');
        final markerPath = _join(tempDir.path, 'marker.txt');
        final content =
            "for (\$i = 0; \$i -lt 6000; \$i++) { Write-Output ('x' * 200) }\n"
            "Set-Content -LiteralPath '$markerPath' -Value 'done'\n";
        await File(scriptPath).writeAsBytes(<int>[
          0xEF,
          0xBB,
          0xBF,
          ...utf8.encode(content),
        ], flush: true);
        final script = DesktopApplyScript(
          platform: AppUpdatePlatform.windows,
          scriptPath: scriptPath,
          scriptContent: content,
          launcherExecutable: 'powershell',
          launcherArguments: <String>[
            '-NoProfile',
            '-NonInteractive',
            '-ExecutionPolicy',
            'Bypass',
            '-File',
            scriptPath,
          ],
        );
        await startApplyScript(script);
        final deadline = DateTime.now().add(const Duration(seconds: 30));
        while (DateTime.now().isBefore(deadline)) {
          if (await File(markerPath).exists()) break;
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        expect(
          await File(markerPath).exists(),
          isTrue,
          reason: '子进程输出未被消费导致脚本阻塞',
        );
      },
      skip: Platform.isWindows ? false : '仅 Windows 主机可执行 PowerShell 脚本',
    );

    test(
      '等待进程退出：脚本等到 AppPid 退出后才写结果',
      () async {
        final support = Directory(_join(tempDir.path, 'support'));
        final staging = await createStaging(tempDir);
        final install = await createInstall(tempDir);
        final backup = Directory(_join(tempDir.path, '备份 目录'));

        final alive = await Process.start('powershell', <String>[
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          'Start-Sleep -Milliseconds 2000',
        ]);
        final request = DesktopApplyRequest(
          platform: AppUpdatePlatform.windows,
          appPid: alive.pid,
          stagingDir: staging.path,
          targetPath: install.path,
          backupDir: backup.path,
          executablePath: harmlessExecutable(),
          resultPath: desktopApplyResultPath(support),
        );
        final scriptPath = desktopApplyScriptPath(
          support,
          platform: AppUpdatePlatform.windows,
        );
        await startDesktopApply(request: request, scriptPath: scriptPath);
        await alive.exitCode;
        final exitedAt = DateTime.now().toUtc();

        final result = await waitForApplyResult(support);
        expect(result, isNotNull, reason: '脚本未在超时内写出 apply_result.json');
        expect(result!.status, desktopApplySuccessStatus);
        expect(result.at, isNotNull);
        expect(
          result.at!.isBefore(exitedAt.subtract(const Duration(seconds: 1))),
          isFalse,
          reason: '结果时间早于目标进程退出时间，说明脚本没有等待 AppPid 退出',
        );
        expect(await File(_join(install.path, 'new_only.txt')).exists(), isTrue);
      },
      skip: Platform.isWindows ? false : '仅 Windows 主机可执行 PowerShell 助手',
    );
  });
}
