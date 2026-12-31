import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/services/agent/source_draft_diff.dart';

const String _url = 'https://example.test';

/// 构造一份基础书源，[overrides] 覆盖 / 追加 JSON 字段。
BookSource _source([Map<String, dynamic> overrides = const <String, dynamic>{}]) {
  return BookSource.fromJson(<String, dynamic>{
    'bookSourceUrl': _url,
    'bookSourceName': '示例源',
    'searchUrl': 'https://example.test/search?q={{key}}&page={{page}}',
    'ruleSearch': <String, dynamic>{
      'bookList': '.result',
      'name': 'h3@text',
      'author': '.author@text',
      'bookUrl': 'h3@href',
      'coverUrl': 'img@src',
    },
    ...overrides,
  });
}

void main() {
  group('diffSourceFields', () {
    test('无基底（新建书源）时所有非缺省字段都记为 added', () {
      final changes = diffSourceFields(null, _source());
      expect(changes, isNotEmpty);
      expect(
        changes.every((change) => change.kind == DraftFieldChangeKind.added),
        isTrue,
      );
      expect(
        changes.every(
          (change) => change.before == null && change.after != null,
        ),
        isTrue,
      );

      final fields = changes.map((change) => change.field).toList();
      expect(
        fields,
        containsAll(<String>[
          'bookSourceUrl',
          'bookSourceName',
          'searchUrl',
          'ruleSearch',
        ]),
      );
      // 缺省字段不出现（空规则 / 未设置的字段）。
      expect(fields, isNot(contains('jsLib')));
      expect(fields, isNot(contains('header')));
      expect(fields, isNot(contains('ruleExplore')));
      expect(fields, isNot(contains('ruleToc')));
    });

    test('完全相同的书源不产生任何字段变更', () {
      final baseline = _source();
      final candidate = BookSource.fromJson(baseline.toJson());
      expect(diffSourceFields(baseline, candidate), isEmpty);
    });

    test('新增 / 修改 / 删除分类与计数正确，未变更字段不出现', () {
      final baseline = _source(<String, dynamic>{
        'bookSourceName': '旧版源',
        'searchUrl': 'https://example.test/old?q={{key}}',
        'header': '{"User-Agent":"old"}',
        'jsLib': 'const old = 1;',
        'exploreUrl': '[{"title":"玄幻","url":"/list/{{page}}.html"}]',
      });
      final candidate = _source(<String, dynamic>{
        'bookSourceName': '新版源',
        'searchUrl': 'https://example.test/new?q={{key}}',
        'header': '{"User-Agent":"new"}',
        'bookSourceGroup': '精品',
      });

      final changes = diffSourceFields(baseline, candidate);
      final byField = <String, DraftFieldChange>{
        for (final change in changes) change.field: change,
      };

      // 只列出变更字段：未改动的字段不得出现。
      expect(
        changes.map((change) => change.field).toSet(),
        <String>{
          'bookSourceGroup',
          'bookSourceName',
          'exploreUrl',
          'header',
          'jsLib',
          'searchUrl',
        },
      );
      expect(byField.containsKey('ruleSearch'), isFalse);
      expect(byField.containsKey('bookSourceType'), isFalse);
      expect(byField.containsKey('enabled'), isFalse);

      // 分类。
      expect(
        byField['bookSourceGroup']!.kind,
        DraftFieldChangeKind.added,
      );
      expect(byField['bookSourceGroup']!.before, isNull);
      expect(byField['bookSourceGroup']!.after, '精品');

      expect(
        byField['bookSourceName']!.kind,
        DraftFieldChangeKind.modified,
      );
      expect(byField['bookSourceName']!.before, '旧版源');
      expect(byField['bookSourceName']!.after, '新版源');

      expect(byField['searchUrl']!.kind, DraftFieldChangeKind.modified);
      expect(byField['header']!.kind, DraftFieldChangeKind.modified);

      expect(byField['jsLib']!.kind, DraftFieldChangeKind.removed);
      expect(byField['jsLib']!.before, 'const old = 1;');
      expect(byField['jsLib']!.after, isNull);

      expect(byField['exploreUrl']!.kind, DraftFieldChangeKind.removed);
      expect(byField['exploreUrl']!.after, isNull);

      // 计数。
      expect(
        changes
            .where((change) => change.kind == DraftFieldChangeKind.added)
            .length,
        1,
      );
      expect(
        changes
            .where((change) => change.kind == DraftFieldChangeKind.modified)
            .length,
        3,
      );
      expect(
        changes
            .where((change) => change.kind == DraftFieldChangeKind.removed)
            .length,
        2,
      );
    });

    test('null 与字段默认值归一后不产生假 diff', () {
      final baseline = _source(<String, dynamic>{
        'bookSourceGroup': null,
        'concurrentRate': null,
        'header': null,
      });
      final candidate = _source(<String, dynamic>{
        // 空值噪声：与缺省等价。
        'bookSourceGroup': '',
        'concurrentRate': '   ',
        'header': '',
        'loginUrl': '',
        // 与字段默认值相同的显式写法：不算变更。
        'bookSourceType': 0,
        'customOrder': 0,
        'enabled': true,
        'enabledExplore': true,
        'enabledCookieJar': true,
        'lastUpdateTime': 0,
        'respondTime': 180000,
        'weight': 0,
        'eventListener': false,
        'customButton': false,
        // 空规则对象等价于未设置规则。
        'ruleExplore': <String, dynamic>{},
        'ruleToc': <String, dynamic>{'chapterList': ''},
      });

      expect(diffSourceFields(baseline, candidate), isEmpty);
    });

    test('长值截断到 80 字符', () {
      final baseline = _source(<String, dynamic>{
        'bookSourceComment': List<String>.filled(120, 'a').join(),
      });
      final candidate = _source(<String, dynamic>{
        'bookSourceComment': List<String>.filled(120, 'b').join(),
      });

      final changes = diffSourceFields(baseline, candidate);
      final change = changes.singleWhere(
        (item) => item.field == 'bookSourceComment',
      );
      expect(change.kind, DraftFieldChangeKind.modified);
      expect(change.before!.length, draftFieldValueMaxLength);
      expect(change.after!.length, draftFieldValueMaxLength);
      expect(change.before!.endsWith('…'), isTrue);
      expect(change.after!.endsWith('…'), isTrue);
    });

    test('规则对象变更展示为稳定键序的紧凑 JSON', () {
      final baseline = _source(<String, dynamic>{
        'ruleContent': <String, dynamic>{'content': '#content@html'},
      });
      final candidate = _source(<String, dynamic>{
        'ruleContent': <String, dynamic>{'content': '#content@text'},
      });

      final changes = diffSourceFields(baseline, candidate);
      final change = changes.singleWhere(
        (item) => item.field == 'ruleContent',
      );
      expect(change.kind, DraftFieldChangeKind.modified);
      expect(change.before, '{"content":"#content@html"}');
      expect(change.after, '{"content":"#content@text"}');
    });

    test('输出按字段名升序且多次调用一致', () {
      final baseline = _source(<String, dynamic>{
        'bookSourceName': '旧版源',
        'jsLib': 'const old = 1;',
      });
      final candidate = _source(<String, dynamic>{
        'bookSourceName': '新版源',
        'exploreUrl': '[{"title":"玄幻","url":"/list/{{page}}.html"}]',
      });

      final first = diffSourceFields(baseline, candidate);
      final second = diffSourceFields(baseline, candidate);
      final fields = first.map((change) => change.field).toList();
      expect(fields, equals(<String>[...fields]..sort()));
      expect(
        second.map((change) => change.field).toList(),
        equals(fields),
      );
      expect(fields, equals(<String>['bookSourceName', 'exploreUrl', 'jsLib']));
    });
  });
}
