import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/parser/parser.dart';

BookSource _sourceWithType(int? type) {
  return BookSource.fromJson(<String, dynamic>{
    'bookSourceUrl': 'https://dispatch.test',
    'bookSourceName': '分派源',
    'bookSourceType': ?type,
  });
}

void main() {
  group('source_dispatch（bookSourceType 分派）', () {
    test('仅 bookSourceType == 2 分派为图库漫画图文流', () {
      expect(bookSourceTypeImage, 2);
      expect(readingKindForType(2), SourceReadingKind.image);
      expect(readingKindForType(0), SourceReadingKind.text);
      expect(readingKindForType(1), SourceReadingKind.text);
      expect(readingKindForType(3), SourceReadingKind.text);
      expect(readingKindForType(4), SourceReadingKind.text);
      expect(readingKindForType(-1), SourceReadingKind.text);
      expect(readingKindForType(99), SourceReadingKind.text);
    });

    test('readingKindOf 按书源 bookSourceType 字段分派，缺省为文本', () {
      expect(readingKindOf(_sourceWithType(2)), SourceReadingKind.image);
      expect(readingKindOf(_sourceWithType(0)), SourceReadingKind.text);
      expect(readingKindOf(_sourceWithType(4)), SourceReadingKind.text);
      expect(readingKindOf(_sourceWithType(null)), SourceReadingKind.text);
    });
  });
}
