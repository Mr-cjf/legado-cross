import 'dart:async';

import 'package:flutter/foundation.dart' show TargetPlatform;
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/data/demo_books.dart';
import 'package:legado_cross/features/reader/data/reader_content_repository.dart';
import 'package:legado_cross/features/reader/data/reader_models.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/services/reader_download/reader_download_bridge.dart';
import 'package:legado_cross/services/reader_download/reader_download_manager.dart';
import 'package:legado_cross/services/reader_download/reader_download_models.dart';
import 'package:legado_cross/services/reader_download/reader_download_store.dart';

void main() {
  final now = DateTime.fromMillisecondsSinceEpoch(1700000000000);
  final book = BookshelfBook(
    id: BookshelfBook.networkId(
      'https://text.test',
      'https://text.test/book/1',
    ),
    title: '测试书',
    author: '作者',
    origin: BookOrigin.network,
    sourceUrl: 'https://text.test',
    bookUrl: 'https://text.test/book/1',
    addedAt: now,
  );
  final demoBook = demoBooks.first.toShelfBook(now: now);

  /// 不依赖任何平台的桥：非 Android 时为纯空操作。
  ReaderDownloadBridge silentBridge() =>
      ReaderDownloadBridge(platform: TargetPlatform.linux);

  ReaderDownloadManager makeManager({
    required _FakeContent content,
    required ReaderDownloadStore store,
    ReaderDownloadBridge? bridge,
  }) {
    return ReaderDownloadManager(
      content: content,
      store: store,
      bridge: bridge ?? silentBridge(),
      clock: () => now,
    );
  }

  Future<void> pumpUntil(
    bool Function() condition, {
    int maxTries = 500,
  }) async {
    for (var i = 0; i < maxTries; i++) {
      if (condition()) return;
      await Future<void>.delayed(Duration.zero);
    }
    fail('条件未在预期内满足');
  }

  group('整本下载状态机', () {
    test('逐章下载目录全部章节并写缓存，进度与状态正确', () async {
      final storage = InMemoryReaderStorage();
      final store = ReaderDownloadStore(storage: storage);
      final content = _FakeContent();
      final manager = makeManager(content: content, store: store);
      addTearDown(manager.dispose);

      await manager.start(book);

      expect(content.loaded, <int>[0, 1, 2, 3], reason: '逐章串行抓取全部章节');
      expect(content.maxActiveLoads, 1, reason: '同一本书一次只抓一章');
      final progress = manager.progressFor(book.id)!;
      expect(progress.status, ReaderDownloadStatus.completed);
      expect(progress.total, 4);
      expect(progress.done, 4);
      expect(progress.currentIndex, -1);
      expect(progress.errorCount, 0);
      expect(progress.updatedAt, now);
      expect(content.cached, <int>{0, 1, 2, 3});
      expect(manager.isDownloading(book.id), isFalse);
    });

    test('已缓存章节自动跳过，不重复抓取', () async {
      final content = _FakeContent(cached: <int>{1});
      final store = ReaderDownloadStore(storage: InMemoryReaderStorage());
      final manager = makeManager(content: content, store: store);
      addTearDown(manager.dispose);

      await manager.start(book);

      expect(content.loaded, <int>[0, 2, 3]);
      final progress = manager.progressFor(book.id)!;
      expect(progress.status, ReaderDownloadStatus.completed);
      expect(progress.done, 4);
    });

    test('全部章节已缓存时直接完成，不发起任何抓取', () async {
      final content = _FakeContent(cached: <int>{0, 1, 2, 3});
      final store = ReaderDownloadStore(storage: InMemoryReaderStorage());
      final manager = makeManager(content: content, store: store);
      addTearDown(manager.dispose);

      await manager.start(book);

      expect(content.loaded, isEmpty);
      final progress = manager.progressFor(book.id)!;
      expect(progress.status, ReaderDownloadStatus.completed);
      expect(progress.done, 4);
    });

    test('重复 start 不会并发抓取（复用同一个下载循环）', () async {
      final gate = Completer<void>();
      final content = _FakeContent(gate: gate);
      final store = ReaderDownloadStore(storage: InMemoryReaderStorage());
      final manager = makeManager(content: content, store: store);
      addTearDown(manager.dispose);

      final first = manager.start(book);
      final second = manager.start(book);
      await pumpUntil(() => content.loaded.length == 1);
      gate.complete();
      await Future.wait(<Future<void>>[first, second]);

      expect(content.maxActiveLoads, 1);
      expect(content.loaded, <int>[0, 1, 2, 3]);
      expect(
        manager.progressFor(book.id)!.status,
        ReaderDownloadStatus.completed,
      );
    });

    test('单章失败不中断：继续后续章节并计入 errorCount', () async {
      final content = _FakeContent(failing: <int>{1});
      final store = ReaderDownloadStore(storage: InMemoryReaderStorage());
      final manager = makeManager(content: content, store: store);
      addTearDown(manager.dispose);

      await manager.start(book);

      expect(content.loaded, <int>[0, 1, 2, 3], reason: '失败章节之后仍然继续');
      final progress = manager.progressFor(book.id)!;
      expect(progress.status, ReaderDownloadStatus.completedWithErrors);
      expect(progress.errorCount, 1);
      expect(progress.done, 3);
      expect(progress.total, 4);
      expect(progress.currentIndex, -1);
    });

    test('空章未写入缓存时按失败处理并继续', () async {
      final content = _FakeContent(empty: <int>{2});
      final store = ReaderDownloadStore(storage: InMemoryReaderStorage());
      final manager = makeManager(content: content, store: store);
      addTearDown(manager.dispose);

      await manager.start(book);

      expect(content.loaded, <int>[0, 1, 2, 3]);
      final progress = manager.progressFor(book.id)!;
      expect(progress.status, ReaderDownloadStatus.completedWithErrors);
      expect(progress.errorCount, 1);
      expect(progress.done, 3);
    });

    test('失败→继续→补齐：全部章节缓存后终态为 completed', () async {
      final chapterOne = Completer<void>();
      final content = _FakeContent(failing: <int>{1})
        ..gates[1] = chapterOne;
      final store = ReaderDownloadStore(storage: InMemoryReaderStorage());
      final manager = makeManager(content: content, store: store);
      addTearDown(manager.dispose);

      final running = manager.start(book);
      await pumpUntil(() => content.loaded.length == 2);
      // 第 2 章在途时暂停：该章仍会失败一次，之后的章节不再继续。
      await manager.pause();
      chapterOne.complete();
      await running;

      var progress = manager.progressFor(book.id)!;
      expect(progress.status, ReaderDownloadStatus.paused);
      expect(progress.errorCount, 1, reason: '失败章节累计一次');
      expect(progress.done, 1);
      expect(content.loaded, <int>[0, 1]);

      // 继续（补齐失败章节）：全部章节已缓存 → completed，
      // 累计失败次数保留但不再决定终态。
      content.failing.clear();
      await manager.resume();

      progress = manager.progressFor(book.id)!;
      expect(progress.status, ReaderDownloadStatus.completed);
      expect(progress.done, 4);
      expect(progress.total, 4);
      expect(progress.errorCount, 1, reason: 'errorCount 是累计值，只增不减');
      expect(content.loaded, <int>[0, 1, 1, 2, 3]);
      expect(content.cached, <int>{0, 1, 2, 3});
      expect((await store.load(book.id))!.status, ReaderDownloadStatus.completed);
    });

    test('终态不依赖 errorCount：中途重新 start 清零后仍有未缓存章节 → completedWithErrors', () async {
      final gateOne = Completer<void>();
      final gateTwo = Completer<void>();
      final content = _FakeContent(failing: <int>{1})
        ..gates[1] = gateOne
        ..gates[2] = gateTwo;
      final store = ReaderDownloadStore(storage: InMemoryReaderStorage());
      final manager = makeManager(content: content, store: store);
      addTearDown(manager.dispose);

      final first = manager.start(book);
      await pumpUntil(() => content.loaded.length == 2);
      gateOne.complete();
      await pumpUntil(
        () =>
            content.loaded.length == 3 &&
            manager.progressFor(book.id)!.errorCount == 1,
      );

      // 运行中再次 start：errorCount 被清零，旧循环仍继续跑完后续章节。
      final second = manager.start(book);
      await pumpUntil(() => manager.progressFor(book.id)!.errorCount == 0);
      gateTwo.complete();
      await Future.wait(<Future<void>>[first, second]);

      final progress = manager.progressFor(book.id)!;
      expect(progress.done, 3, reason: '第 1 章仍未缓存');
      expect(progress.errorCount, 0, reason: '重新开始后本轮没有新的失败');
      expect(
        progress.status,
        ReaderDownloadStatus.completedWithErrors,
        reason: '有未缓存章节时不得因 errorCount == 0 误判 completed',
      );
      expect(content.loaded, <int>[0, 1, 2, 3]);
    });

    test('目录加载失败：状态 failed，已缓存保留，resume 可重试', () async {
      final content = _FakeContent(cached: <int>{0})..tocFails = true;
      final store = ReaderDownloadStore(storage: InMemoryReaderStorage());
      final manager = makeManager(content: content, store: store);
      addTearDown(manager.dispose);

      await manager.start(book);

      var progress = manager.progressFor(book.id)!;
      expect(progress.status, ReaderDownloadStatus.failed);
      expect(progress.errorCount, 0, reason: '任务级失败不计入失败章节数');
      expect(progress.done, 0);
      expect(content.loaded, isEmpty);

      content.tocFails = false;
      await manager.resume();

      progress = manager.progressFor(book.id)!;
      expect(progress.status, ReaderDownloadStatus.completed);
      expect(progress.errorCount, 0);
      expect(content.loaded, <int>[1, 2, 3], reason: '已缓存章节跳过');
      expect(progress.done, 4);
    });

    test('演示书籍（正文内置）直接记为完成，不抓取章节', () async {
      final content = _FakeContent();
      final store = ReaderDownloadStore(storage: InMemoryReaderStorage());
      final manager = makeManager(content: content, store: store);
      addTearDown(manager.dispose);

      await manager.start(demoBook);

      final progress = manager.progressFor(demoBook.id)!;
      expect(progress.status, ReaderDownloadStatus.completed);
      expect(progress.total, 4);
      expect(progress.done, 4);
      expect(content.loaded, isEmpty);
    });

    test('每章进度写入存储，完成后持久化为 completed', () async {
      final storage = InMemoryReaderStorage();
      final store = ReaderDownloadStore(storage: storage);
      final content = _FakeContent();
      final manager = makeManager(content: content, store: store);
      addTearDown(manager.dispose);

      await manager.start(book);

      final stored = await store.load(book.id);
      expect(stored, isNotNull);
      expect(stored!.status, ReaderDownloadStatus.completed);
      expect(stored.total, 4);
      expect(stored.done, 4);
      expect(
        storage.snapshot.keys,
        contains(ReaderDownloadStore.keyFor(book.id)),
      );
    });

    test('start 立即把 running 写盘：重启后恢复为 paused 等待继续', () async {
      final gate = Completer<void>();
      final storage = InMemoryReaderStorage();
      final store = ReaderDownloadStore(storage: storage);
      final content = _FakeContent(gate: gate);
      final manager = makeManager(content: content, store: store);
      addTearDown(manager.dispose);

      final running = manager.start(book);
      await pumpUntil(() => content.loaded.length == 1);
      expect(
        (await store.load(book.id))!.status,
        ReaderDownloadStatus.running,
        reason: 'running 必须落盘，否则重启后任务像是从未开始',
      );

      // 模拟进程被杀后重启：同一份存储交给新管理器恢复。
      final restarted = makeManager(content: content, store: store);
      addTearDown(restarted.dispose);
      await restarted.restore(<BookshelfBook>[book]);
      expect(
        restarted.progressFor(book.id)!.status,
        ReaderDownloadStatus.paused,
      );
      expect(
        (await store.load(book.id))!.status,
        ReaderDownloadStatus.paused,
        reason: '降级后的 paused 写回存储',
      );

      gate.complete();
      await running;
    });

    test('进度变化通知监听者', () async {
      final content = _FakeContent();
      final store = ReaderDownloadStore(storage: InMemoryReaderStorage());
      final manager = makeManager(content: content, store: store);
      addTearDown(manager.dispose);
      var notifications = 0;
      manager.addListener(() => notifications += 1);

      await manager.start(book);

      expect(notifications, greaterThan(0));
      expect(manager.hasRunningDownload, isFalse);
    });
  });

  group('暂停 / 继续 / 取消', () {
    test('暂停：当前章完成后不再继续；继续后从第一个未缓存章节补齐', () async {
      final gate = Completer<void>();
      final content = _FakeContent(gate: gate);
      final store = ReaderDownloadStore(storage: InMemoryReaderStorage());
      final manager = makeManager(content: content, store: store);
      addTearDown(manager.dispose);

      final running = manager.start(book);
      await pumpUntil(() => content.loaded.length == 1);
      expect(manager.isDownloading(book.id), isTrue);
      expect(manager.progressFor(book.id)!.currentIndex, 0);

      await manager.pause();

      expect(manager.progressFor(book.id)!.status, ReaderDownloadStatus.paused);
      expect(manager.isDownloading(book.id), isFalse);
      gate.complete();
      await running;

      expect(content.loaded, <int>[0], reason: '当前章之后不再继续后续章节');
      var progress = manager.progressFor(book.id)!;
      expect(progress.status, ReaderDownloadStatus.paused);
      expect(progress.done, 1);
      expect(content.cached, <int>{0});
      expect((await store.load(book.id))!.status, ReaderDownloadStatus.paused);

      // 继续：从第一个未缓存章节（1）开始补齐。
      await manager.resume();

      expect(content.loaded, <int>[0, 1, 2, 3]);
      progress = manager.progressFor(book.id)!;
      expect(progress.status, ReaderDownloadStatus.completed);
      expect(progress.done, 4);
      expect(progress.errorCount, 0);
    });

    test('暂停后立即继续不会产生第二个下载循环', () async {
      final gate = Completer<void>();
      final content = _FakeContent(gate: gate);
      final store = ReaderDownloadStore(storage: InMemoryReaderStorage());
      final manager = makeManager(content: content, store: store);
      addTearDown(manager.dispose);

      final running = manager.start(book);
      await pumpUntil(() => content.loaded.length == 1);
      await manager.pause();
      final resumed = manager.resume();
      gate.complete();
      await Future.wait(<Future<void>>[running, resumed]);

      expect(content.maxActiveLoads, 1);
      expect(content.loaded, <int>[0, 1, 2, 3]);
      expect(
        manager.progressFor(book.id)!.status,
        ReaderDownloadStatus.completed,
      );
    });

    test('取消：停止调度、状态 cancelled，已缓存保留，resume 无效', () async {
      final gate = Completer<void>();
      final content = _FakeContent(gate: gate);
      final store = ReaderDownloadStore(storage: InMemoryReaderStorage());
      final manager = makeManager(content: content, store: store);
      addTearDown(manager.dispose);

      final running = manager.start(book);
      await pumpUntil(() => content.loaded.length == 1);
      await manager.cancel();
      expect(
        manager.progressFor(book.id)!.status,
        ReaderDownloadStatus.cancelled,
      );
      expect(manager.isDownloading(book.id), isFalse);
      gate.complete();
      await running;

      expect(content.loaded, <int>[0]);
      expect(content.cached, <int>{0}, reason: '已缓存章节保留');
      var progress = manager.progressFor(book.id)!;
      expect(progress.status, ReaderDownloadStatus.cancelled);
      expect(progress.currentIndex, -1);
      expect(progress.done, 1);
      expect(
        (await store.load(book.id))!.status,
        ReaderDownloadStatus.cancelled,
      );

      // 取消后 resume 不生效。
      await manager.resume();
      expect(content.loaded, <int>[0]);
      expect(
        manager.progressFor(book.id)!.status,
        ReaderDownloadStatus.cancelled,
      );

      // 再次开始：从第一章起跳过已缓存章节重新下载。
      await manager.start(book);
      expect(content.loaded, <int>[0, 1, 2, 3]);
      progress = manager.progressFor(book.id)!;
      expect(progress.status, ReaderDownloadStatus.completed);
      expect(progress.done, 4);
    });

    test('暂停中 start 等价于继续，错误计数保留', () async {
      final gate = Completer<void>();
      final content = _FakeContent(gate: gate, failing: <int>{1});
      final store = ReaderDownloadStore(storage: InMemoryReaderStorage());
      final manager = makeManager(content: content, store: store);
      addTearDown(manager.dispose);

      final running = manager.start(book);
      await pumpUntil(() => content.loaded.length == 1);
      await manager.pause();
      gate.complete();
      await running;
      expect(manager.progressFor(book.id)!.done, 1);

      final restarted = manager.start(book);
      await restarted;

      final progress = manager.progressFor(book.id)!;
      expect(progress.status, ReaderDownloadStatus.completedWithErrors);
      expect(progress.errorCount, 1);
      expect(content.loaded, <int>[0, 1, 2, 3]);
      expect(progress.done, 3);
    });

    test('没有任务时无参 pause / resume / cancel 是空操作', () async {
      final content = _FakeContent();
      final store = ReaderDownloadStore(storage: InMemoryReaderStorage());
      final manager = makeManager(content: content, store: store);
      addTearDown(manager.dispose);

      await manager.pause();
      await manager.resume();
      await manager.cancel();

      expect(manager.progress, isEmpty);
      expect(content.loaded, isEmpty);
    });

    test('循环退出窗口内 resume：接续新循环而不是停在 running', () async {
      final bridge = _GatedStopBridge();
      final content = _FakeContent()..failCachedIndexes = true;
      final store = ReaderDownloadStore(storage: InMemoryReaderStorage());
      late final ReaderDownloadManager manager;
      Future<void>? resumed;
      bridge.onStop = () {
        if (resumed != null) return;
        // 旧循环还在等停止前台通知时恢复：此刻 job.loop 仍是指向即将退出的旧循环。
        resumed = manager.resume();
      };
      manager = makeManager(content: content, store: store, bridge: bridge);
      addTearDown(manager.dispose);

      final running = manager.start(book);
      await pumpUntil(() => bridge.stopCalls == 1);
      expect(
        manager.progressFor(book.id)!.status,
        ReaderDownloadStatus.running,
        reason: '旧循环尚未退出时已恢复为 running',
      );
      expect(resumed, isNotNull);

      content.failCachedIndexes = false;
      bridge.stopGate.complete();
      await running;
      await resumed;

      expect(
        manager.progressFor(book.id)!.status,
        ReaderDownloadStatus.completed,
        reason: '接续的新循环应把剩余章节跑完，而不是停在 running 且无循环',
      );
      expect(content.loaded, <int>[0, 1, 2, 3]);
      expect(manager.isDownloading(book.id), isFalse);
    });

    test('终态不可被取消改写：completed 保持 completed', () async {
      final content = _FakeContent();
      final store = ReaderDownloadStore(storage: InMemoryReaderStorage());
      final manager = makeManager(content: content, store: store);
      addTearDown(manager.dispose);

      await manager.start(book);
      expect(
        manager.progressFor(book.id)!.status,
        ReaderDownloadStatus.completed,
      );

      await manager.cancel();
      await manager.cancel(book.id);

      expect(
        manager.progressFor(book.id)!.status,
        ReaderDownloadStatus.completed,
      );
      expect(
        (await store.load(book.id))!.status,
        ReaderDownloadStatus.completed,
      );
    });

    test('取消后重新开始会重新加载目录，不复用旧目录', () async {
      final gate = Completer<void>();
      final content = _FakeContent(gate: gate);
      final store = ReaderDownloadStore(storage: InMemoryReaderStorage());
      final manager = makeManager(content: content, store: store);
      addTearDown(manager.dispose);

      final running = manager.start(book);
      await pumpUntil(() => content.loaded.length == 1);
      expect(content.tocCalls, 1);
      await manager.cancel();
      gate.complete();
      await running;

      await manager.start(book);
      expect(content.tocCalls, 2, reason: '重新开始应重新加载目录');
      expect(
        manager.progressFor(book.id)!.status,
        ReaderDownloadStatus.completed,
      );
      expect(content.loaded, <int>[0, 1, 2, 3]);
    });
  });

  group('与章节预加载互斥', () {
    test('下载运行期间 isDownloadingBook 为 true，暂停后放行', () async {
      final gate = Completer<void>();
      final content = _FakeContent(gate: gate);
      final store = ReaderDownloadStore(storage: InMemoryReaderStorage());
      final manager = makeManager(content: content, store: store);
      addTearDown(manager.dispose);
      // 与 main.dart 相同接法：仓库的预取互斥钩子接到管理器。
      content.isDownloadingBook = manager.isDownloading;

      expect(content.isDownloadingBook!(book.id), isFalse);

      final running = manager.start(book);
      await pumpUntil(() => content.loaded.length == 1);
      expect(content.isDownloadingBook!(book.id), isTrue);

      await manager.pause();
      expect(content.isDownloadingBook!(book.id), isFalse);
      expect(content.isDownloadingBook!('其它书'), isFalse);

      gate.complete();
      await running;
      expect(content.isDownloadingBook!(book.id), isFalse);
    });
  });

  group('持久化恢复', () {
    test('启动恢复：running 降级为 paused 并写回，继续后从第一个未缓存章节补齐', () async {
      final storage = InMemoryReaderStorage();
      final store = ReaderDownloadStore(storage: storage);
      final content = _FakeContent(cached: <int>{0, 1});
      final manager = makeManager(content: content, store: store);
      addTearDown(manager.dispose);
      await store.save(
        ReaderDownloadProgress(
          bookId: book.id,
          total: 4,
          done: 2,
          currentIndex: 2,
          errorCount: 0,
          status: ReaderDownloadStatus.running,
          updatedAt: now,
        ),
      );

      await manager.restore(<BookshelfBook>[book]);

      var restored = manager.progressFor(book.id)!;
      expect(restored.status, ReaderDownloadStatus.paused);
      expect(restored.currentIndex, -1);
      expect(restored.done, 2);
      expect(restored.total, 4);
      expect(manager.isDownloading(book.id), isFalse);
      expect(content.loaded, isEmpty, reason: '恢复不自动联网抓取');
      expect((await store.load(book.id))!.status, ReaderDownloadStatus.paused);

      // 无参 resume 作用于恢复出来的那本书。
      await manager.resume();

      restored = manager.progressFor(book.id)!;
      expect(restored.status, ReaderDownloadStatus.completed);
      expect(restored.done, 4);
      expect(content.loaded, <int>[2, 3]);
    });

    test('恢复不覆盖内存中已有的进度', () async {
      final storage = InMemoryReaderStorage();
      final store = ReaderDownloadStore(storage: storage);
      final content = _FakeContent();
      final manager = makeManager(content: content, store: store);
      addTearDown(manager.dispose);

      await manager.start(book);
      expect(
        manager.progressFor(book.id)!.status,
        ReaderDownloadStatus.completed,
      );

      // 磁盘上放一份「运行中」的旧记录：restore 不能用它覆盖内存中的进度。
      await store.save(
        ReaderDownloadProgress(
          bookId: book.id,
          total: 4,
          done: 1,
          status: ReaderDownloadStatus.running,
          updatedAt: now,
        ),
      );
      await manager.restore(<BookshelfBook>[book]);

      final progress = manager.progressFor(book.id)!;
      expect(progress.status, ReaderDownloadStatus.completed);
      expect(progress.done, 4);
    });

    test('没有持久化记录的书在恢复后保持无进度', () async {
      final content = _FakeContent();
      final store = ReaderDownloadStore(storage: InMemoryReaderStorage());
      final manager = makeManager(content: content, store: store);
      addTearDown(manager.dispose);

      await manager.restore(<BookshelfBook>[book]);

      expect(manager.progressFor(book.id), isNull);
      expect(manager.progress, isEmpty);
      expect(content.loaded, isEmpty);
    });

    test('恢复出的 idle 记录不抢占当前任务', () async {
      final now2 = DateTime.fromMillisecondsSinceEpoch(1700000500000);
      final other = BookshelfBook(
        id: BookshelfBook.networkId(
          'https://text.test',
          'https://text.test/book/2',
        ),
        title: '另一本书',
        author: '作者',
        origin: BookOrigin.network,
        sourceUrl: 'https://text.test',
        bookUrl: 'https://text.test/book/2',
        addedAt: now2,
      );
      final storage = InMemoryReaderStorage();
      final store = ReaderDownloadStore(storage: storage);
      final content = _FakeContent(cached: <int>{0});
      final manager = makeManager(content: content, store: store);
      addTearDown(manager.dispose);

      await store.save(
        ReaderDownloadProgress(
          bookId: book.id,
          total: 4,
          status: ReaderDownloadStatus.idle,
          updatedAt: now,
        ),
      );
      await store.save(
        ReaderDownloadProgress(
          bookId: other.id,
          total: 4,
          done: 1,
          status: ReaderDownloadStatus.paused,
          updatedAt: now,
        ),
      );

      await manager.restore(<BookshelfBook>[book, other]);
      expect(
        manager.progressFor(book.id)!.status,
        ReaderDownloadStatus.idle,
      );

      // 无参 resume 应作用于真正暂停中的那本书，而不是 idle 记录。
      await manager.resume();

      expect(
        manager.progressFor(other.id)!.status,
        ReaderDownloadStatus.completed,
      );
      expect(manager.progressFor(book.id)!.status, ReaderDownloadStatus.idle);
      expect(content.loaded, <int>[1, 2, 3]);
    });
  });

  group('平台通知桥', () {
    test('Android：开始/更新/停止通知按调用顺序发出', () async {
      final bridge = _RecordingBridge();
      final content = _FakeContent();
      final store = ReaderDownloadStore(storage: InMemoryReaderStorage());
      final manager = makeManager(
        content: content,
        store: store,
        bridge: bridge,
      );
      addTearDown(manager.dispose);

      await manager.start(book);

      expect(bridge.calls.first, 'start:${book.id}:4:测试书');
      expect(bridge.calls.last, 'stop:${book.id}');
      expect(
        bridge.calls.where((call) => call.startsWith('update:')).toList(),
        <String>[
          'update:${book.id}:1/4',
          'update:${book.id}:2/4',
          'update:${book.id}:3/4',
          'update:${book.id}:4/4',
        ],
      );
    });

    test('非 Android：平台桥是空操作，不影响下载', () async {
      final content = _FakeContent();
      final store = ReaderDownloadStore(storage: InMemoryReaderStorage());
      final manager = makeManager(content: content, store: store);
      addTearDown(manager.dispose);

      await manager.start(book);

      expect(
        manager.progressFor(book.id)!.status,
        ReaderDownloadStatus.completed,
      );
      expect(content.loaded, <int>[0, 1, 2, 3]);
    });

    test('平台桥抛错不影响下载状态与进度', () async {
      final content = _FakeContent();
      final store = ReaderDownloadStore(storage: InMemoryReaderStorage());
      final manager = makeManager(
        content: content,
        store: store,
        bridge: _ThrowingBridge(),
      );
      addTearDown(manager.dispose);

      await manager.start(book);

      final progress = manager.progressFor(book.id)!;
      expect(progress.status, ReaderDownloadStatus.completed);
      expect(progress.done, 4);
      expect(progress.errorCount, 0);
      expect(content.loaded, <int>[0, 1, 2, 3]);
    });

    test('存储读写抛错不影响下载（内存状态为真源）', () async {
      final content = _FakeContent();
      final store = _ThrowingStore();
      final manager = makeManager(content: content, store: store);
      addTearDown(manager.dispose);

      // 恢复阶段读取抛错：跳过这本书，不写入假状态。
      await manager.restore(<BookshelfBook>[book]);
      expect(manager.progressFor(book.id), isNull);

      await manager.start(book);

      final progress = manager.progressFor(book.id)!;
      expect(progress.status, ReaderDownloadStatus.completed);
      expect(progress.done, 4);
      expect(content.loaded, <int>[0, 1, 2, 3]);
      expect(store.saveCalls, greaterThan(0));
    });
  });
}

/// 可控的内容仓库替身：只实现整本下载用到的三个入口，不联网、不触碰磁盘。
class _FakeContent extends ReaderContentRepository {
  _FakeContent({
    Set<int> cached = const <int>{},
    this.failing = const <int>{},
    this.empty = const <int>{},
    this.gate,
  }) : _cached = <int>{...cached},
       super(storage: InMemoryReaderStorage());

  /// 固定 4 章目录。
  static const List<String> titles = <String>[
    '第 1 章',
    '第 2 章',
    '第 3 章',
    '第 4 章',
  ];

  final Set<int> _cached;

  /// 抓取必然失败的章节序号。
  final Set<int> failing;

  /// 返回空正文（不写缓存）的章节序号。
  final Set<int> empty;

  /// 非空时每章抓取都等待它完成，用于验证暂停 / 取消的时序。
  final Completer<void>? gate;

  /// 按章节序号挂起的门：抓到该章时先等待对应 Completer，用于构造
  /// 「失败后又补齐」等逐章时序（[gate] 是全书共用，只能整体等待）。
  final Map<int, Completer<void>> gates = <int, Completer<void>>{};

  /// 已抓取的章节序号（按顺序）。
  final List<int> loaded = <int>[];

  int tocCalls = 0;
  bool tocFails = false;
  bool failCachedIndexes = false;
  int activeLoads = 0;
  int maxActiveLoads = 0;

  Set<int> get cached => Set<int>.of(_cached);

  @override
  Future<List<ChapterInfo>> loadTocFor(ContentBookRef ref, {String origin = 'user'}) async {
    tocCalls += 1;
    if (tocFails) throw const ReaderLoadException('目录加载失败');
    return <ChapterInfo>[
      for (var index = 0; index < titles.length; index++)
        ChapterInfo(title: titles[index], url: 'https://text.test/c/$index'),
    ];
  }

  @override
  Future<Set<int>> cachedChapterIndexes(String bookId) async {
    if (failCachedIndexes) throw StateError('缓存索引读取失败');
    return Set<int>.of(_cached);
  }

  @override
  Future<ChapterText> loadChapterFor(ContentBookRef ref, int index) async {
    activeLoads += 1;
    if (activeLoads > maxActiveLoads) maxActiveLoads = activeLoads;
    loaded.add(index);
    try {
      final pending = gate;
      if (pending != null) await pending.future;
      final chapterGate = gates[index];
      if (chapterGate != null) await chapterGate.future;
      if (failing.contains(index)) {
        throw const ReaderLoadException('抓取失败');
      }
      if (empty.contains(index)) {
        return ChapterText(title: titles[index], content: '', fromCache: false);
      }
      _cached.add(index);
      return ChapterText(
        title: titles[index],
        content: '正文：第 ${index + 1} 章',
        fromCache: false,
        updatedAt: DateTime.fromMillisecondsSinceEpoch(1700000000000),
      );
    } finally {
      activeLoads -= 1;
    }
  }
}

/// 记录平台桥调用顺序的替身（视为 Android）。
class _RecordingBridge extends ReaderDownloadBridge {
  _RecordingBridge() : super(platform: TargetPlatform.android);

  final List<String> calls = <String>[];

  @override
  Future<void> startForeground({
    required String bookId,
    required String title,
    required int total,
  }) async {
    calls.add('start:$bookId:$total:$title');
  }

  @override
  Future<void> updateProgress({
    required String bookId,
    required String title,
    required int total,
    required int done,
  }) async {
    calls.add('update:$bookId:$done/$total');
  }

  @override
  Future<void> stop({required String bookId}) async {
    calls.add('stop:$bookId');
  }
}

/// 所有平台通知调用都抛错的桥：验证管理器兜底，不污染下载状态。
class _ThrowingBridge extends ReaderDownloadBridge {
  _ThrowingBridge() : super(platform: TargetPlatform.android);

  @override
  Future<void> startForeground({
    required String bookId,
    required String title,
    required int total,
  }) async {
    throw StateError('前台通知启动失败');
  }

  @override
  Future<void> updateProgress({
    required String bookId,
    required String title,
    required int total,
    required int done,
  }) async {
    throw StateError('前台通知更新失败');
  }

  @override
  Future<void> stop({required String bookId}) async {
    throw StateError('前台通知取消失败');
  }
}

/// 读写都抛错的存储替身（真实 [ReaderDownloadStore] 自身吞异常，这里模拟
/// 顶层存储实现直接抛出的情形）。
class _ThrowingStore extends ReaderDownloadStore {
  _ThrowingStore() : super(storage: InMemoryReaderStorage());

  int saveCalls = 0;

  @override
  Future<ReaderDownloadProgress?> load(String bookId) async {
    throw StateError('下载状态读取失败');
  }

  @override
  Future<void> save(ReaderDownloadProgress progress) async {
    saveCalls += 1;
    throw StateError('下载状态写入失败');
  }
}

/// 停止前台通知会被挂起的桥：用于构造「旧循环退出窗口内 resume」的竞态。
class _GatedStopBridge extends ReaderDownloadBridge {
  _GatedStopBridge() : super(platform: TargetPlatform.android);

  final Completer<void> stopGate = Completer<void>();
  final List<String> calls = <String>[];
  int stopCalls = 0;
  void Function()? onStop;

  @override
  Future<void> startForeground({
    required String bookId,
    required String title,
    required int total,
  }) async {
    calls.add('start:$bookId:$total');
  }

  @override
  Future<void> updateProgress({
    required String bookId,
    required String title,
    required int total,
    required int done,
  }) async {
    calls.add('update:$bookId:$done/$total');
  }

  @override
  Future<void> stop({required String bookId}) async {
    stopCalls += 1;
    calls.add('stop:$bookId');
    onStop?.call();
    await stopGate.future;
  }
}
