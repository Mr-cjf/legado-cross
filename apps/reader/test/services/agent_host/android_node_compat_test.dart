import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/agent_host/agent_host_errors.dart';
import 'package:legado_cross/services/agent_host/agent_host_layout.dart';
import 'package:legado_cross/services/agent_host/android_node_compat.dart';

void main() {
  late Directory tempRoot;

  setUp(() {
    tempRoot = Directory.systemTemp.createTempSync(
      'legado_android_node_compat_test_',
    );
  });

  tearDown(() {
    try {
      if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
    } catch (_) {
      // Windows 上符号链接/占用可能阻止清理，忽略。
    }
  });

  AgentHostLayout layoutFor([String name = 'agent_host']) => AgentHostLayout(
    _forward('${tempRoot.path}${Platform.pathSeparator}$name'),
  );

  String targetPath(AgentHostLayout layout) =>
      '${layout.patchesDirectory}/$androidNodeCompatFileName';

  List<String> leftoverFiles(AgentHostLayout layout) {
    final dir = Directory(layout.patchesDirectory);
    if (!dir.existsSync()) return const <String>[];
    return dir
        .listSync()
        .map((entity) => entity.path)
        .where((path) => path.endsWith('.tmp') || path.endsWith('.old'))
        .toList();
  }

  test('写入 patchesDirectory 固定独立文件并返回绝对路径与完整内容', () async {
    final layout = layoutFor();

    final path = await prepareAndroidNodeCompat(layout);

    expect(path, targetPath(layout));
    expect(
      path.startsWith('/') || RegExp(r'^[A-Za-z]:/').hasMatch(path),
      isTrue,
    );
    final file = File(path);
    expect(file.existsSync(), isTrue);
    expect(file.readAsStringSync(), androidNodeCompatModuleSource);
    expect(leftoverFiles(layout), isEmpty);
    // 只创建 patches 目录，不触碰其它布局目录。
    expect(Directory(layout.patchesDirectory).listSync(), hasLength(1));
    expect(Directory('${layout.rootDirectory}/runtimes').existsSync(), isFalse);
    expect(Directory('${layout.rootDirectory}/dsh_home').existsSync(), isFalse);
  });

  test('适配源码仅放行精确包名与 5 个固定内置模块，无任意求值', () {
    expect(androidNodeCompatInternalModules, <String>[
      'internal/modules/esm/loader',
      'internal/modules/cjs/loader',
      'internal/modules/helpers',
      'internal/modules/esm/utils',
      'internal/modules/esm/resolve',
    ]);
    final source = androidNodeCompatModuleSource;
    expect(source, contains("require('node:module')"));
    expect(source, contains('registerHooks({'));
    expect(
      source,
      contains("const ADAPTER_PACKAGE = 'node-addon-require-builtin';"),
    );
    expect(source, contains('if (specifier === ADAPTER_PACKAGE) {'));
    expect(source, contains('return { url: selfUrl, shortCircuit: true };'));
    expect(source, contains('return nextResolve(specifier, context);'));
    expect(
      source,
      contains("if (typeof id !== 'string' || !ALLOWED_INTERNALS.has(id)) {"),
    );
    expect(source, contains('return nativeRequire(id);'));
    final whitelisted = RegExp(r"'internal/[^']*'")
        .allMatches(source)
        .map((match) => match.group(0))
        .toSet();
    expect(whitelisted, <String>{
      for (final id in androidNodeCompatInternalModules) "'$id'",
    });
    expect(source, isNot(contains('eval(')));
    expect(source, isNot(contains('Function(')));
    expect(source, isNot(contains('createRequire')));
  });

  test('不修改官方 npm 包目录', () async {
    final layout = layoutFor();
    final packageDir = Directory(
      '${layout.runtimeDirectory('android', 'js', '0.3.0-rc.3')}'
      '/node_modules/@deepseek-ai/dsh',
    )..createSync(recursive: true);
    final manifest = File(
      '${packageDir.path}${Platform.pathSeparator}package.json',
    )..writeAsStringSync('{"name":"@deepseek-ai/dsh"}');
    final before = manifest.lastModifiedSync();

    final path = await prepareAndroidNodeCompat(layout);

    expect(path.startsWith(layout.patchesDirectory), isTrue);
    expect(manifest.readAsStringSync(), '{"name":"@deepseek-ai/dsh"}');
    expect(manifest.lastModifiedSync(), before);
    final packageEntries = packageDir
        .listSync(recursive: true)
        .map((entity) => entity.path)
        .toList();
    expect(packageEntries, <String>[manifest.path]);
  });

  test('旧文件内容一致时直接复用且不重写', () async {
    final layout = layoutFor();
    final path = await prepareAndroidNodeCompat(layout);
    final past = DateTime(2020, 1, 2, 3, 4, 5);
    File(path).setLastModifiedSync(past);

    final again = await prepareAndroidNodeCompat(layout);

    expect(again, path);
    expect(File(path).lastModifiedSync(), past);
    expect(File(path).readAsStringSync(), androidNodeCompatModuleSource);
    expect(leftoverFiles(layout), isEmpty);
  });

  test('旧文件内容不一致时原子替换且无临时残留', () async {
    final layout = layoutFor();
    final target = File(targetPath(layout));
    target.parent.createSync(recursive: true);
    target.writeAsStringSync('stale content', flush: true);

    final path = await prepareAndroidNodeCompat(layout);

    expect(path, target.path);
    expect(target.readAsStringSync(), androidNodeCompatModuleSource);
    expect(target.parent.listSync(), hasLength(1));
    expect(leftoverFiles(layout), isEmpty);
  });

  test('临时文件写入后中断：旧文件保持不变且清理临时文件', () async {
    final layout = layoutFor();
    final target = File(targetPath(layout));
    target.parent.createSync(recursive: true);
    target.writeAsStringSync('old content', flush: true);

    final error = await _captureError(
      () => prepareAndroidNodeCompat(
        layout,
        onWritePhase: (phase) {
          if (phase == 'prepared') {
            throw StateError('simulated interruption');
          }
        },
      ),
    );

    expect(error.code, AgentHostErrorCode.runtimeEnvironmentPathInvalid);
    expect(target.readAsStringSync(), 'old content');
    expect(target.parent.listSync(), hasLength(1));
    expect(leftoverFiles(layout), isEmpty);
  });

  test('重复调用返回同一路径且不产生残留', () async {
    final layout = layoutFor();

    final first = await prepareAndroidNodeCompat(layout);
    final second = await prepareAndroidNodeCompat(layout);

    expect(second, first);
    expect(Directory(layout.patchesDirectory).listSync(), hasLength(1));
    expect(leftoverFiles(layout), isEmpty);
  });

  test('与 patchesDirectory 内既有文件共存', () async {
    final layout = layoutFor();
    final patchesDir = Directory(layout.patchesDirectory)
      ..createSync(recursive: true);
    final patch = File(
      '${patchesDir.path}${Platform.pathSeparator}legado-mcp.patch.yml',
    )..writeAsStringSync('- insert: []');

    final path = await prepareAndroidNodeCompat(layout);

    expect(File(path).readAsStringSync(), androidNodeCompatModuleSource);
    expect(patch.readAsStringSync(), '- insert: []');
    expect(patchesDir.listSync(), hasLength(2));
  });

  test('目标位置为目录时拒绝且不破坏原目录', () async {
    final layout = layoutFor();
    final targetDir = Directory(targetPath(layout))
      ..createSync(recursive: true);

    final error = await _captureError(() => prepareAndroidNodeCompat(layout));

    expect(error.code, AgentHostErrorCode.runtimeEnvironmentPathInvalid);
    expect(targetDir.existsSync(), isTrue);
    expect(leftoverFiles(layout), isEmpty);
  });

  test('patchesDirectory 为符号链接时拒绝且不写入链接目标', () async {
    final layout = layoutFor();
    final realDir = Directory(
      '${tempRoot.path}${Platform.pathSeparator}real-patches',
    )..createSync();
    Directory(layout.rootDirectory).createSync();
    final patchesLink = Directory(layout.patchesDirectory);
    if (!_tryCreateLink(patchesLink.path, realDir.path)) return;

    final error = await _captureError(() => prepareAndroidNodeCompat(layout));

    expect(error.code, AgentHostErrorCode.runtimeEnvironmentPathInvalid);
    expect(realDir.listSync(), isEmpty);
  });

  test('rootDirectory 为符号链接时拒绝且不写入链接目标', () async {
    final layout = layoutFor();
    final realRoot = Directory(
      '${tempRoot.path}${Platform.pathSeparator}real-root',
    )..createSync();
    if (!_tryCreateLink(layout.rootDirectory, realRoot.path)) return;

    final error = await _captureError(() => prepareAndroidNodeCompat(layout));

    expect(error.code, AgentHostErrorCode.runtimeEnvironmentPathInvalid);
    expect(realRoot.listSync(), isEmpty);
  });

  test('目标文件为符号链接时拒绝且不修改链接目标', () async {
    final layout = layoutFor();
    Directory(layout.patchesDirectory).createSync(recursive: true);
    final outside = File('${tempRoot.path}${Platform.pathSeparator}outside.txt')
      ..writeAsStringSync('outside');
    final link = Link(targetPath(layout));
    if (!_tryCreateLink(link.path, outside.path)) return;

    final error = await _captureError(() => prepareAndroidNodeCompat(layout));

    expect(error.code, AgentHostErrorCode.runtimeEnvironmentPathInvalid);
    expect(outside.readAsStringSync(), 'outside');
    expect(
      await FileSystemEntity.type(link.path, followLinks: false),
      FileSystemEntityType.link,
    );
  });

  test('非绝对路径或非法路径抛中文错误且不泄漏路径', () async {
    final cases = <AgentHostLayout>[
      AgentHostLayout('relative/agent_host'),
      AgentHostLayout(''),
      AgentHostLayout('/abs/with\ncontrol'),
    ];
    for (final layout in cases) {
      final error = await _captureError(() => prepareAndroidNodeCompat(layout));
      expect(error.code, AgentHostErrorCode.runtimeEnvironmentPathInvalid);
      expect(error.message, contains('Node 兼容适配文件'));
      expect(error.message, isNot(contains('relative')));
      expect(error.message, isNot(contains('control')));
    }
  });
}

String _forward(String path) => path.replaceAll('\\', '/');

bool _tryCreateLink(String linkPath, String target) {
  try {
    Link(linkPath).createSync(target);
    return true;
  } on FileSystemException {
    // Windows 未启用开发者模式/无权限时无法创建符号链接，跳过链接断言。
    return false;
  }
}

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
