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

    test('同一 key 并发写入按调用顺序落盘，不丢失最后值且不降级', () async {
      final storage = FileReaderStorage(dir);
      final futures = <Future<void>>[
        for (var i = 0; i < 20; i++) storage.writeString('concurrent', 'v$i'),
      ];
      await Future.wait(futures);

      expect(storage.isDegraded, isFalse);
      expect(await storage.readString('concurrent'), 'v19');
      // 重建实例读回磁盘的最终值。
      expect(await FileReaderStorage(dir).readString('concurrent'), 'v19');

      // 数据文件只有一个 .json，且没有残留的临时文件。
      final files = dir.listSync().whereType<File>().toList();
      expect(files, hasLength(1));
      expect(files.single.path.endsWith('.json'), isTrue);
      expect(files.where((file) => file.path.contains('.tmp')), isEmpty);
    });

    test('同一 key 并发写入与删除按调用顺序生效', () async {
      final storage = FileReaderStorage(dir);
      await storage.writeString('order', 'seed');

      // 写后删：最终应为缺失，即使写入的临时文件落盘较慢。
      final bigValue = 'x' * 200000;
      final writeFuture = storage.writeString('order', bigValue);
      final removeFuture = storage.remove('order');
      await Future.wait([writeFuture, removeFuture]);
      expect(storage.isDegraded, isFalse);
      expect(await storage.readString('order'), isNull);
      expect(await FileReaderStorage(dir).readString('order'), isNull);

      // 删后写：最终应保留写入值。
      final removeFirst = storage.remove('order');
      final writeAfter = storage.writeString('order', 'after');
      await Future.wait([removeFirst, writeAfter]);
      expect(storage.isDegraded, isFalse);
      expect(await storage.readString('order'), 'after');
      expect(await FileReaderStorage(dir).readString('order'), 'after');
    });

    test(
      '替换失败时保留先前成功持久化的值，失败后队列释放并可恢复',
      () async {
        final storage = FileReaderStorage(dir);
        await storage.writeString('keep', 'v1');
        expect(storage.isDegraded, isFalse);

        final file = dir.listSync().whereType<File>().singleWhere(
          (file) => file.path.endsWith('.json'),
        );
        final result = await Process.run('attrib', ['+R', file.path]);
        expect(result.exitCode, 0);

        try {
          await storage.writeString('keep', 'v2');
          expect(storage.isDegraded, isTrue);
          // 本次会话内存仍读到新值。
          expect(await storage.readString('keep'), 'v2');
          // 先前成功持久化的文件保留到替换成功为止，失败时不被破坏。
          expect(await FileReaderStorage(dir).readString('keep'), 'v1');
          // 失败的临时文件已清理。
          final files = dir.listSync().whereType<File>().toList();
          expect(files.where((file) => file.path.contains('.tmp')), isEmpty);
        } finally {
          await Process.run('attrib', ['-R', file.path]);
        }

        // 失败后写入队列已释放：下一次写入成功并清除降级状态。
        await storage.writeString('keep', 'v3');
        expect(storage.isDegraded, isFalse);
        expect(await storage.readString('keep'), 'v3');
        expect(await FileReaderStorage(dir).readString('keep'), 'v3');
      },
      // POSIX 下 rename 覆盖依据父目录写权限，只读文件仍会被替换成功，
      // 无法用 chmod 444 制造替换失败；失败保留旧值与队列释放由 Windows
      // 只读目标场景及下方通用的目录阻塞/恢复测试覆盖。
      skip: Platform.isWindows
          ? false
          : '仅 Windows 只读目标会使 rename 覆盖失败，POSIX 覆盖依据父目录权限',
    );

    test('写入失败后队列释放，恢复目录后同一实例可继续写入', () async {
      final storage = FileReaderStorage(dir);
      await storage.writeString('recover', 'ok1');
      expect(storage.isDegraded, isFalse);

      // 让目录路径被同名文件占用，使后续写入失败。
      dir.deleteSync(recursive: true);
      final blocker = File(dir.path)..writeAsStringSync('blocker');
      await storage.writeString('recover', 'lost');
      expect(storage.isDegraded, isTrue);
      expect(await storage.readString('recover'), 'lost');
      expect(await FileReaderStorage(dir).readString('recover'), isNull);

      // 恢复目录后，失败前的队列释放，后续写入仍可成功。
      blocker.deleteSync();
      await storage.writeString('recover', 'ok2');
      expect(storage.isDegraded, isFalse);
      expect(await storage.readString('recover'), 'ok2');
      expect(await FileReaderStorage(dir).readString('recover'), 'ok2');
    });

    test('不同 key 并发写入各自落盘、互不影响', () async {
      final storage = FileReaderStorage(dir);
      await Future.wait(<Future<void>>[
        for (var i = 0; i < 10; i++)
          storage.writeString('multi.$i', 'value-$i'),
      ]);
      expect(storage.isDegraded, isFalse);

      final reopened = FileReaderStorage(dir);
      for (var i = 0; i < 10; i++) {
        expect(await reopened.readString('multi.$i'), 'value-$i');
      }
    });

    test('tryWriteString/tryRemove 返回本次落盘结果，不受其它 key 成功影响', () async {
      final storage = FileReaderStorage(dir);
      final probe = Directory.systemTemp.createTempSync('legado_reader_probe_');
      addTearDown(() {
        if (probe.existsSync()) probe.deleteSync(recursive: true);
      });
      final probeStorage = FileReaderStorage(probe);
      await probeStorage.tryWriteString('blocked', 'x');
      final fileName = probe
          .listSync()
          .whereType<File>()
          .single
          .path
          .split(Platform.pathSeparator)
          .last;
      final blocker = Directory('${dir.path}${Platform.pathSeparator}$fileName')
        ..createSync(recursive: true);

      expect(await storage.tryWriteString('blocked', 'v-failed'), isFalse);
      expect(storage.isDegraded, isTrue);
      expect(await storage.readString('blocked'), 'v-failed');
      expect(await FileReaderStorage(dir).readString('blocked'), isNull);

      // 另一 key 成功后全局降级标记被清零，但不改变上面本次失败的结果。
      expect(await storage.tryWriteString('good', 'ok'), isTrue);
      expect(storage.isDegraded, isFalse);
      expect(await storage.readString('good'), 'ok');
      expect(await FileReaderStorage(dir).readString('good'), 'ok');

      // 旧接口 writeString 仍不抛出并保持内存降级语义。
      await storage.writeString('blocked', 'v-legacy');
      expect(storage.isDegraded, isTrue);
      expect(await storage.readString('blocked'), 'v-legacy');

      blocker.deleteSync(recursive: true);
      expect(await storage.tryWriteString('blocked', 'v-retry'), isTrue);
      expect(storage.isDegraded, isFalse);
      final reopened = FileReaderStorage(dir);
      expect(await reopened.readString('blocked'), 'v-retry');
      expect(await reopened.readString('good'), 'ok');

      expect(await storage.tryRemove('good'), isTrue);
      expect(await storage.readString('good'), isNull);
      await storage.remove('blocked');
      final afterRemove = FileReaderStorage(dir);
      expect(await afterRemove.readString('good'), isNull);
      expect(await afterRemove.readString('blocked'), isNull);
    });
  });
}
