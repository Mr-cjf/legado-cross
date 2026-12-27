/// Legado 书源兼容性夹具回归：仅验证夹具数据可读、可被 BookSourceCodec 解码，
/// 且每条书源经 decode -> encode -> decode 后模型语义往返一致。
///
/// 注意：本测试只测试数据可读性与模型往返，不执行任何规则/脚本，也不声称
/// 书源规则可运行。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/legado_core.dart';

/// 定位 `test/core/compat/fixtures/legado_book_source_201.json.gz`。
///
/// 从当前目录逐层向上查找，兼容从仓库根或 `apps/reader` 运行测试。
File _fixtureFile() {
  const maxUpwardLevels = 12;
  final relative = <String>[
    'apps',
    'reader',
    'test',
    'core',
    'compat',
    'fixtures',
    'legado_book_source_201.json.gz',
  ];
  final readerRelative = <String>[
    'test',
    'core',
    'compat',
    'fixtures',
    'legado_book_source_201.json.gz',
  ];
  var directory = Directory.current.absolute;
  for (var level = 0; level < maxUpwardLevels; level++) {
    for (final segments in <List<String>>[relative, readerRelative]) {
      final candidate = File(
        <String>[directory.path, ...segments].join(Platform.pathSeparator),
      );
      if (candidate.existsSync()) return candidate;
    }
    final parent = directory.parent;
    if (parent.path == directory.path) break;
    directory = parent;
  }
  throw StateError(
    '找不到书源兼容性夹具 legado_book_source_201.json.gz：'
    '已从 ${Directory.current.path} 向上查找 $maxUpwardLevels 层。',
  );
}

void main() {
  group('Legado 书源兼容性夹具（数据可读与模型往返）', () {
    late List<Map<String, dynamic>> rawItems;

    setUpAll(() {
      final file = _fixtureFile();
      final bytes = file.readAsBytesSync();
      final jsonText = utf8.decode(gzip.decode(bytes));
      final decoded = jsonDecode(jsonText);
      expect(decoded, isA<List<dynamic>>());
      rawItems = (decoded as List<dynamic>)
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList(growable: false);
    });

    test('解压后是 201 条书源对象的 JSON 数组', () {
      expect(rawItems.length, 201);
      for (var i = 0; i < rawItems.length; i++) {
        expect(rawItems[i], isA<Map<String, dynamic>>(), reason: '第 ${i + 1} 条');
      }
    });

    test('每条书源都能通过 BookSourceCodec decode -> encode -> decode 往返', () {
      for (var i = 0; i < rawItems.length; i++) {
        final original = BookSourceCodec.decode(rawItems[i]);
        final encoded = BookSourceCodec.encode(original);
        final decoded = BookSourceCodec.decode(
          Map<String, dynamic>.from(
            jsonDecode(jsonEncode(encoded)) as Map<String, dynamic>,
          ),
        );
        expect(
          decoded.toJson(),
          equals(original.toJson()),
          reason: '第 ${i + 1} 条（bookSourceUrl=${original.bookSourceUrl}）',
        );
      }
    });

    test('decodeMany 可整体解析 201 条且条数一致', () {
      final file = _fixtureFile();
      final text = utf8.decode(gzip.decode(file.readAsBytesSync()));
      final sources = BookSourceCodec.decodeMany(text);
      expect(sources.length, 201);
    });
  });
}
