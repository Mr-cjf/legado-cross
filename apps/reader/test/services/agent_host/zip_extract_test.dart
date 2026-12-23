import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/agent_host/zip_extract.dart';

import 'runtime_test_fixtures.dart';

void main() {
  late Directory tempRoot;
  late String destination;

  setUp(() {
    tempRoot = Directory.systemTemp.createTempSync('zip-extract-test-');
    destination = '${tempRoot.path}${Platform.pathSeparator}out';
  });

  tearDown(() {
    if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
  });

  File outFile(String relative) => File(
        '$destination${Platform.pathSeparator}'
        '${relative.replaceAll('/', Platform.pathSeparator)}',
      );

  Uint8List bytesOf(List<int> data) => Uint8List.fromList(data);

  void extractAll(Uint8List zip, {int? maxTotalUncompressedBytes}) {
    extractZipBytes(
      zip,
      destination,
      include: (_) => true,
      maxTotalUncompressedBytes: maxTotalUncompressedBytes,
    );
  }

  group('extractZipBytes 正常路径', () {
    test('stored（method 0）条目正确写出', () {
      final content = utf8.encode('hello stored zip');
      final zip = buildTestZip([
        TestZipEntry('hello.txt', content, method: 0),
      ]);
      extractAll(zip);
      expect(outFile('hello.txt').readAsBytesSync(), content);
    });

    test('deflate（method 8）多级目录自动创建且二进制一致', () {
      final binary = List<int>.generate(4096, (i) => (i * 31 + 7) % 256);
      final text = utf8.encode('nested deflated content');
      final zip = buildTestZip([
        TestZipEntry('dir/sub/binary.bin', binary),
        TestZipEntry('dir/text.txt', text),
      ]);
      extractAll(zip);
      expect(outFile('dir/sub/binary.bin').readAsBytesSync(), binary);
      expect(outFile('dir/text.txt').readAsBytesSync(), text);
    });

    test('include 过滤：未包含条目不解压不写出，onEntry 仅回调已写出条目', () {
      final zip = buildTestZip([
        TestZipEntry('keep.txt', utf8.encode('keep')),
        TestZipEntry('skip.txt', utf8.encode('skip')),
        TestZipEntry('keep/also.txt', utf8.encode('also')),
      ]);
      final seen = <String>[];
      extractZipBytes(
        zip,
        destination,
        include: (name) => name != 'skip.txt',
        onEntry: (name, data) => seen.add('$name:${data.length}'),
      );
      expect(outFile('keep.txt').existsSync(), isTrue);
      expect(outFile('keep/also.txt').existsSync(), isTrue);
      expect(outFile('skip.txt').existsSync(), isFalse);
      expect(seen, ['keep.txt:4', 'keep/also.txt:4']);
    });

    test('UTF-8 标记条目名正确解码（中文路径）', () {
      final zip = buildTestZip([
        TestZipEntry('中文/文件.txt', utf8.encode('内容'), utf8Flag: true),
      ]);
      extractAll(zip);
      expect(outFile('中文/文件.txt').readAsStringSync(), '内容');
    });

    test('无 UTF-8 标记条目名按 latin1 近似解码', () {
      final zip = buildTestZip([
        TestZipEntry('café.txt', utf8.encode('x'), utf8Flag: false),
      ]);
      extractAll(zip);
      expect(outFile('café.txt').readAsStringSync(), 'x');
    });
  });

  group('extractZipBytes 拒绝非法归档', () {
    void expectRejected(Uint8List zip, {String reason = ''}) {
      expect(
        () => extractAll(zip),
        throwsA(
          isA<ZipFormatException>().having(
            (e) => e.message,
            'message',
            reason.isEmpty ? isNotEmpty : contains(reason),
          ),
        ),
      );
    }

    test('拒绝目录穿越（../ 与中间 ..）且不写出目录外文件', () {
      expectRejected(
        buildTestZip([TestZipEntry('../evil.txt', utf8.encode('x'))]),
      );
      expectRejected(
        buildTestZip([TestZipEntry('a/../../evil.txt', utf8.encode('x'))]),
      );
      expectRejected(
        buildTestZip([TestZipEntry('a/../b.txt', utf8.encode('x'))]),
      );
      expect(
        File('${tempRoot.path}${Platform.pathSeparator}evil.txt').existsSync(),
        isFalse,
      );
    });

    test('拒绝绝对路径与盘符路径', () {
      expectRejected(
        buildTestZip([TestZipEntry('/abs.txt', utf8.encode('x'))]),
        reason: 'absolute',
      );
      expectRejected(
        buildTestZip([TestZipEntry('C:/abs.txt', utf8.encode('x'))]),
        reason: 'absolute',
      );
    });

    test('拒绝反斜杠路径与空条目名', () {
      expectRejected(
        buildTestZip([TestZipEntry('a\\b.txt', utf8.encode('x'))]),
        reason: 'backslash',
      );
      expectRejected(
        buildTestZip([TestZipEntry('', utf8.encode('x'))]),
        reason: 'empty',
      );
      expectRejected(
        buildTestZip([TestZipEntry('a//b.txt', utf8.encode('x'))]),
        reason: 'unsafe',
      );
    });

    test('拒绝 Windows 尾随点/空格段、保留设备名与冒号段', () {
      expectRejected(
        buildTestZip([TestZipEntry('a./b.txt', utf8.encode('x'))]),
        reason: 'trailing',
      );
      expectRejected(
        buildTestZip([TestZipEntry('a /b.txt', utf8.encode('x'))]),
        reason: 'trailing',
      );
      expectRejected(
        buildTestZip([TestZipEntry('CON', utf8.encode('x'))]),
        reason: 'device',
      );
      expectRejected(
        buildTestZip([TestZipEntry('dir/NUL.txt', utf8.encode('x'))]),
        reason: 'device',
      );
      expectRejected(
        buildTestZip([TestZipEntry('com1.log', utf8.encode('x'))]),
        reason: 'device',
      );
      expectRejected(
        buildTestZip([TestZipEntry('dir/a:b.txt', utf8.encode('x'))]),
        reason: 'colon',
      );
    });

    test('拒绝 zip64 标记（0xFFFFFFFF / zip64 locator）', () {
      expectRejected(
        buildTestZip([
          TestZipEntry(
            'z64.txt',
            utf8.encode('x'),
            method: 0,
            zip64Marker: true,
          ),
        ]),
        reason: 'zip64',
      );
      // 在合法 zip EOCD 前插入 20 字节 zip64 locator 签名。
      final base = buildTestZip([TestZipEntry('ok.txt', utf8.encode('ok'))]);
      final withLocator = BytesBuilder()
        ..add(base.sublist(0, base.length - 22))
        ..add(_locatorBytes())
        ..add(base.sublist(base.length - 22));
      expectRejected(withLocator.toBytes(), reason: 'zip64');
    });

    test('拒绝加密条目（flag bit 0）与 symlink 条目', () {
      expectRejected(
        buildTestZip([
          TestZipEntry('enc.txt', utf8.encode('x'), encrypted: true),
        ]),
        reason: 'encrypted',
      );
      expectRejected(
        buildTestZip([
          TestZipEntry('link', utf8.encode('/etc/passwd'), symlink: true),
        ]),
        reason: 'symlink',
      );
    });

    test('拒绝截断 zip、非 zip 垃圾数据与空字节', () {
      final zip = buildTestZip([
        TestZipEntry('a.txt', utf8.encode('alpha')),
        TestZipEntry('b.txt', utf8.encode('beta')),
      ]);
      expectRejected(Uint8List.sublistView(zip, 0, zip.length ~/ 2));
      expectRejected(zip.sublist(0, 10), reason: 'too small');
      expectRejected(bytesOf(utf8.encode('not a zip at all, just garbage')));
      expectRejected(bytesOf(const <int>[]), reason: 'too small');
    });

    test('拒绝声明解压大小与实际不符（deflate 声明偏小/偏大）', () {
      expectRejected(
        buildTestZip([
          TestZipEntry(
            'small-claim.txt',
            utf8.encode('0123456789' * 10),
            declaredSizeDelta: -10,
          ),
        ]),
        reason: 'inflated',
      );
      expectRejected(
        buildTestZip([
          TestZipEntry(
            'big-claim.txt',
            utf8.encode('0123456789' * 10),
            declaredSizeDelta: 10,
          ),
        ]),
        reason: 'mismatch',
      );
    });

    test('拒绝超过 maxTotalUncompressedBytes 的累计解压量', () {
      final zip = buildTestZip([
        TestZipEntry('a.bin', List<int>.filled(100, 1)),
        TestZipEntry('b.bin', List<int>.filled(100, 2)),
      ]);
      expect(
        () => extractZipBytes(
          zip,
          destination,
          include: (_) => true,
          maxTotalUncompressedBytes: 150,
        ),
        throwsA(isA<ZipFormatException>()),
      );
      expect(outFile('b.bin').existsSync(), isFalse);
    });

    test('截断的 deflate 数据流被拒绝', () {
      final zip = buildTestZip([
        TestZipEntry('broken.txt', utf8.encode('content ' * 100)),
      ]);
      // 将最后一个条目（仅一个）的压缩数据区截掉末尾但保留 central/EOCD 会
      // 越界；这里直接损坏压缩数据首字节。
      final corrupted = Uint8List.fromList(zip);
      corrupted[30 + 'broken.txt'.length] ^= 0xFF;
      expect(
        () => extractAll(corrupted),
        throwsA(isA<ZipFormatException>()),
      );
    });
  });
}

Uint8List _locatorBytes() {
  final data = ByteData(20)
    ..setUint32(0, 0x07064b50, Endian.little)
    ..setUint32(4, 0, Endian.little)
    ..setUint64(8, 0, Endian.little)
    ..setUint32(16, 1, Endian.little);
  return data.buffer.asUint8List();
}
