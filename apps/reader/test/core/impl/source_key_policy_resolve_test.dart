import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/impl/source_key_policy.dart';
import 'package:legado_cross/core/legado_core.dart';

const String _url = 'https://example.test/same';

BookSource _source(String url, String name, {String? sourceKey}) =>
    BookSource(bookSourceUrl: url, sourceKey: sourceKey, bookSourceName: name);

void main() {
  group('ImportedSourceKeyIndex.resolve 连续解析稳定性', () {
    test('空索引对同一 (url, name) 连续 resolve 返回同一个主键', () {
      final index = ImportedSourceKeyIndex(const <BookSource>[]);
      final first = index.resolve(canonicalUrl: _url, name: '甲');
      expect(first, _url);
      expect(index.resolve(canonicalUrl: _url, name: '甲'), first);
      expect(index.resolve(canonicalUrl: _url, name: '甲'), first);
    });

    test('主键已占用时，同一新名称连续 resolve 返回同一个异名键', () {
      final index = ImportedSourceKeyIndex(<BookSource>[_source(_url, '甲')]);
      final variant = index.resolve(canonicalUrl: _url, name: '乙');
      expect(variant, BookSource.variantKey(_url, '乙'));
      expect(index.resolve(canonicalUrl: _url, name: '乙'), variant);
      expect(index.resolve(canonicalUrl: _url, name: ' 乙 '), variant);
    });

    test('同址多个名称各自稳定且互不相同；重复解析不改变已分配结果', () {
      final index = ImportedSourceKeyIndex(const <BookSource>[]);
      final keyA = index.resolve(canonicalUrl: _url, name: '甲');
      final keyB = index.resolve(canonicalUrl: _url, name: '乙');
      final keyC = index.resolve(canonicalUrl: _url, name: '丙');
      expect(keyA, _url);
      expect(keyB, BookSource.variantKey(_url, '乙'));
      expect(keyC, BookSource.variantKey(_url, '丙'));
      expect(<String>{keyA, keyB, keyC}.length, 3);

      expect(index.resolve(canonicalUrl: _url, name: '甲'), keyA);
      expect(index.resolve(canonicalUrl: _url, name: '乙'), keyB);
      expect(index.resolve(canonicalUrl: _url, name: '丙'), keyC);
    });

    test('超长 url 分配的有界键连续 resolve 稳定', () {
      final longUrl = 'https://example.test/${'a' * 3000}';
      final index = ImportedSourceKeyIndex(const <BookSource>[]);
      final key = index.resolve(canonicalUrl: longUrl, name: '甲');
      expect(key, isNot(longUrl));
      expect(key.length, lessThanOrEqualTo(BookSource.maxSourceKeyLength));
      expect(index.resolve(canonicalUrl: longUrl, name: '甲'), key);
    });
  });

  group('ImportedSourceKeyIndex.resolve 与已登记条目', () {
    test('已登记的同址同名条目沿用其键（含异名键）', () {
      final keyB = BookSource.variantKey(_url, '乙');
      final index = ImportedSourceKeyIndex(<BookSource>[
        _source(_url, '甲'),
        _source(_url, '乙', sourceKey: keyB),
      ]);
      expect(index.resolve(canonicalUrl: _url, name: '甲'), _url);
      expect(index.resolve(canonicalUrl: _url, name: '乙'), keyB);
      expect(index.resolve(canonicalUrl: _url, name: '乙'), keyB);
    });

    test('同址同名同时存在主键与异名条目时主键条目优先', () {
      final variant = BookSource.variantKey(_url, '甲');
      final primaryFirst = ImportedSourceKeyIndex(<BookSource>[
        _source(_url, '甲'),
        _source(_url, '甲', sourceKey: variant),
      ]);
      expect(primaryFirst.resolve(canonicalUrl: _url, name: '甲'), _url);

      final variantFirst = ImportedSourceKeyIndex(<BookSource>[
        _source(_url, '甲', sourceKey: variant),
        _source(_url, '甲'),
      ]);
      expect(variantFirst.resolve(canonicalUrl: _url, name: '甲'), _url);
    });

    test('已改名条目保留旧键：旧名重新解析避开占用并保持稳定', () {
      final oldKey = BookSource.variantKey(_url, '乙');
      // 乙已改名为乙改，但仍占用旧异名键。
      final index = ImportedSourceKeyIndex(<BookSource>[
        _source(_url, '甲'),
        _source(_url, '乙改', sourceKey: oldKey),
      ]);
      expect(index.resolve(canonicalUrl: _url, name: '乙改'), oldKey);

      final reimported = index.resolve(canonicalUrl: _url, name: '乙');
      expect(reimported, '$oldKey~2');
      expect(index.resolve(canonicalUrl: _url, name: '乙'), reimported);
      // 旧名重新分配不影响已改名条目。
      expect(index.resolve(canonicalUrl: _url, name: '乙改'), oldKey);
    });

    test('resolve 后再 register 已分配书源不改变解析结果', () {
      final index = ImportedSourceKeyIndex(const <BookSource>[]);
      final keyA = index.resolve(canonicalUrl: _url, name: '甲');
      final keyB = index.resolve(canonicalUrl: _url, name: '乙');
      index.register(_source(_url, '甲', sourceKey: keyA));
      index.register(_source(_url, '乙', sourceKey: keyB));
      expect(index.resolve(canonicalUrl: _url, name: '甲'), keyA);
      expect(index.resolve(canonicalUrl: _url, name: '乙'), keyB);
    });

    test('与逐条 resolveImportedSourceKey 结果一致', () {
      final existing = <BookSource>[
        _source(_url, '甲'),
        _source(_url, '乙', sourceKey: BookSource.variantKey(_url, '乙')),
      ];
      final index = ImportedSourceKeyIndex(existing);
      for (final name in <String>['甲', '乙', '丙']) {
        expect(
          index.resolve(canonicalUrl: _url, name: name),
          resolveImportedSourceKey(
            canonicalUrl: _url,
            name: name,
            existingSources: existing,
          ),
          reason: 'name=$name',
        );
      }
    });
  });
}
