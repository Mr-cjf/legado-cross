import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/agent_host/agent_host_errors.dart';
import 'package:legado_cross/services/agent_host/android_dsh_dependencies.dart';

String _sri(String seed) =>
    'sha512-${base64.encode(sha512.convert(utf8.encode(seed)).bytes)}';

Map<String, dynamic> _pkg({
  required String path,
  required String name,
  String version = '1.0.0',
  String? uri,
  String? integrity,
}) {
  final unscoped = name.startsWith('@')
      ? name.substring(name.indexOf('/') + 1)
      : name;
  return <String, dynamic>{
    'path': path,
    'name': name,
    'version': version,
    'uri': uri ?? 'https://registry.npmjs.org/$name/-/$unscoped-$version.tgz',
    'integrity': integrity ?? _sri('$name@$version'),
  };
}

final class _InstallCall {
  _InstallCall({
    required this.packageName,
    required this.version,
    required this.uri,
    required this.integrity,
    required this.destination,
    required this.destinationExistedBefore,
    required this.parentExistedBefore,
  });

  final String packageName;
  final String version;
  final Uri uri;
  final String integrity;
  final Directory destination;
  final bool destinationExistedBefore;
  final bool parentExistedBefore;
}

Future<void> _writePackage(_InstallCall call) async {
  final directory = Directory(call.destination.path);
  await directory.create(recursive: true);
  final separator = Platform.pathSeparator;
  await File('${directory.path}${separator}package.json').writeAsString(
    jsonEncode(<String, String>{
      'name': call.packageName,
      'version': call.version,
    }),
  );
  await File(
    '${directory.path}${separator}LICENSE',
  ).writeAsString('MIT License\n');
}

final class _FakeInstaller {
  _FakeInstaller({this.behavior});

  final Future<void> Function(_InstallCall call)? behavior;
  final List<_InstallCall> calls = <_InstallCall>[];
  final List<String> events = <String>[];
  int active = 0;
  int maxActive = 0;

  Future<void> install({
    required String packageName,
    required String version,
    required Uri uri,
    required String integrity,
    required Directory destination,
    void Function(int received, int? total)? onProgress,
  }) async {
    final call = _InstallCall(
      packageName: packageName,
      version: version,
      uri: uri,
      integrity: integrity,
      destination: destination,
      destinationExistedBefore:
          FileSystemEntity.typeSync(destination.path, followLinks: false) !=
          FileSystemEntityType.notFound,
      parentExistedBefore: destination.parent.existsSync(),
    );
    calls.add(call);
    active++;
    if (active > maxActive) maxActive = active;
    events.add('start:$packageName');
    try {
      if (behavior != null) {
        await behavior!(call);
      } else {
        await _writePackage(call);
      }
    } finally {
      active--;
      events.add('end:$packageName');
    }
  }
}

void main() {
  late Directory tempDir;
  late Directory root;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp(
      'android_dsh_dependencies_test_',
    );
    root = Directory('${tempDir.path}${Platform.pathSeparator}root');
    await root.create();
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  String at(String relative) =>
      '${root.path}${Platform.pathSeparator}'
      '${relative.replaceAll('/', Platform.pathSeparator)}';

  Future<void> expectHostError(
    Future<void> Function() action, {
    String? messageContains,
  }) async {
    try {
      await action();
    } on AgentHostException catch (error) {
      expect(
        error.code,
        AgentHostErrorCode.invalidArgument,
        reason: error.message,
      );
      if (messageContains != null) {
        expect(
          error.message.toLowerCase(),
          contains(messageContains.toLowerCase()),
        );
      }
      return;
    }
    fail('expected AgentHostException(invalidArgument) but install succeeded');
  }

  Future<void> expectInvalid(
    _FakeInstaller fake,
    List<dynamic> packages, {
    String? messageContains,
  }) async {
    final deps = AndroidDshDependencies(
      packageInstaller: fake.install,
      retryDelay: Duration.zero,
    );
    await expectHostError(
      () => deps.install(root: root, packages: packages),
      messageContains: messageContains,
    );
    expect(fake.calls, isEmpty);
  }

  group('成功安装', () {
    test('scoped 与 nested 包按父包深度安装，保留许可证且不改主包本体', () async {
      final mainDir = Directory(at('node_modules/@deepseek-ai/dsh'));
      await mainDir.create(recursive: true);
      final mainPackageJson = File(
        '${mainDir.path}${Platform.pathSeparator}package.json',
      );
      const mainContent = '{"name":"@deepseek-ai/dsh","version":"0.3.0-rc.4"}';
      await mainPackageJson.writeAsString(mainContent);

      final fake = _FakeInstaller();
      final deps = AndroidDshDependencies(
        packageInstaller: fake.install,
        retryDelay: Duration.zero,
      );
      final progress = <(int, int)>[];

      final packages = <dynamic>[
        _pkg(
          path: 'node_modules/@deepseek-ai/dsh/node_modules/nested',
          name: 'nested',
          version: '2.0.0',
        ),
        _pkg(
          path: 'node_modules/@scope/pkg',
          name: '@scope/pkg',
          version: '1.2.3',
        ),
        _pkg(path: 'node_modules/bar', name: 'bar', version: '0.1.0'),
        _pkg(
          path: 'node_modules/bar/node_modules/deep',
          name: 'deep',
          version: '3.0.0',
        ),
      ];

      await deps.install(
        root: root,
        packages: packages,
        onProgress: (completed, total) => progress.add((completed, total)),
      );

      expect(fake.calls, hasLength(4));
      for (final call in fake.calls) {
        expect(call.destinationExistedBefore, isFalse);
        expect(call.parentExistedBefore, isTrue);
      }

      // 深度 1 的两个包全部结束后才开始深度 2 的 nested 包。
      final nestedStart = fake.events.indexOf('start:nested');
      expect(nestedStart, greaterThanOrEqualTo(0));
      for (final event in <String>['end:@scope/pkg', 'end:bar']) {
        expect(fake.events.indexOf(event), lessThan(nestedStart));
      }
      final deepStart = fake.events.indexOf('start:deep');
      expect(deepStart, greaterThanOrEqualTo(0));
      for (final event in <String>['end:@scope/pkg', 'end:bar']) {
        expect(fake.events.indexOf(event), lessThan(deepStart));
      }
      expect(fake.events, contains('end:nested'));
      expect(fake.events, contains('end:deep'));

      // 参数正确传递。
      final scopedCall = fake.calls.firstWhere(
        (call) => call.packageName == '@scope/pkg',
      );
      expect(scopedCall.version, '1.2.3');
      expect(
        scopedCall.uri.toString(),
        'https://registry.npmjs.org/@scope/pkg/-/pkg-1.2.3.tgz',
      );
      expect(scopedCall.integrity, _sri('@scope/pkg@1.2.3'));
      expect(scopedCall.destination.path, at('node_modules/@scope/pkg'));

      // 真实磁盘结果与许可证保留。
      for (final relative in <String>[
        'node_modules/@scope/pkg',
        'node_modules/bar',
        'node_modules/bar/node_modules/deep',
        'node_modules/@deepseek-ai/dsh/node_modules/nested',
      ]) {
        final directory = Directory(at(relative));
        expect(await directory.exists(), isTrue, reason: relative);
        final packageJson =
            jsonDecode(
                  await File(
                    '${directory.path}${Platform.pathSeparator}package.json',
                  ).readAsString(),
                )
                as Map<String, dynamic>;
        expect(packageJson['name'], isNotNull);
        expect(
          await File(
            '${directory.path}${Platform.pathSeparator}LICENSE',
          ).readAsString(),
          'MIT License\n',
        );
      }

      // 主包本体未被改动，仅新增 nested 依赖目录。
      expect(await mainPackageJson.readAsString(), mainContent);
      final mainEntries = mainDir
          .listSync()
          .map((entity) => entity.path.split(Platform.pathSeparator).last)
          .toSet();
      expect(mainEntries, <String>{'package.json', 'node_modules'});

      // 进度单调且覆盖首尾。
      expect(progress.first, (0, 4));
      expect(progress.last, (4, 4));
      expect(progress.map((entry) => entry.$1).toList(), <int>[0, 1, 2, 3, 4]);
    });

    test('支持磁盘上已安装的父包（不改父包文件）', () async {
      final parentDir = Directory(at('node_modules/parent'));
      await parentDir.create(recursive: true);
      final marker = File('${parentDir.path}${Platform.pathSeparator}index.js');
      await marker.writeAsString('parent-marker');

      final fake = _FakeInstaller();
      final deps = AndroidDshDependencies(
        packageInstaller: fake.install,
        retryDelay: Duration.zero,
      );
      await deps.install(
        root: root,
        packages: <dynamic>[
          _pkg(path: 'node_modules/parent/node_modules/child', name: 'child'),
        ],
      );

      expect(fake.calls.single.parentExistedBefore, isTrue);
      expect(await marker.readAsString(), 'parent-marker');
      expect(
        await Directory(at('node_modules/parent/node_modules/child')).exists(),
        isTrue,
      );
    });

    test('空列表为无操作且不回调进度', () async {
      final fake = _FakeInstaller();
      final deps = AndroidDshDependencies(
        packageInstaller: fake.install,
        retryDelay: Duration.zero,
      );
      final progress = <(int, int)>[];
      await deps.install(
        root: root,
        packages: const <dynamic>[],
        onProgress: (completed, total) => progress.add((completed, total)),
      );
      expect(fake.calls, isEmpty);
      expect(progress, isEmpty);
      expect(root.listSync(), isEmpty);
    });

    test('默认并发位于 5-8 且完成全部安装', () async {
      final fake = _FakeInstaller(
        behavior: (call) async {
          await Future<void>.delayed(const Duration(milliseconds: 80));
          await _writePackage(call);
        },
      );
      final deps = AndroidDshDependencies(
        packageInstaller: fake.install,
        retryDelay: Duration.zero,
      );
      final packages = <dynamic>[
        for (var i = 0; i < 12; i++)
          _pkg(path: 'node_modules/pkg$i', name: 'pkg$i'),
      ];
      await deps.install(root: root, packages: packages);
      expect(fake.calls, hasLength(12));
      expect(fake.maxActive, inInclusiveRange(5, 8));
    });

    test('并发上限可配置且不超过设定值', () async {
      final gate = Completer<void>();
      final fiveStarted = Completer<void>();
      var started = 0;
      final fake = _FakeInstaller(
        behavior: (call) async {
          started++;
          if (started == 5 && !fiveStarted.isCompleted) {
            fiveStarted.complete();
          }
          await gate.future;
          await _writePackage(call);
        },
      );
      final deps = AndroidDshDependencies(
        packageInstaller: fake.install,
        maxConcurrency: 5,
        retryDelay: Duration.zero,
      );
      final packages = <dynamic>[
        for (var i = 0; i < 7; i++)
          _pkg(path: 'node_modules/pkg$i', name: 'pkg$i'),
      ];
      final future = deps.install(root: root, packages: packages);
      await fiveStarted.future.timeout(const Duration(seconds: 5));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final startedBeforeRelease = started;
      final maxBeforeRelease = fake.maxActive;
      gate.complete();
      await future;
      expect(startedBeforeRelease, 5);
      expect(maxBeforeRelease, 5);
      expect(fake.maxActive, 5);
      expect(fake.calls, hasLength(7));
    });
  });

  group('输入校验', () {
    test('拒绝非官方源 uri', () async {
      final cases = <String, String>{
        'http scheme': 'http://registry.npmjs.org/foo/-/foo-1.0.0.tgz',
        'other host': 'https://evil.example/foo/-/foo-1.0.0.tgz',
        'host suffix':
            'https://registry.npmjs.org.evil.example/foo/-/foo-1.0.0.tgz',
        'user info':
            'https://user:pass@registry.npmjs.org/foo/-/foo-1.0.0.tgz',
        'query': 'https://registry.npmjs.org/foo/-/foo-1.0.0.tgz?x=1',
        'fragment': 'https://registry.npmjs.org/foo/-/foo-1.0.0.tgz#x',
        'non-default port':
            'https://registry.npmjs.org:444/foo/-/foo-1.0.0.tgz',
        'wrong tarball name':
            'https://registry.npmjs.org/foo/-/bar-1.0.0.tgz',
        'trailing slash': 'https://registry.npmjs.org/foo/-/foo-1.0.0.tgz/',
        'control char': 'https://registry.npmjs.org/foo/-/foo-1.0.0.tgz\n',
        'empty': '',
      };
      for (final entry in cases.entries) {
        await expectInvalid(
          _FakeInstaller(),
          <dynamic>[
            _pkg(path: 'node_modules/foo', name: 'foo', uri: entry.value),
          ],
          messageContains: entry.key == 'empty' ? 'uri' : 'uri',
        );
      }

      // scoped 包必须使用带 scope 的官方链接。
      await expectInvalid(
        _FakeInstaller(),
        <dynamic>[
          _pkg(
            path: 'node_modules/@scope/pkg',
            name: '@scope/pkg',
            uri: 'https://registry.npmjs.org/pkg/-/pkg-1.0.0.tgz',
          ),
        ],
        messageContains: 'uri',
      );
      expect(root.listSync(), isEmpty);
    });

    test('拒绝非法目录路径', () async {
      final cases = <String, Map<String, dynamic>>{
        'absolute': _pkg(path: '/node_modules/foo', name: 'foo'),
        'drive prefix': _pkg(path: 'C:/node_modules/foo', name: 'foo'),
        'traversal': _pkg(path: 'node_modules/../foo', name: 'foo'),
        'dot segment': _pkg(path: 'node_modules/./foo', name: 'foo'),
        'backslash': _pkg(path: 'node_modules\\foo', name: 'foo'),
        'double slash': _pkg(path: 'node_modules//foo', name: 'foo'),
        'extra segment': _pkg(path: 'node_modules/foo/bar', name: 'bar'),
        'missing prefix': _pkg(path: 'foo/node_modules/bar', name: 'bar'),
        'only node_modules': _pkg(path: 'node_modules', name: 'node_modules'),
        'trailing node_modules': _pkg(
          path: 'node_modules/foo/node_modules',
          name: 'foo',
        ),
        'incomplete scope': _pkg(path: 'node_modules/@scope', name: '@scope'),
        'trailing slash': _pkg(path: 'node_modules/foo/', name: 'foo'),
        'control char': _pkg(path: 'node_modules/foo\u0001', name: 'foo\u0001'),
        'reserved name': _pkg(path: 'node_modules/CON', name: 'CON'),
        'uppercase': _pkg(path: 'node_modules/Foo', name: 'Foo'),
        'trailing dot': _pkg(path: 'node_modules/foo.', name: 'foo.'),
        'leading space': _pkg(path: 'node_modules/ foo', name: ' foo'),
        'illegal char': _pkg(path: 'node_modules/fo:o', name: 'fo:o'),
        'double dot name': _pkg(path: 'node_modules/foo..bar', name: 'foo..bar'),
        'overlong segment': _pkg(
          path: 'node_modules/${'a' * 256}',
          name: 'a' * 256,
        ),
        'overlong path': _pkg(
          path: List<String>.generate(
            30,
            (_) => 'node_modules/${'a' * 30}',
          ).join('/'),
          name: 'a' * 30,
        ),
      };
      for (final entry in cases.entries) {
        final fake = _FakeInstaller();
        await expectInvalid(fake, <dynamic>[entry.value], messageContains: 'path');
        expect(root.listSync(), isEmpty, reason: entry.key);
      }
    });

    test('拒绝 name 与 path 末包名不一致或字段非法', () async {
      await expectInvalid(
        _FakeInstaller(),
        <dynamic>[_pkg(path: 'node_modules/foo', name: 'bar')],
        messageContains: 'name',
      );
      await expectInvalid(
        _FakeInstaller(),
        <dynamic>[_pkg(path: 'node_modules/@scope/foo', name: 'foo')],
        messageContains: 'name',
      );
      await expectInvalid(
        _FakeInstaller(),
        <dynamic>['not-a-map'],
        messageContains: 'object',
      );
      await expectInvalid(
        _FakeInstaller(),
        <dynamic>[null],
        messageContains: 'object',
      );
      final missing = _pkg(path: 'node_modules/foo', name: 'foo')
        ..remove('uri');
      await expectInvalid(
        _FakeInstaller(),
        <dynamic>[missing],
        messageContains: 'uri',
      );
      final wrongType = _pkg(path: 'node_modules/foo', name: 'foo')
        ..['version'] = 1;
      await expectInvalid(
        _FakeInstaller(),
        <dynamic>[wrongType],
        messageContains: 'version',
      );
      final emptyName = _pkg(path: 'node_modules/foo', name: 'foo')
        ..['name'] = '';
      await expectInvalid(
        _FakeInstaller(),
        <dynamic>[emptyName],
        messageContains: 'name',
      );
    });

    test('拒绝非法版本与 integrity', () async {
      for (final version in <String>[
        '1.0',
        'v1.0.0',
        '01.0.0',
        '1.0.0-',
        '1.0.0+',
        '1.0.0\n',
      ]) {
        await expectInvalid(
          _FakeInstaller(),
          <dynamic>[
            _pkg(path: 'node_modules/foo', name: 'foo', version: version),
          ],
          messageContains: 'version',
        );
      }

      final zeros = base64.encode(List<int>.filled(64, 0));
      final badIntegrity = <String>[
        'sha256-${base64.encode(sha512.convert(utf8.encode('x')).bytes)}',
        'sha512-abc',
        'sha512-${base64.encode(List<int>.filled(32, 0))}',
        'sha512-${zeros.substring(0, 85)}B==',
        ' ${_sri('foo@1.0.0')}',
        '${_sri('foo@1.0.0')} ${_sri('foo@1.0.0')}',
        'sha512-${'A' * 87}=',
      ];
      for (final integrity in badIntegrity) {
        await expectInvalid(
          _FakeInstaller(),
          <dynamic>[
            _pkg(path: 'node_modules/foo', name: 'foo', integrity: integrity),
          ],
          messageContains: 'integrity',
        );
      }
    });

    test('拒绝重复路径与主包路径', () async {
      await expectInvalid(
        _FakeInstaller(),
        <dynamic>[
          _pkg(path: 'node_modules/foo', name: 'foo'),
          _pkg(path: 'node_modules/foo', name: 'foo', version: '1.0.1'),
        ],
        messageContains: 'duplicate',
      );

      final mainDir = Directory(at('node_modules/@deepseek-ai/dsh'));
      await mainDir.create(recursive: true);
      await expectInvalid(
        _FakeInstaller(),
        <dynamic>[
          _pkg(
            path: 'node_modules/@deepseek-ai/dsh',
            name: '@deepseek-ai/dsh',
            version: '0.3.0-rc.4',
          ),
        ],
        messageContains: 'main package',
      );
      expect(mainDir.existsSync(), isTrue);
      expect(mainDir.listSync(), isEmpty);
    });

    test('拒绝父包未安装的 nested 路径（含未安装的主包）', () async {
      await expectInvalid(
        _FakeInstaller(),
        <dynamic>[
          _pkg(path: 'node_modules/missing/node_modules/child', name: 'child'),
        ],
        messageContains: 'parent package',
      );
      await expectInvalid(
        _FakeInstaller(),
        <dynamic>[
          _pkg(
            path: 'node_modules/@deepseek-ai/dsh/node_modules/child',
            name: 'child',
          ),
        ],
        messageContains: 'parent package',
      );
      expect(root.listSync(), isEmpty);
    });

    test('拒绝覆盖已存在目标或与文件冲突', () async {
      final existingDir = Directory(at('node_modules/foo'));
      await existingDir.create(recursive: true);
      final keepFile = File(
        '${existingDir.path}${Platform.pathSeparator}keep.txt',
      );
      await keepFile.writeAsString('keep');
      await expectInvalid(
        _FakeInstaller(),
        <dynamic>[_pkg(path: 'node_modules/foo', name: 'foo')],
        messageContains: 'already exists',
      );
      expect(await keepFile.readAsString(), 'keep');

      await keepFile.delete();
      await existingDir.delete();
      await File(at('node_modules/foo')).writeAsString('file');
      await expectInvalid(
        _FakeInstaller(),
        <dynamic>[_pkg(path: 'node_modules/foo', name: 'foo')],
        messageContains: 'already exists',
      );
      expect(await File(at('node_modules/foo')).readAsString(), 'file');
    });

    test('拒绝 node_modules 或祖先为非目录条目', () async {
      await File(at('node_modules')).writeAsString('not-a-dir');
      await expectInvalid(
        _FakeInstaller(),
        <dynamic>[_pkg(path: 'node_modules/foo', name: 'foo')],
        messageContains: 'non-directory',
      );
      expect(await File(at('node_modules')).readAsString(), 'not-a-dir');

      await File(at('node_modules')).delete();
      await Directory(at('node_modules/foo')).create(recursive: true);
      await File(at('node_modules/foo/node_modules')).writeAsString('file');
      await expectInvalid(
        _FakeInstaller(),
        <dynamic>[
          _pkg(path: 'node_modules/foo/node_modules/bar', name: 'bar'),
        ],
        messageContains: 'non-directory',
      );
      expect(
        await File(at('node_modules/foo/node_modules')).readAsString(),
        'file',
      );
    });

    test('拒绝非法 root', () async {
      final fake = _FakeInstaller();
      final deps = AndroidDshDependencies(
        packageInstaller: fake.install,
        retryDelay: Duration.zero,
      );
      final package = _pkg(path: 'node_modules/foo', name: 'foo');

      final missing = Directory(
        '${tempDir.path}${Platform.pathSeparator}missing',
      );
      await expectHostError(
        () => deps.install(root: missing, packages: <dynamic>[package]),
        messageContains: 'root',
      );

      final fileRoot = File(
        '${tempDir.path}${Platform.pathSeparator}file_root',
      );
      await fileRoot.writeAsString('x');
      await expectHostError(
        () => deps.install(
          root: Directory(fileRoot.path),
          packages: <dynamic>[package],
        ),
        messageContains: 'root',
      );
      expect(fake.calls, isEmpty);
    });

    test('拒绝符号链接（root 或路径祖先）', () async {
      final targetDir = Directory(
        '${tempDir.path}${Platform.pathSeparator}target',
      );
      await targetDir.create();
      final linkPath = '${tempDir.path}${Platform.pathSeparator}link_root';
      try {
        await Link(linkPath).create(targetDir.path);
      } on FileSystemException {
        // Windows 未启用开发者模式时无法创建符号链接，跳过链接断言。
        return;
      }
      try {
        final fake = _FakeInstaller();
        final deps = AndroidDshDependencies(
          packageInstaller: fake.install,
          retryDelay: Duration.zero,
        );
        final package = _pkg(path: 'node_modules/foo', name: 'foo');
        await expectHostError(
          () => deps.install(root: Directory(linkPath), packages: <dynamic>[package]),
          messageContains: 'symbolic link',
        );
        await Link(at('node_modules')).create(targetDir.path);
        await expectHostError(
          () => deps.install(root: root, packages: <dynamic>[package]),
          messageContains: 'symbolic link',
        );
        expect(fake.calls, isEmpty);
      } finally {
        final nodeModulesLink = Link(at('node_modules'));
        if (await nodeModulesLink.exists()) await nodeModulesLink.delete();
        final rootLink = Link(linkPath);
        if (await rootLink.exists()) await rootLink.delete();
      }
    });

    test('最多 1024 包：1025 拒绝，1024 允许', () async {
      List<Map<String, dynamic>> makePackages(int count) => <Map<String, dynamic>>[
        for (var i = 0; i < count; i++)
          _pkg(path: 'node_modules/pkg$i', name: 'pkg$i'),
      ];

      await expectInvalid(
        _FakeInstaller(),
        makePackages(1025),
        messageContains: 'too many',
      );

      var calls = 0;
      final deps = AndroidDshDependencies(
        packageInstaller:
            ({
              required String packageName,
              required String version,
              required Uri uri,
              required String integrity,
              required Directory destination,
              void Function(int received, int? total)? onProgress,
            }) async {
              calls++;
            },
        retryDelay: Duration.zero,
      );
      final progress = <(int, int)>[];
      await deps.install(
        root: root,
        packages: makePackages(1024),
        onProgress: (completed, total) => progress.add((completed, total)),
      );
      expect(calls, 1024);
      expect(progress.first, (0, 1024));
      expect(progress.last, (1024, 1024));
    });

    test('构造参数边界校验', () {
      expect(
        () => AndroidDshDependencies(maxConcurrency: 0),
        throwsArgumentError,
      );
      expect(
        () => AndroidDshDependencies(maxConcurrency: 9),
        throwsArgumentError,
      );
      expect(
        () => AndroidDshDependencies(maxRetries: -1),
        throwsArgumentError,
      );
      expect(
        () => AndroidDshDependencies(maxRetries: 6),
        throwsArgumentError,
      );
      expect(
        () => AndroidDshDependencies(
          retryDelay: const Duration(milliseconds: -1),
        ),
        throwsArgumentError,
      );
      expect(
        () => AndroidDshDependencies(packageTimeout: Duration.zero),
        throwsArgumentError,
      );
      expect(
        () => AndroidDshDependencies(maxPackages: 0),
        throwsArgumentError,
      );
      expect(
        () => AndroidDshDependencies(maxPackages: 1025),
        throwsArgumentError,
      );
      expect(AndroidDshDependencies(), isA<AndroidDshDependencies>());
    });
  });

  group('重试、超时与失败收敛', () {
    test('下载失败有限重试后成功', () async {
      var attempts = 0;
      final fake = _FakeInstaller(
        behavior: (call) async {
          attempts++;
          if (attempts <= 2) {
            throw AgentRuntimeException(
              AgentHostErrorCode.runtimeDownloadFailed,
              'jitter $attempts',
            );
          }
          await _writePackage(call);
        },
      );
      final deps = AndroidDshDependencies(
        packageInstaller: fake.install,
        maxRetries: 2,
        retryDelay: Duration.zero,
      );
      final progress = <(int, int)>[];
      await deps.install(
        root: root,
        packages: <dynamic>[_pkg(path: 'node_modules/foo', name: 'foo')],
        onProgress: (completed, total) => progress.add((completed, total)),
      );
      expect(attempts, 3);
      expect(fake.calls, hasLength(3));
      for (final call in fake.calls) {
        expect(call.destinationExistedBefore, isFalse);
      }
      expect(progress, <(int, int)>[(0, 1), (1, 1)]);
      expect(await Directory(at('node_modules/foo')).exists(), isTrue);
    });

    test('网络 IO 异常可重试', () async {
      var attempts = 0;
      final fake = _FakeInstaller(
        behavior: (call) async {
          attempts++;
          if (attempts == 1) {
            throw const SocketException('connection reset');
          }
          await _writePackage(call);
        },
      );
      final deps = AndroidDshDependencies(
        packageInstaller: fake.install,
        retryDelay: Duration.zero,
      );
      await deps.install(
        root: root,
        packages: <dynamic>[_pkg(path: 'node_modules/foo', name: 'foo')],
      );
      expect(attempts, 2);
    });

    test('重试耗尽抛出原始错误', () async {
      final fake = _FakeInstaller(
        behavior: (call) async {
          throw AgentRuntimeException(
            AgentHostErrorCode.runtimeDownloadFailed,
            'boom',
          );
        },
      );
      final deps = AndroidDshDependencies(
        packageInstaller: fake.install,
        maxRetries: 2,
        retryDelay: Duration.zero,
      );
      await expectLater(
        deps.install(
          root: root,
          packages: <dynamic>[_pkg(path: 'node_modules/foo', name: 'foo')],
        ),
        throwsA(
          isA<AgentRuntimeException>().having(
            (error) => error.message,
            'message',
            contains('boom'),
          ),
        ),
      );
      expect(fake.calls, hasLength(3));
      expect(await Directory(at('node_modules/foo')).exists(), isFalse);
    });

    test('校验失败与本地安装失败不重试', () async {
      for (final code in <AgentHostErrorCode>[
        AgentHostErrorCode.runtimeVerificationFailed,
        AgentHostErrorCode.runtimeInstallFailed,
      ]) {
        final fake = _FakeInstaller(
          behavior: (call) async {
            throw AgentRuntimeException(code, 'fatal');
          },
        );
        final deps = AndroidDshDependencies(
          packageInstaller: fake.install,
          maxRetries: 2,
          retryDelay: Duration.zero,
        );
        await expectLater(
          deps.install(
            root: root,
            packages: <dynamic>[_pkg(path: 'node_modules/foo', name: 'foo')],
          ),
          throwsA(
            isA<AgentRuntimeException>().having(
              (error) => error.runtimeCode,
              'runtimeCode',
              code,
            ),
          ),
        );
        expect(fake.calls, hasLength(1), reason: code.name);
      }
    });

    test('失败后等待在途写入结束且不再启动新任务', () async {
      final aStarted = Completer<void>();
      final failA = Completer<void>();
      final bStarted = Completer<void>();
      final releaseB = Completer<void>();
      var bWritten = false;
      final fake = _FakeInstaller(
        behavior: (call) async {
          switch (call.packageName) {
            case 'a':
              if (!aStarted.isCompleted) aStarted.complete();
              await failA.future;
              throw AgentRuntimeException(
                AgentHostErrorCode.runtimeVerificationFailed,
                'a failed',
              );
            case 'b':
              if (!bStarted.isCompleted) bStarted.complete();
              await releaseB.future;
              await _writePackage(call);
              bWritten = true;
            default:
              await _writePackage(call);
          }
        },
      );
      final deps = AndroidDshDependencies(
        packageInstaller: fake.install,
        maxConcurrency: 2,
        retryDelay: Duration.zero,
      );
      final future = deps.install(
        root: root,
        packages: <dynamic>[
          _pkg(path: 'node_modules/a', name: 'a'),
          _pkg(path: 'node_modules/b', name: 'b'),
          _pkg(path: 'node_modules/c', name: 'c'),
        ],
      );
      await aStarted.future.timeout(const Duration(seconds: 5));
      await bStarted.future.timeout(const Duration(seconds: 5));
      failA.complete();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(bWritten, isFalse);
      expect(
        fake.calls.map((call) => call.packageName).toSet(),
        <String>{'a', 'b'},
      );
      releaseB.complete();
      await expectLater(
        future,
        throwsA(
          isA<AgentRuntimeException>().having(
            (error) => error.message,
            'message',
            contains('a failed'),
          ),
        ),
      );
      expect(bWritten, isTrue);
      expect(await Directory(at('node_modules/b')).exists(), isTrue);
      expect(
        fake.calls.map((call) => call.packageName).toSet(),
        <String>{'a', 'b'},
      );
      expect(await Directory(at('node_modules/c')).exists(), isFalse);
    });

    test('单包超时：等待底层写入结束后抛超时错误', () async {
      var finished = false;
      final fake = _FakeInstaller(
        behavior: (call) async {
          await Future<void>.delayed(const Duration(milliseconds: 80));
          await _writePackage(call);
          finished = true;
        },
      );
      final deps = AndroidDshDependencies(
        packageInstaller: fake.install,
        maxRetries: 0,
        retryDelay: Duration.zero,
        packageTimeout: const Duration(milliseconds: 20),
      );
      await expectLater(
        deps.install(
          root: root,
          packages: <dynamic>[_pkg(path: 'node_modules/foo', name: 'foo')],
        ),
        throwsA(
          isA<AgentRuntimeException>()
              .having(
                (error) => error.runtimeCode,
                'runtimeCode',
                AgentHostErrorCode.runtimeDownloadFailed,
              )
              .having((error) => error.message, 'message', contains('timed out')),
        ),
      );
      expect(finished, isTrue);
      expect(await Directory(at('node_modules/foo')).exists(), isTrue);
      expect(fake.calls, hasLength(1));
    });

    test('超时后目标已落位则不再重试', () async {
      final fake = _FakeInstaller(
        behavior: (call) async {
          await Future<void>.delayed(const Duration(milliseconds: 60));
          await _writePackage(call);
        },
      );
      final deps = AndroidDshDependencies(
        packageInstaller: fake.install,
        maxRetries: 2,
        retryDelay: Duration.zero,
        packageTimeout: const Duration(milliseconds: 15),
      );
      await expectLater(
        deps.install(
          root: root,
          packages: <dynamic>[_pkg(path: 'node_modules/foo', name: 'foo')],
        ),
        throwsA(
          isA<AgentRuntimeException>().having(
            (error) => error.message,
            'message',
            contains('timed out'),
          ),
        ),
      );
      expect(fake.calls, hasLength(1));
      expect(await Directory(at('node_modules/foo')).exists(), isTrue);
    });
  });
}
