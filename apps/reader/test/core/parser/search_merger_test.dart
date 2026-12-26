import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/parser/parser.dart';

SearchBook _book({
  required String name,
  required String author,
  String origin = '',
  String? bookUrl,
  String? originName,
}) {
  return SearchBook(
    name: name,
    author: author,
    bookUrl: bookUrl ?? '$origin/book',
    origin: origin,
    originName: originName ?? origin,
  );
}

void main() {
  group('normalizeSearchKeyPart', () {
    test('去首尾空白并把连续空白折叠为单个空格', () {
      expect(normalizeSearchKeyPart('  剑来  '), '剑来');
      expect(normalizeSearchKeyPart('烽火\t 戏诸侯\n'), '烽火 戏诸侯');
      expect(normalizeSearchKeyPart(''), '');
      expect(normalizeSearchKeyPart('   '), '');
    });
  });

  group('mergeSearchResults', () {
    test('同书名+同作者跨源合并为一组，组内保序并按来源去重', () {
      final groups = mergeSearchResults(<SearchBook>[
        _book(
          name: '剑来',
          author: '烽火戏诸侯',
          origin: 'https://a.test',
          originName: '源A',
        ),
        _book(
          name: '雪中悍刀行',
          author: '烽火戏诸侯',
          origin: 'https://b.test',
          originName: '源B',
        ),
        _book(
          name: '剑来',
          author: '烽火戏诸侯',
          origin: 'https://b.test',
          originName: '源B',
        ),
        _book(
          name: '剑来',
          author: '烽火戏诸侯',
          origin: 'https://a.test',
          originName: '源A',
        ),
      ]);

      expect(groups, hasLength(2));
      final jianlai = groups.first;
      expect(jianlai.name, '剑来');
      expect(jianlai.author, '烽火戏诸侯');
      expect(jianlai.sourceCount, 2);
      expect(jianlai.entries.map((e) => e.origin).toList(), <String>[
        'https://a.test',
        'https://b.test',
      ]);
      expect(jianlai.origins, <String>['https://a.test', 'https://b.test']);
      expect(jianlai.originNames, <String>['源A', '源B']);
      expect(jianlai.primary.origin, 'https://a.test');
      expect(groups[1].name, '雪中悍刀行');
      expect(groups[1].sourceCount, 1);
    });

    test('书名/作者存在空白差异时仍归并', () {
      final groups = mergeSearchResults(<SearchBook>[
        _book(name: '  剑来 ', author: '烽火  戏诸侯', origin: 'https://a.test'),
        _book(name: '剑来', author: '烽火 戏诸侯', origin: 'https://b.test'),
      ]);

      expect(groups, hasLength(1));
      expect(groups.single.sourceCount, 2);
      expect(groups.single.origins, <String>[
        'https://a.test',
        'https://b.test',
      ]);
    });

    test('作者缺失（空串/仅空白）时保留各来源条目，不合并', () {
      final groups = mergeSearchResults(<SearchBook>[
        _book(name: '剑来', author: '', origin: 'https://a.test'),
        _book(name: '剑来', author: '   ', origin: 'https://b.test'),
        _book(name: '剑来', author: '', origin: 'https://c.test'),
      ]);

      expect(groups, hasLength(3));
      for (final group in groups) {
        expect(group.sourceCount, 1);
        expect(group.name, '剑来');
      }
    });

    test('书名缺失/仅空白时同样不合并', () {
      final groups = mergeSearchResults(<SearchBook>[
        _book(name: '', author: '作者甲', origin: 'https://a.test'),
        _book(name: '  ', author: '作者甲', origin: 'https://b.test'),
      ]);

      expect(groups, hasLength(2));
      expect(groups.every((g) => g.sourceCount == 1), isTrue);
    });

    test('来源为空时保留全部条目；同源重复只保留首个', () {
      final groups = mergeSearchResults(<SearchBook>[
        _book(name: '同名', author: '同作者', origin: '', bookUrl: 'u1'),
        _book(name: '同名', author: '同作者', origin: '', bookUrl: 'u2'),
        _book(
          name: '同名',
          author: '同作者',
          origin: 'https://a.test',
          bookUrl: 'u3',
        ),
        _book(
          name: '同名',
          author: '同作者',
          origin: 'https://a.test',
          bookUrl: 'u4',
        ),
      ]);

      expect(groups, hasLength(1));
      expect(groups.single.sourceCount, 3);
      expect(groups.single.entries.map((e) => e.bookUrl).toList(), <String>[
        'u1',
        'u2',
        'u3',
      ]);
      expect(groups.single.origins, <String>['https://a.test']);
    });

    test('不同作者或不同书名分属不同组，按首次出现顺序', () {
      final groups = mergeSearchResults(<SearchBook>[
        _book(name: '甲', author: '一', origin: 'https://s1.test'),
        _book(name: '乙', author: '二', origin: 'https://s2.test'),
        _book(name: '甲', author: '二', origin: 'https://s3.test'),
        _book(name: '甲', author: '一', origin: 'https://s4.test'),
      ]);

      expect(groups.map((g) => '${g.name}/${g.author}').toList(), <String>[
        '甲/一',
        '乙/二',
        '甲/二',
      ]);
      expect(groups[0].sourceCount, 2);
      expect(groups[1].sourceCount, 1);
      expect(groups[2].sourceCount, 1);
    });

    test('空输入返回空列表', () {
      expect(mergeSearchResults(const <SearchBook>[]), isEmpty);
    });
  });
}
