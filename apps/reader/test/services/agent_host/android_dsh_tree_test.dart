import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/agent_host/android_dsh_tree.dart';

void main() {
  late Directory tempRoot;
  var treeIndex = 0;

  setUp(() {
    tempRoot = Directory.systemTemp.createTempSync('android-dsh-tree-test-');
    treeIndex = 0;
  });

  tearDown(() {
    if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
  });

  Directory newTree([String name = 'tree']) {
    final dir = Directory(
      '${tempRoot.path}${Platform.pathSeparator}$name-${treeIndex++}',
    );
    dir.createSync(recursive: true);
    return dir;
  }

  String nativePath(Directory root, String relative) =>
      '${root.path}${Platform.pathSeparator}'
      '${relative.replaceAll('/', Platform.pathSeparator)}';

  void writeFile(Directory root, String relative, List<int> bytes) {
    final file = File(nativePath(root, relative));
    file.parent.createSync(recursive: true);
    file.writeAsBytesSync(bytes, flush: true);
  }

  void writeText(Directory root, String relative, String text) {
    writeFile(root, relative, utf8.encode(text));
  }

  void makeDir(Directory root, String relative) {
    Directory(nativePath(root, relative)).createSync(recursive: true);
  }

  /// 创建符号链接；平台不支持（如无权限的 Windows）时返回 false。
  bool tryCreateLink(String linkPath, String target) {
    try {
      Link(linkPath).createSync(target);
      return true;
    } on FileSystemException {
      return false;
    }
  }

  final Matcher throwsDshTreeError = throwsA(isA<AndroidDshTreeException>());
  final RegExp hashPattern = RegExp(r'^[0-9a-f]{64}$');

  group('规范格式与稳定性', () {
    test('固定夹具指纹等于规范字节序列的 SHA-256', () async {
      final root = newTree();
      makeDir(root, 'lib');
      writeText(root, 'lib/index.js', 'console.log(1);\n');
      writeText(root, 'package.json', '{"name":"dsh"}\n');
      makeDir(root, 'unicode');
      writeText(root, 'unicode/中文.txt', '你好\n');

      final hash = await androidDshTreeHash(root);

      expect(hashPattern.hasMatch(hash), isTrue);
      expect(
        hash,
        '0c437c447efb6e4533d5799ffd51cce3c7d99ee75053460e9ce42effb6806e50',
      );

      String entryDir(String path) => 'd${utf8.encode(path).length}:$path\n';
      String entryFile(String path, String content) {
        final pathLength = utf8.encode(path).length;
        final bytes = utf8.encode(content);
        return 'f$pathLength:$path:${bytes.length}:'
            '${sha256.convert(bytes)}\n';
      }

      final canonical =
          'legado-cross/android-dsh-tree/v1\u0000'
          '${entryDir('lib')}'
          '${entryFile('lib/index.js', 'console.log(1);\n')}'
          '${entryFile('package.json', '{"name":"dsh"}\n')}'
          '${entryDir('unicode')}'
          '${entryFile('unicode/中文.txt', '你好\n')}';
      expect(hash, sha256.convert(utf8.encode(canonical)).toString());
    });

    test('重复调用结果稳定', () async {
      final root = newTree();
      writeText(root, 'a.txt', 'a');
      makeDir(root, 'dir');
      writeFile(root, 'dir/b.bin', <int>[0, 1, 2, 255]);

      final first = await androidDshTreeHash(root);
      final second = await androidDshTreeHash(root);
      expect(second, first);
    });

    test('创建顺序与根路径尾分隔符不影响指纹', () async {
      final a = newTree('a');
      makeDir(a, 'z');
      makeDir(a, 'a');
      writeText(a, 'z/2.txt', 'two');
      writeText(a, 'a/1.txt', 'one');
      writeText(a, 'b.txt', 'b');

      final b = newTree('b');
      writeText(b, 'b.txt', 'b');
      writeText(b, 'a/1.txt', 'one');
      writeText(b, 'z/2.txt', 'two');

      final hashA = await androidDshTreeHash(a);
      final hashB = await androidDshTreeHash(b);
      final hashTrailing = await androidDshTreeHash(
        Directory('${a.path}${Platform.pathSeparator}'),
      );

      expect(hashB, hashA);
      expect(hashTrailing, hashA);
    });

    test('超过 64KiB 的文件完整参与哈希（尾部字节变化会改变指纹）', () async {
      final bytes = Uint8List(200 * 1024);
      for (var i = 0; i < bytes.length; i++) {
        bytes[i] = (i * 31 + 7) & 0xFF;
      }

      final a = newTree('a');
      writeFile(a, 'big.bin', bytes);
      final hashA = await androidDshTreeHash(a);
      expect(hashPattern.hasMatch(hashA), isTrue);

      final b = newTree('b');
      writeFile(b, 'big.bin', bytes);
      expect(await androidDshTreeHash(b), hashA);

      final tampered = Uint8List.fromList(bytes);
      tampered[tampered.length - 1] ^= 0xFF;
      final c = newTree('c');
      writeFile(c, 'big.bin', tampered);
      expect(await androidDshTreeHash(c), isNot(hashA));
    });

    test('空文件合法；新增空目录会改变指纹', () async {
      final root = newTree();
      writeFile(root, 'empty.txt', const <int>[]);
      final before = await androidDshTreeHash(root);
      expect(hashPattern.hasMatch(before), isTrue);

      makeDir(root, 'empty-dir');
      final after = await androidDshTreeHash(root);
      expect(after, isNot(before));
    });

    test('目录条目参与指纹：文件/目录结构变化均可检出', () async {
      final a = newTree('a');
      makeDir(a, 'pkg');
      writeText(a, 'pkg/main.js', 'x');

      final b = newTree('b');
      makeDir(b, 'pkg');
      writeText(b, 'pkg/main.js', 'x');
      makeDir(b, 'pkg/nested');
      expect(await androidDshTreeHash(a), isNot(await androidDshTreeHash(b)));

      final fileTree = newTree('file');
      writeText(fileTree, 'a', 'b');
      final dirTree = newTree('dir');
      makeDir(dirTree, 'a');
      writeText(dirTree, 'a/b', '');
      expect(
        await androidDshTreeHash(fileTree),
        isNot(await androidDshTreeHash(dirTree)),
      );
    });
  });

  group('篡改、重排与增删改检测', () {
    test('修改文件内容（同大小）改变指纹', () async {
      final root = newTree();
      writeText(root, 'a.txt', 'hello');
      writeText(root, 'keep.txt', 'keep');
      final before = await androidDshTreeHash(root);

      writeText(root, 'a.txt', 'hellp');
      expect(await androidDshTreeHash(root), isNot(before));
    });

    test('修改文件大小改变指纹', () async {
      final root = newTree();
      writeText(root, 'a.txt', 'hello');
      final before = await androidDshTreeHash(root);

      writeText(root, 'a.txt', 'hello!');
      expect(await androidDshTreeHash(root), isNot(before));
    });

    test('重命名或移动文件改变指纹', () async {
      final root = newTree();
      writeText(root, 'a.txt', 'content');
      writeText(root, 'keep.txt', 'keep');
      final before = await androidDshTreeHash(root);

      File(nativePath(root, 'a.txt')).renameSync(nativePath(root, 'b.txt'));
      final renamed = await androidDshTreeHash(root);
      expect(renamed, isNot(before));

      makeDir(root, 'dir');
      File(nativePath(root, 'b.txt')).renameSync(nativePath(root, 'dir/b.txt'));
      expect(await androidDshTreeHash(root), isNot(renamed));
    });

    test('新增或删除文件改变指纹', () async {
      final root = newTree();
      writeText(root, 'a.txt', 'a');
      final initial = await androidDshTreeHash(root);

      writeText(root, 'b.txt', 'b');
      final added = await androidDshTreeHash(root);
      expect(added, isNot(initial));

      File(nativePath(root, 'b.txt')).deleteSync();
      expect(await androidDshTreeHash(root), initial);

      File(nativePath(root, 'a.txt')).deleteSync();
      writeText(root, 'c.txt', 'c');
      expect(await androidDshTreeHash(root), isNot(initial));
    });

    test('两个文件互换内容改变指纹', () async {
      final a = newTree('a');
      writeText(a, 'x.txt', '1');
      writeText(a, 'y.txt', '2');

      final b = newTree('b');
      writeText(b, 'x.txt', '2');
      writeText(b, 'y.txt', '1');

      expect(await androidDshTreeHash(a), isNot(await androidDshTreeHash(b)));
    });

    test('路径与内容边界不可通过拼接混淆', () async {
      final ab = newTree('ab');
      writeText(ab, 'ab', 'c');
      final a = newTree('a');
      writeText(a, 'a', 'bc');
      expect(await androidDshTreeHash(ab), isNot(await androidDshTreeHash(a)));

      final split = newTree('split');
      writeText(split, 'a', 'b');
      writeText(split, 'b', '');
      final swapped = newTree('swapped');
      writeText(swapped, 'a', '');
      writeText(swapped, 'b', 'b');
      expect(
        await androidDshTreeHash(split),
        isNot(await androidDshTreeHash(swapped)),
      );
    });

    test('中文与 emoji 路径/内容变化均改变指纹', () async {
      final root = newTree();
      writeText(root, '目录/文件.txt', '内容');
      writeText(root, 'emoji-😀.txt', '🙂');
      final before = await androidDshTreeHash(root);

      File(nativePath(root, 'emoji-😀.txt'))
          .renameSync(nativePath(root, 'emoji-🙂.txt'));
      final renamed = await androidDshTreeHash(root);
      expect(renamed, isNot(before));

      writeText(root, '目录/文件.txt', '内容!');
      expect(await androidDshTreeHash(root), isNot(renamed));
    });
  });

  group('限制与空树', () {
    test('空目录被拒绝', () async {
      final root = newTree();
      await expectLater(androidDshTreeHash(root), throwsDshTreeError);
    });

    test('仅含空目录的树被拒绝', () async {
      final root = newTree();
      makeDir(root, 'a');
      makeDir(root, 'a/b');
      makeDir(root, 'c');
      await expectLater(androidDshTreeHash(root), throwsDshTreeError);
    });

    test('普通文件数达到上限可接受，超过上限被拒绝', () async {
      final root = newTree();
      writeText(root, '1.txt', '1');
      writeText(root, '2.txt', '2');
      expect(await androidDshTreeHash(root, maxFiles: 2), hasLength(64));

      writeText(root, '3.txt', '3');
      await expectLater(
        androidDshTreeHash(root, maxFiles: 2),
        throwsDshTreeError,
      );
    });

    test('子目录数量超过上限被拒绝', () async {
      final root = newTree();
      writeText(root, 'a.txt', 'a');
      makeDir(root, 'd1');
      makeDir(root, 'd2');
      expect(await androidDshTreeHash(root, maxFiles: 2), hasLength(64));

      makeDir(root, 'd3');
      await expectLater(
        androidDshTreeHash(root, maxFiles: 2),
        throwsDshTreeError,
      );
    });

    test('文件总大小等于上限可接受，超过上限被拒绝', () async {
      final root = newTree();
      writeText(root, 'a.txt', '12345');
      writeText(root, 'b.txt', '67890');
      expect(await androidDshTreeHash(root, maxTotalBytes: 10), hasLength(64));

      writeText(root, 'c.txt', '');
      expect(await androidDshTreeHash(root, maxTotalBytes: 10), hasLength(64));

      writeText(root, 'c.txt', 'x');
      await expectLater(
        androidDshTreeHash(root, maxTotalBytes: 10),
        throwsDshTreeError,
      );
    });

    test('单个文件超过总大小上限被拒绝', () async {
      final root = newTree();
      writeText(root, 'big.txt', '12345678901');
      await expectLater(
        androidDshTreeHash(root, maxTotalBytes: 10),
        throwsDshTreeError,
      );
    });

    test('非法上限参数抛 ArgumentError', () async {
      final root = newTree();
      writeText(root, 'a.txt', 'a');
      await expectLater(
        androidDshTreeHash(root, maxFiles: 0),
        throwsArgumentError,
      );
      await expectLater(
        androidDshTreeHash(root, maxFiles: -1),
        throwsArgumentError,
      );
      await expectLater(
        androidDshTreeHash(root, maxTotalBytes: 0),
        throwsArgumentError,
      );
      await expectLater(
        androidDshTreeHash(root, maxTotalBytes: -5),
        throwsArgumentError,
      );
    });
  });

  group('根路径、链接与非常规条目', () {
    test('根路径为空、仅空白、含控制字符或不存在均被拒绝', () async {
      await expectLater(androidDshTreeHash(Directory('')), throwsDshTreeError);
      await expectLater(
        androidDshTreeHash(Directory('   ')),
        throwsDshTreeError,
      );
      await expectLater(
        androidDshTreeHash(
          Directory('${tempRoot.path}${Platform.pathSeparator}bad\u0001dir'),
        ),
        throwsDshTreeError,
      );
      await expectLater(
        androidDshTreeHash(
          Directory('${tempRoot.path}${Platform.pathSeparator}missing'),
        ),
        throwsDshTreeError,
      );
    });

    test('根路径是普通文件被拒绝', () async {
      final file = File('${tempRoot.path}${Platform.pathSeparator}root.txt')
        ..writeAsStringSync('x');
      await expectLater(
        androidDshTreeHash(Directory(file.path)),
        throwsDshTreeError,
      );
    });

    test('根路径是符号链接被拒绝（即使指向合法目录）', () async {
      final real = newTree('real');
      writeText(real, 'a.txt', 'a');
      final linkPath = '${tempRoot.path}${Platform.pathSeparator}root-link';
      if (!tryCreateLink(linkPath, real.path)) return;

      await expectLater(
        androidDshTreeHash(Directory(linkPath)),
        throwsDshTreeError,
      );
      expect(await androidDshTreeHash(real), hasLength(64));
    });

    test('树内符号链接（文件、目录、悬空）被拒绝', () async {
      final targetDir = Directory(
        '${tempRoot.path}${Platform.pathSeparator}target',
      )..createSync(recursive: true);
      final targetFile = File('${targetDir.path}${Platform.pathSeparator}t.txt')
        ..writeAsStringSync('t');

      for (final kind in <String>['file', 'dir', 'dangling']) {
        final root = newTree('link-$kind');
        writeText(root, 'a.txt', 'a');
        final target = switch (kind) {
          'file' => targetFile.path,
          'dir' => targetDir.path,
          _ => '${tempRoot.path}${Platform.pathSeparator}does-not-exist',
        };
        if (!tryCreateLink(nativePath(root, 'link'), target)) return;
        await expectLater(androidDshTreeHash(root), throwsDshTreeError);
      }
    });

    test('文件被替换为符号链接后再次校验被拒绝', () async {
      final root = newTree();
      writeText(root, 'a.txt', 'a');
      writeText(root, 'b.txt', 'b');
      expect(await androidDshTreeHash(root), hasLength(64));

      final target = '${tempRoot.path}${Platform.pathSeparator}outside.txt';
      File(target).writeAsStringSync('a');
      final aPath = nativePath(root, 'a.txt');
      File(aPath).deleteSync();
      if (!tryCreateLink(aPath, target)) return;

      await expectLater(androidDshTreeHash(root), throwsDshTreeError);
    });

    test('树内管道（FIFO）被拒绝', () async {
      if (Platform.isWindows) return;
      final root = newTree('fifo');
      writeText(root, 'a.txt', 'a');
      try {
        final result = Process.runSync('mkfifo', <String>[
          nativePath(root, 'pipe'),
        ]);
        if (result.exitCode != 0) return;
      } on ProcessException {
        return;
      }
      await expectLater(androidDshTreeHash(root), throwsDshTreeError);
    });

    test('异常文件名（换行、反斜杠、控制字符）被拒绝', () async {
      if (Platform.isWindows) return;
      for (final name in <String>[
        'bad\nname.txt',
        'bad\\name.txt',
        'bad\u0001.txt',
      ]) {
        final root = newTree('badname');
        writeText(root, 'ok.txt', 'ok');
        try {
          File(nativePath(root, name)).writeAsStringSync('bad');
        } on FileSystemException {
          continue;
        }
        await expectLater(androidDshTreeHash(root), throwsDshTreeError);
      }
    });
  });
}
