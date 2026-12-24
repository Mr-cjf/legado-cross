import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/engine/json_path.dart';

Map<String, Object?> _store() => <String, Object?>{
  'store': <String, Object?>{
    'book': <Object?>[
      <String, Object?>{'title': 'A1', 'category': 'fiction', 'price': 8},
      <String, Object?>{'title': 'B2', 'category': 'reference', 'price': 10},
      <String, Object?>{'title': 'C3', 'category': 'fiction', 'price': 12},
    ],
  },
};

void main() {
  group('length() 函数形式（Jayway README 明确）', () {
    test(r'$..book.length() 路径尾部返回 Integer', () {
      final values = JsonPath.evaluate(_store(), r'$..book.length()');
      expect(values, <Object?>[3]);
    });

    test(r'过滤谓词内 @.length()：$..*[?(@.length() > 5)]', () {
      final data = <String, Object?>{
        'data': <String, Object?>{
          'longList': <Object?>[1, 2, 3, 4, 5, 6],
          'shortList': <Object?>[1, 2],
        },
      };
      final values = JsonPath.evaluate(data, r'$..*[?(@.length() > 5)]');
      expect(values, hasLength(1));
      expect(values.first, <Object?>[1, 2, 3, 4, 5, 6]);
    });
  });

  group('无括号 @.length 回归（不是数组长度，是字段访问）', () {
    test('过滤谓词 @.length 对没有 length 字段的数组节点不匹配（不再兜底取长度）', () {
      final data = <String, Object?>{
        'data': <Object?>[
          <Object?>[1, 2, 3, 4, 5, 6],
          <Object?>[1, 2],
        ],
      };
      // 旧实现会先返回数组长度 6 导致匹配；现在应为字段访问 → 取不到 → 不匹配。
      expect(JsonPath.evaluate(data, r'$.data[?(@.length > 5)]'), isEmpty);
      // 对照：带括号的 length() 才是长度函数。
      expect(JsonPath.evaluate(data, r'$.data[?(@.length() > 5)]'), <Object?>[
        <Object?>[1, 2, 3, 4, 5, 6],
      ]);
    });

    test('过滤谓词 @.length 按字段 length 访问对象', () {
      final data = <String, Object?>{
        'items': <Object?>[
          <String, Object?>{'id': 1, 'length': 6},
          <String, Object?>{'id': 2, 'length': 2},
        ],
      };
      final values = JsonPath.evaluate(data, r'$.items[?(@.length > 5)]');
      expect(values, hasLength(1));
      expect((values.first as Map)['id'], 1);
    });

    test('路径步骤 .length 按字段名访问（数组节点取不到）', () {
      final data = <String, Object?>{
        'list': <Object?>[1, 2, 3],
        'obj': <String, Object?>{'length': 99},
      };
      expect(JsonPath.evaluate(data, r'$.list.length'), isEmpty);
      expect(JsonPath.evaluate(data, r'$.obj.length'), <Object?>[99]);
    });
  });

  group('Jayway 明确支持的负索引与切片', () {
    test('[-1] 取最后一个元素', () {
      expect(
        JsonPath.evaluate(_store(), r'$.store.book[-1].title'),
        <Object?>['C3'],
      );
      expect(
        JsonPath.evaluate(_store(), r'$.store.book[-2].title'),
        <Object?>['B2'],
      );
    });

    test('[-1:] 末尾切片取最后一个元素', () {
      final slice = JsonPath.evaluate(_store(), r'$.store.book[-1:]');
      expect(slice, hasLength(1));
      expect((slice.first as Map)['title'], 'C3');
    });
  });

  group('脚本表达式下标位置（Goessner 超集兼容）', () {
    test('(@.length-1) 求值为下标，取最后一个元素', () {
      expect(
        JsonPath.evaluate(_store(), r'$.store.book[(@.length-1)].title'),
        <Object?>['C3'],
      );
    });

    test('(@.length) 在下标位置求值为数组长度 → 越界 → 无匹配', () {
      expect(
        JsonPath.evaluate(_store(), r'$.store.book[(@.length)].title'),
        isEmpty,
      );
    });
  });

  group(r'=~ 正则比较（仅过滤谓词内生效）', () {
    test('/pattern/flags：Jayway README 明确形式', () {
      expect(
        JsonPath.evaluate(
          _store(),
          r'$.store.book[?(@.title =~ /^a.*$/i)].title',
        ),
        <Object?>['A1'],
      );
    });

    test('引号字符串形式（公开资料未说明的扩展）', () {
      expect(
        JsonPath.evaluate(_store(), r"$.store.book[?(@.title =~ '^B')].title"),
        <Object?>['B2'],
      );
    });

    test('裸模式形式（公开资料未说明的扩展）', () {
      expect(
        JsonPath.evaluate(_store(), r'$.store.book[?(@.title =~ ^C)].title'),
        <Object?>['C3'],
      );
    });

    test('过滤谓词之外不解释为 =~ 操作符', () {
      // 非过滤谓词位置按普通字段名解析，不产生正则过滤效果。
      expect(JsonPath.evaluate(_store(), r'$.store.book.title =~ /^A/'), isEmpty);
    });
  });

  group('尾部函数', () {
    final data = <String, Object?>{
      'nums': <Object?>[3, 1, 2],
      'obj': <String, Object?>{'a': 1, 'b': 2},
    };

    test('min() max() avg() sum() first() last()', () {
      expect(JsonPath.evaluate(data, r'$.nums.min()'), <Object?>[1]);
      expect(JsonPath.evaluate(data, r'$.nums.max()'), <Object?>[3]);
      expect(JsonPath.evaluate(data, r'$.nums.sum()'), <Object?>[6]);
      expect(JsonPath.evaluate(data, r'$.nums.avg()'), <Object?>[2.0]);
      expect(JsonPath.evaluate(data, r'$.nums.first()'), <Object?>[3]);
      expect(JsonPath.evaluate(data, r'$.nums.last()'), <Object?>[2]);
    });

    test('keys() 返回对象的键列表', () {
      expect(JsonPath.evaluate(data, r'$.obj.keys()'), <Object?>[
        <String>['a', 'b'],
      ]);
    });

    test('未支持函数 stddev() 报 capability: jsonpath.function 诊断', () {
      final diagnostics = <JsDiagnostic>[];
      final values = JsonPath.evaluate(
        data,
        r'$.nums.stddev()',
        diagnostics: diagnostics,
      );
      expect(values, isEmpty);
      expect(diagnostics, hasLength(1));
      expect(diagnostics.first.code, RuleDiagnosticCode.capabilityUnsupported);
      expect(diagnostics.first.capability, 'jsonpath.function');
    });

    test("带参函数 concat(X) 报 capability: jsonpath.function 诊断（不静默）", () {
      final diagnostics = <JsDiagnostic>[];
      final values = JsonPath.evaluate(
        data,
        r"$.nums.concat('x')",
        diagnostics: diagnostics,
      );
      expect(values, isEmpty);
      expect(diagnostics, hasLength(1));
      expect(diagnostics.first.code, RuleDiagnosticCode.capabilityUnsupported);
      expect(diagnostics.first.capability, 'jsonpath.function');
    });
  });

  group('过滤操作符（Jayway README 列出的单词操作符）', () {
    final data = <String, Object?>{
      'items': <Object?>[
        <String, Object?>{
          'name': 'a',
          'tags': <Object?>['x', 'y'],
          'note': '',
        },
        <String, Object?>{
          'name': 'b',
          'tags': <Object?>['z'],
          'note': 'hello',
        },
      ],
    };

    test('in / nin', () {
      expect(
        JsonPath.evaluate(data, r"$.items[?(@.name in ['a','c'])].name"),
        <Object?>['a'],
      );
      expect(
        JsonPath.evaluate(data, r"$.items[?(@.name nin ['a','c'])].name"),
        <Object?>['b'],
      );
    });

    test('size / empty', () {
      expect(
        JsonPath.evaluate(data, r'$.items[?(@.tags size 2)].name'),
        <Object?>['a'],
      );
      expect(
        JsonPath.evaluate(data, r'$.items[?(@.note empty true)].name'),
        <Object?>['a'],
      );
      expect(
        JsonPath.evaluate(data, r'$.items[?(@.note empty false)].name'),
        <Object?>['b'],
      );
    });

    test('subsetof / anyof / noneof', () {
      expect(
        JsonPath.evaluate(
          data,
          r"$.items[?(@.tags subsetof ['x','y','z'])].name",
        ),
        <Object?>['a', 'b'],
      );
      expect(
        JsonPath.evaluate(data, r"$.items[?(@.tags anyof ['x'])].name"),
        <Object?>['a'],
      );
      expect(
        JsonPath.evaluate(data, r"$.items[?(@.tags noneof ['x'])].name"),
        <Object?>['b'],
      );
    });

    test('未支持过滤操作符报 capability: jsonpath.operator 诊断（不静默）', () {
      final diagnostics = <JsDiagnostic>[];
      final values = JsonPath.evaluate(
        data,
        r"$.items[?(@.name like 'a')]",
        diagnostics: diagnostics,
      );
      expect(values, isEmpty);
      expect(diagnostics, hasLength(1));
      expect(diagnostics.first.code, RuleDiagnosticCode.capabilityUnsupported);
      expect(diagnostics.first.capability, 'jsonpath.operator');
    });
  });

  group('未支持能力诊断契约保持不变', () {
    test('未支持脚本表达式报 capability: jsonpath.script', () {
      final diagnostics = <JsDiagnostic>[];
      final values = JsonPath.evaluate(
        <String, Object?>{'a': 1},
        r'$[(@.foo)]',
        diagnostics: diagnostics,
      );
      expect(values, isEmpty);
      expect(diagnostics, hasLength(1));
      expect(diagnostics.first.code, RuleDiagnosticCode.capabilityUnsupported);
      expect(diagnostics.first.capability, 'jsonpath.script');
    });

    test('带步长切片报 capability: jsonpath.selector（不静默忽略 step）', () {
      final diagnostics = <JsDiagnostic>[];
      final values = JsonPath.evaluate(
        <String, Object?>{
          'a': <Object?>[1, 2, 3],
        },
        r'$.a[0:3:2]',
        diagnostics: diagnostics,
      );
      expect(values, isEmpty);
      expect(diagnostics, hasLength(1));
      expect(diagnostics.first.code, RuleDiagnosticCode.capabilityUnsupported);
      expect(diagnostics.first.capability, 'jsonpath.selector');
    });
  });
}
