import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/parser/verify_search_keywords.dart';

void main() {
  group('kVerifySearchKeywords', () {
    test('固定词表：6 个关键词、非空、去空白且无重复', () {
      expect(kVerifySearchKeywords, <String>['我', '的', '爱', '看', '小说', '完本']);
      for (final keyword in kVerifySearchKeywords) {
        expect(keyword.trim(), isNotEmpty);
        expect(keyword, keyword.trim());
      }
      expect(
        kVerifySearchKeywords.toSet(),
        hasLength(kVerifySearchKeywords.length),
      );
    });
  });

  group('pickVerifyKeyword', () {
    test('注入 randomInt 可固定选词结果，并收到候选数量', () {
      final seenMax = <int>[];
      expect(
        pickVerifyKeyword(
          randomInt: (max) {
            seenMax.add(max);
            return 0;
          },
        ),
        '我',
      );
      expect(
        pickVerifyKeyword(
          randomInt: (max) {
            seenMax.add(max);
            return max - 1;
          },
        ),
        '完本',
      );
      expect(seenMax, <int>[6, 6]);
    });

    test('未注入 randomInt 时从词表随机取词', () {
      for (var i = 0; i < 20; i++) {
        expect(kVerifySearchKeywords, contains(pickVerifyKeyword()));
      }
    });

    test('randomInt 返回 null 或越界值时回退首项', () {
      expect(pickVerifyKeyword(randomInt: (max) => null), '我');
      expect(pickVerifyKeyword(randomInt: (max) => -1), '我');
      expect(pickVerifyKeyword(randomInt: (max) => max), '我');
    });

    test('候选去重并跳过空项后再选词', () {
      final keywords = <String>[' 书 ', '书', '', '   ', '源'];
      int? seenMax;
      final picked = pickVerifyKeyword(
        keywords: keywords,
        randomInt: (max) {
          seenMax = max;
          return max - 1;
        },
      );
      expect(seenMax, 2);
      expect(picked, '源');
    });

    test('候选为空（max <= 0）时回退词表首项', () {
      expect(
        pickVerifyKeyword(
          keywords: const <String>['', '   '],
          randomInt: (max) => 0,
        ),
        kVerifySearchKeywords.first,
      );
      expect(
        pickVerifyKeyword(keywords: const <String>[], randomInt: (max) => 0),
        kVerifySearchKeywords.first,
      );
    });
  });
}
