/// 字面 Unicode 转义解码的边界用例。
///
/// Dart 字符串字面量提示：正文里的 `\uXXXX` 是**字面**序列（反斜杠 + u），
/// 测试输入必须用 raw string（`r'\u53ea'`）或普通字符串的双反斜杠
/// （`'\\u53ea'`）；写成 `'\u53ea'` 会在编译期被 Dart 解析成字符 `只`，
/// 测不到解码逻辑。因此本文件里出现的 `\u` 序列全部放在 raw string 中。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/parser/unicode_escapes.dart';

void main() {
  group('decodeUnicodeEscapes', () {
    group('基础解码', () {
      test('普通 \\uXXXX 解码为对应字符', () {
        expect(decodeUnicodeEscapes(r'\u53ea\u3002'), '只。');
        expect(decodeUnicodeEscapes(r'\u4e2d\u6587'), '中文');
      });

      test('十六进制大小写均接受', () {
        expect(decodeUnicodeEscapes(r'\u4e2d'), '中');
        expect(decodeUnicodeEscapes(r'\u4E2D'), '中');
        expect(decodeUnicodeEscapes(r'\u{4e2d}'), '中');
        expect(decodeUnicodeEscapes(r'\uD83D\uDE00'), '😀');
        expect(decodeUnicodeEscapes(r'\ud83d\ude00'), '😀');
      });

      test('混合文本只替换 \\u 序列，其余字符原样', () {
        expect(
          decodeUnicodeEscapes(r'正文\u53ea\u3002\n下一行\u{1F600}与\uD83D\uDE00。'),
          '正文只。\\n下一行😀与😀。',
        );
      });

      test('没有字面 \\u 序列时原样返回（同一个字符串实例）', () {
        const plain = '普通正文：第一段。\n第二段。';
        expect(identical(decodeUnicodeEscapes(plain), plain), isTrue);
        expect(decodeUnicodeEscapes(''), '');
      });
    });

    group('代理对与码点写法', () {
      test('高/低代理对合并为一个码点', () {
        expect(decodeUnicodeEscapes(r'\uD83D\uDE00'), '😀');
        expect(decodeUnicodeEscapes(r'前\uD83D\uDE00后'), '前😀后');
      });

      test('\\u{...} 码点写法解码（1-6 位十六进制）', () {
        expect(decodeUnicodeEscapes(r'\u{41}'), 'A');
        expect(decodeUnicodeEscapes(r'\u{4E2D}'), '中');
        expect(decodeUnicodeEscapes(r'\u{1F600}'), '😀');
        expect(decodeUnicodeEscapes(r'\u{1f600}'), '😀');
        expect(
          decodeUnicodeEscapes(r'\u{10FFFF}'),
          String.fromCharCode(0x10FFFF),
        );
      });

      test('孤立代理原样保留', () {
        expect(decodeUnicodeEscapes(r'\uD83D'), r'\uD83D');
        expect(decodeUnicodeEscapes(r'\uDE00'), r'\uDE00');
        expect(decodeUnicodeEscapes(r'\uD83D后文'), r'\uD83D后文');
        expect(decodeUnicodeEscapes(r'\uDE00\uD83D'), r'\uDE00\uD83D');
        // 孤立高代理后紧跟非低代理的 \u 序列：高代理保留，后者照常解码。
        expect(decodeUnicodeEscapes(r'\uD83D\u0041'), r'\uD83D' 'A');
        // 孤立高代理后紧跟一对完整代理对：前者保留，后者合并。
        expect(decodeUnicodeEscapes(r'\uD83D\uD83D\uDE00'), r'\uD83D' '😀');
      });

      test('\\u{...} 落在代理区或超出 Unicode 范围时原样保留', () {
        expect(decodeUnicodeEscapes(r'\u{D83D}'), r'\u{D83D}');
        expect(decodeUnicodeEscapes(r'\u{DFFF}'), r'\u{DFFF}');
        expect(decodeUnicodeEscapes(r'\u{110000}'), r'\u{110000}');
        expect(decodeUnicodeEscapes(r'\u{}'), r'\u{}');
        expect(decodeUnicodeEscapes(r'\u{1234567}'), r'\u{1234567}');
        expect(decodeUnicodeEscapes(r'\u{4E2D'), r'\u{4E2D');
      });
    });

    group('不改动其它转义', () {
      test('\\n、\\r、\\t、\\" 等其它转义保持原样', () {
        expect(decodeUnicodeEscapes(r'\n\r\t\"'), r'\n\r\t\"');
        expect(
          decodeUnicodeEscapes(r'换行\n仍保留 \u4e2d'),
          r'换行\n仍保留 中',
        );
        expect(
          decodeUnicodeEscapes(r'他说\"你好\" \u4e2d'),
          r'他说\"你好\" 中',
        );
      });

      test('双反斜杠保留：\\\\u0041 不当作转义起点', () {
        expect(decodeUnicodeEscapes(r'\\u0041'), r'\\u0041');
        expect(decodeUnicodeEscapes(r'\\\u0041'), r'\\A');
        expect(
          decodeUnicodeEscapes(r'前\\u0041后\u4e2d'),
          r'前\\u0041后中',
        );
      });

      test('不完整或非法序列原样保留', () {
        expect(decodeUnicodeEscapes(r'\u12'), r'\u12');
        expect(decodeUnicodeEscapes(r'\u123'), r'\u123');
        expect(decodeUnicodeEscapes(r'\uZZZZ'), r'\uZZZZ');
        expect(decodeUnicodeEscapes(r'\u00G1'), r'\u00G1');
        expect(decodeUnicodeEscapes('末尾单独的反斜杠\\'), '末尾单独的反斜杠\\');
        // 大写 \U 不是 JSON/Unicode 转义写法，不处理。
        expect(decodeUnicodeEscapes(r'\U0041'), r'\U0041');
      });
    });

    group('有界与幂等', () {
      test('解码产生新序列时两轮解码：\\u005cu0041 默认两轮得 A，一轮得 \\u0041', () {
        const input = r'\u005cu0041';
        expect(decodeUnicodeEscapes(input, maxPasses: 1), r'\u0041');
        expect(decodeUnicodeEscapes(input), 'A');
        expect(decodeUnicodeEscapes(input, maxPasses: 0), input);
        expect(decodeUnicodeEscapes(input, maxPasses: -1), input);
        // 三层嵌套只解到 maxPasses 限制的中间态，不会无限展开。
        expect(decodeUnicodeEscapes(r'\u005cu005cu0041'), r'\u0041');
        expect(
          decodeUnicodeEscapes(r'\u005cu005cu0041', maxPasses: 3),
          'A',
        );
      });

      test('结果幂等：再次调用不再变化', () {
        const inputs = <String>[
          r'\u53ea\u3002',
          r'\uD83D\uDE00',
          r'\u{1F600}',
          r'\uD83D',
          r'\n\u4e2d',
          r'\\u0041',
          r'\u005cu0041',
        ];
        for (final input in inputs) {
          final once = decodeUnicodeEscapes(input);
          expect(decodeUnicodeEscapes(once), once, reason: input);
        }
      });
    });
  });
}
