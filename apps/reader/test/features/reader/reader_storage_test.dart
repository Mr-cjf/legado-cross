import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';

void main() {
  group('InMemoryReaderStorage', () {
    test('读、写、覆盖、删除', () async {
      final storage = InMemoryReaderStorage();
      expect(await storage.readString('missing'), isNull);

      await storage.writeString('shelf', '[]');
      expect(await storage.readString('shelf'), '[]');

      await storage.writeString('shelf', '[1]');
      expect(await storage.readString('shelf'), '[1]');

      await storage.remove('shelf');
      expect(await storage.readString('shelf'), isNull);

      // 删除不存在的 key 不抛出。
      await storage.remove('never-written');
    });

    test('空字符串也是有效值', () async {
      final storage = InMemoryReaderStorage();
      await storage.writeString('empty', '');
      expect(await storage.readString('empty'), '');
    });
  });

  group('FileReaderStorage', () {
    late Directory dir;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('legado_reader_store_');
    });

    tearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    test('写入后读取、覆盖与删除', () async {
      final storage = FileReaderStorage(dir);
      expect(storage.isDegraded, isFalse);
      expect(await storage.readString('k'), isNull);

      await storage.writeString('k', 'v1');
      expect(await storage.readString('k'), 'v1');

      await storage.writeString('k', 'v2');
      expect(await storage.readString('k'), 'v2');
      expect(storage.isDegraded, isFalse);

      await storage.remove('k');
      expect(await storage.readString('k'), isNull);
    });

    test('重新打开目录后数据仍在', () async {
      final first = FileReaderStorage(dir);
      await first.writeString('reader.settings.v1', '{"fontSize":20}');
      await first.writeString('含 空格/斜杠#井号:冒号 的 key', '值');

      final second = FileReaderStorage(dir);
      expect(await second.readString('reader.settings.v1'), '{"fontSize":20}');
      expect(await second.readString('含 空格/斜杠#井号:冒号 的 key'), '值');
    });

    test('损坏的文件视为不存在且不抛出', () async {
      final storage = FileReaderStorage(dir);
      await storage.writeString('broken', '原始内容');

      final files = dir
          .listSync()
          .whereType<File>()
          .where((file) => file.path.endsWith('.json'))
          .toList();
      expect(files, hasLength(1));
      files.first.writeAsStringSync('{不是合法 JSON');

      final reopened = FileReaderStorage(dir);
      expect(await reopened.readString('broken'), isNull);

      // 损坏后再次写入应恢复正常。
      await reopened.writeString('broken', '修复后的内容');
      expect(await FileReaderStorage(dir).readString('broken'), '修复后的内容');
    });

    test('目录不可写时不抛出并退回内存保存', () async {
      final blocker = File('${dir.path}${Platform.pathSeparator}blocker');
      blocker.writeAsStringSync('我是文件不是目录');
      final storage = FileReaderStorage(
        Directory('${blocker.path}${Platform.pathSeparator}store'),
      );

      await storage.writeString('k', 'v');
      expect(storage.isDegraded, isTrue);
      expect(await storage.readString('k'), 'v');
    });
  });
}
