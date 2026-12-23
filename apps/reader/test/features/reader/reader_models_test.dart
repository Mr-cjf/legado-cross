import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/data/reader_models.dart';

void main() {
  final now = DateTime.fromMillisecondsSinceEpoch(1700000000000);

  group('percentLabel', () {
    test('四舍五入并限制在 0%–100%', () {
      expect(percentLabel(0), '0%');
      expect(percentLabel(0.126), '13%');
      expect(percentLabel(0.5), '50%');
      expect(percentLabel(1), '100%');
      expect(percentLabel(-0.4), '0%');
      expect(percentLabel(1.6), '100%');
    });
  });

  group('splitParagraphs', () {
    test('按换行拆分并去掉空白段', () {
      expect(splitParagraphs('第一段\n\n  第二段  \r\n第三段\r\n\r\n'), [
        '第一段',
        '第二段',
        '第三段',
      ]);
    });

    test('空文本与纯空白返回空列表', () {
      expect(splitParagraphs(''), isEmpty);
      expect(splitParagraphs('  \n\n \t '), isEmpty);
    });
  });

  group('BookshelfBook', () {
    test('toJson / tryFromJson 往返保留全部字段', () {
      final book = BookshelfBook(
        id: 'net::https://a.test::https://a.test/b/1',
        title: '山海旧事',
        author: '无名氏',
        intro: '一段简介',
        origin: BookOrigin.network,
        sourceUrl: 'https://a.test',
        bookUrl: 'https://a.test/b/1',
        tocUrl: 'https://a.test/b/1/toc',
        addedAt: now,
      );
      final encoded = jsonDecode(jsonEncode(book.toJson()));
      final restored = BookshelfBook.tryFromJson(encoded);
      expect(restored, isNotNull);
      expect(restored!.id, book.id);
      expect(restored.title, book.title);
      expect(restored.author, book.author);
      expect(restored.intro, book.intro);
      expect(restored.origin, BookOrigin.network);
      expect(restored.isNetwork, isTrue);
      expect(restored.isDemo, isFalse);
      expect(restored.sourceUrl, book.sourceUrl);
      expect(restored.bookUrl, book.bookUrl);
      expect(restored.tocUrl, book.tocUrl);
      expect(restored.addedAt, now);
    });

    test('tryFromJson 对脏数据给出默认值', () {
      expect(BookshelfBook.tryFromJson(null), isNull);
      expect(BookshelfBook.tryFromJson('不是对象'), isNull);
      expect(
        BookshelfBook.tryFromJson(<String, dynamic>{'title': '缺少 id'}),
        isNull,
      );

      final parsed = BookshelfBook.tryFromJson(<String, dynamic>{
        'id': 'demo:x',
        'title': '   ',
        'author': '',
        'origin': 'unknown-origin',
        'addedAt': 0,
      });
      expect(parsed, isNotNull);
      expect(parsed!.title, '未命名书籍');
      expect(parsed.author, '佚名');
      expect(parsed.origin, BookOrigin.demo);
      expect(parsed.addedAt, isNull);
    });

    test('networkId 拼接书源地址与书籍地址', () {
      expect(
        BookshelfBook.networkId('https://s.test', 'https://s.test/b'),
        'net::https://s.test::https://s.test/b',
      );
    });

    test('封面占位字取书名首字', () {
      const book = BookshelfBook(id: 'b', title: '山海旧事', author: '佚名');
      expect(book.coverCharacter, '山');
    });

    test('copyWith 只替换指定字段', () {
      final book = BookshelfBook(
        id: 'b',
        title: '旧名',
        author: '旧作者',
        addedAt: now,
      );
      final renamed = book.copyWith(title: '新名');
      expect(renamed.title, '新名');
      expect(renamed.id, book.id);
      expect(renamed.author, book.author);
      expect(renamed.addedAt, book.addedAt);
    });
  });

  group('ReadingProgress', () {
    test('章节内进度与全书进度', () {
      final progress = ReadingProgress(
        bookId: 'b',
        chapterIndex: 1,
        charOffset: 50,
        chapterLength: 200,
        chapterCount: 4,
        updatedAt: now,
      );
      expect(progress.chapterFraction, closeTo(0.25, 1e-9));
      expect(progress.bookFraction, closeTo(1.25 / 4, 1e-9));
      expect(progress.hasStarted, isTrue);
      expect(progress.isFinished, isFalse);
      expect(progress.percent, 31);
      expect(percentLabel(progress.bookFraction), '31%');
    });

    test('初始状态与已读完的边界', () {
      final fresh = ReadingProgress(bookId: 'b', updatedAt: now);
      expect(fresh.chapterFraction, 0);
      expect(fresh.bookFraction, 0);
      expect(fresh.hasStarted, isFalse);
      expect(fresh.isFinished, isFalse);

      final done = ReadingProgress(
        bookId: 'b',
        chapterIndex: 3,
        charOffset: 200,
        chapterLength: 200,
        chapterCount: 4,
        updatedAt: now,
      );
      expect(done.chapterFraction, 1);
      expect(done.bookFraction, 1);
      expect(done.isFinished, isTrue);
      expect(percentLabel(done.bookFraction), '100%');
    });

    test('章节长度或章节数缺失时不产生除零', () {
      final odd = ReadingProgress(
        bookId: 'b',
        chapterIndex: 2,
        charOffset: 10,
        updatedAt: now,
      );
      expect(odd.chapterFraction, 0);
      expect(odd.bookFraction, 0);
      expect(odd.isFinished, isFalse);
    });

    test('JSON 往返与脏数据清洗', () {
      final progress = ReadingProgress(
        bookId: 'b',
        chapterIndex: 2,
        charOffset: 80,
        chapterLength: 400,
        chapterCount: 10,
        updatedAt: now,
      );
      final restored = ReadingProgress.tryFromJson(
        jsonDecode(jsonEncode(progress.toJson())),
      );
      expect(restored, isNotNull);
      expect(restored!.bookId, progress.bookId);
      expect(restored.chapterIndex, 2);
      expect(restored.charOffset, 80);
      expect(restored.chapterLength, 400);
      expect(restored.chapterCount, 10);
      expect(restored.updatedAt, now);

      expect(
        ReadingProgress.tryFromJson(<String, dynamic>{'chapterIndex': 1}),
        isNull,
      );

      final dirty = ReadingProgress.tryFromJson(<String, dynamic>{
        'bookId': 'b',
        'chapterIndex': -5,
        'charOffset': '不是数字',
        'chapterLength': -1,
        'chapterCount': 99999999999999,
      })!;
      expect(dirty.chapterIndex, 0);
      expect(dirty.charOffset, 0);
      expect(dirty.chapterLength, 0);
      expect(dirty.chapterCount, 1 << 30);
      expect(dirty.updatedAt.millisecondsSinceEpoch, 0);
    });
  });

  group('ChapterInfo 与 ChapterText', () {
    test('ChapterInfo JSON 往返与标题兜底', () {
      const info = ChapterInfo(title: '第一章 起风', url: 'https://a.test/c/1');
      final restored = ChapterInfo.tryFromJson(
        jsonDecode(jsonEncode(info.toJson())),
      );
      expect(restored, isNotNull);
      expect(restored!.title, info.title);
      expect(restored.url, info.url);

      final untitled = ChapterInfo.tryFromJson(<String, dynamic>{
        'title': '  ',
        'url': 'https://a.test/c/2',
      });
      expect(untitled, isNotNull);
      expect(untitled!.title, '未命名章节');
      expect(untitled.url, 'https://a.test/c/2');
    });

    test('ChapterText 段落拆分、字数与 copyWith', () {
      final text = ChapterText(
        title: '第一章',
        content: '第一段\n\n第二段\n第三段\n',
        fromCache: false,
        updatedAt: now,
      );
      expect(text.paragraphs, ['第一段', '第二段', '第三段']);
      expect(text.normalizedContent, '第一段\n第二段\n第三段');
      expect(text.charLength, '第一段\n第二段\n第三段'.length);

      final cached = text.copyWith(fromCache: true);
      expect(cached.fromCache, isTrue);
      expect(cached.title, '第一章');
      expect(cached.content, text.content);
      expect(cached.paragraphs, text.paragraphs);
    });
  });

  group('ShelfFilter', () {
    test('三个筛选都有中文文案', () {
      expect(ShelfFilter.all.label, '全部');
      expect(ShelfFilter.reading.label, '在读');
      expect(ShelfFilter.finished.label, '已读完');
      expect(ShelfFilter.values.length, 3);
    });
  });
}
