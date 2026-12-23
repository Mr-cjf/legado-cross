import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/data/demo_books.dart';
import 'package:legado_cross/features/reader/data/reader_models.dart';

void main() {
  test('演示书籍不少于 1 本且 id 唯一', () {
    expect(demoBooks, isNotEmpty);
    final ids = demoBooks.map((book) => book.id).toSet();
    expect(ids.length, demoBooks.length);
  });

  test('每本演示书至少 3 章，章节与正文非空', () {
    for (final book in demoBooks) {
      expect(book.title.trim(), isNotEmpty, reason: '${book.id} 缺书名');
      expect(book.author.trim(), isNotEmpty, reason: '${book.id} 缺作者');
      expect(book.intro.trim(), isNotEmpty, reason: '${book.id} 缺简介');
      expect(book.chapters.length, greaterThanOrEqualTo(3), reason: book.id);

      for (final chapter in book.chapters) {
        expect(chapter.title.trim(), isNotEmpty, reason: book.id);
        expect(chapter.paragraphs, isNotEmpty, reason: chapter.title);
        for (final paragraph in chapter.paragraphs) {
          expect(paragraph.trim(), isNotEmpty, reason: chapter.title);
        }
        expect(chapter.content, contains('\n'), reason: chapter.title);
      }
    }
  });

  test('findDemoBook 按 id 查找', () {
    final first = demoBooks.first;
    expect(findDemoBook(first.id), same(first));
    expect(findDemoBook('demo:not-exists'), isNull);
  });

  test('toShelfBook 生成可上架的演示条目', () {
    final now = DateTime.fromMillisecondsSinceEpoch(1700000000000);
    final demo = demoBooks.first;
    final shelf = demo.toShelfBook(now: now);

    expect(shelf.id, demo.id);
    expect(shelf.title, demo.title);
    expect(shelf.author, demo.author);
    expect(shelf.intro, demo.intro);
    expect(shelf.origin, BookOrigin.demo);
    expect(shelf.isDemo, isTrue);
    expect(shelf.isNetwork, isFalse);
    expect(shelf.addedAt, now);
  });

  test('演示书籍常量 id 与内置数据对应', () {
    expect(findDemoBook(demoBookIdDengXia), isNotNull);
    expect(findDemoBook(demoBookIdXingTu), isNotNull);
  });
}
