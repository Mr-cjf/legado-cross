import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/parser/literal_image_array_rule.dart';

/// 完全合成的通用 `@js:` 正文规则：按字面量键找页面内联 JSON 字符串数组，
/// 再拼 `<img>` 输出（不依赖任何站点/名称/域名）。
String _syntheticRule([String key = 'gallery']) =>
    '@js:function pick(s){var i=s.indexOf(\'$key\');if(i<0)return[];'
    "var b=s.indexOf('[',i);if(b<0)return[];"
    "var e=s.indexOf(']',b);if(e<b)return[];"
    "var a=s.substring(b+1,e).split(','),r=[];"
    'for(var k=0;k<a.length;k++){r.push(a[k]);}'
    "var o=[];for(var n=0;n<r.length;n++){o.push('<img src='+r[n]+'>');}"
    "o.join('\\n');}";

void main() {
  group('LiteralImageArrayRule 静态意图识别', () {
    test('从 @js 脚本中识别唯一的字面量数组键名（键名不固定）', () {
      expect(
        LiteralImageArrayRule.tryParse(_syntheticRule('gallery'))?.key,
        'gallery',
      );
      expect(
        LiteralImageArrayRule.tryParse(_syntheticRule('items_2'))?.key,
        'items_2',
      );
      expect(
        LiteralImageArrayRule.tryParse(_syntheticRule().toUpperCase()),
        isNull,
      ); // 全大写会改变 JS 标识符，不得命中
    });

    test('非 @js 规则、普通选择器不误抓', () {
      expect(
        LiteralImageArrayRule.tryParse(
          'class.demo-plate@tag.img@data-plate-src',
        ),
        isNull,
      );
      expect(LiteralImageArrayRule.tryParse('class.content@html'), isNull);
      expect(LiteralImageArrayRule.tryParse(''), isNull);
      expect(LiteralImageArrayRule.tryParse(null), isNull);
    });

    test('只有 array 解析没有 <img 输出意图：不命中', () {
      const script =
          '@js:var i=s.indexOf("gallery");'
          "var b=s.indexOf('[');var e=s.indexOf(']');"
          "var a=s.substring(b+1,e).split(',');a.join('|');";
      expect(LiteralImageArrayRule.tryParse(script), isNull);
    });

    test('只有 <img 输出没有 array 解析意图：不命中', () {
      const script =
          "@js:var o=[];o.push('<img src='+result+'>');"
          "o.join('\\n');";
      expect(LiteralImageArrayRule.tryParse(script), isNull);
    });

    test('候选键不唯一时放弃识别，避免误抓', () {
      const script =
          "@js:var a=s.indexOf('gallery');var b=s.indexOf('list');"
          "var c=s.indexOf('[');var d=s.indexOf(']');"
          "var e=s.substring(c+1,d).split(',');o.push('<img src='+e);o.join('');";
      expect(LiteralImageArrayRule.tryParse(script), isNull);
    });

    test('超长规则文本直接放弃识别（限制解析内存）', () {
      final script =
          '@js:${' ' * LiteralImageArrayRule.maxRuleLength}'
          "${_syntheticRule().substring(4)}";
      expect(LiteralImageArrayRule.tryParse(script), isNull);
    });

    test('非法键名不产生候选（返回 null）', () {
      expect(LiteralImageArrayRule.tryParse(_syntheticRule('bad key')), isNull);
    });
  });

  group('LiteralImageArrayRule 受限字面量数组提取', () {
    test('按原顺序提取 JSON 字面量字符串数组，丢弃非字符串与非 http(s) 条目', () {
      const html =
          '<script>mReader.initData({"gallery":['
          '"https://a.example/1.webp","http://b.example/2.jpg",'
          '"javascript:alert(1)","data:image/png;base64,AA",42,'
          '"file:///etc/passwd","/relative.jpg"],'
          '"other":["https://c.example/3.jpg"]});</script>';
      final out = LiteralImageArrayRule.tryParse(_syntheticRule())!
          .extract(html);

      expect(out.values, <String>[
        'https://a.example/1.webp',
        'http://b.example/2.jpg',
      ]);
      expect(out.rejected, 5);
      expect(out.error, isEmpty);
      expect(out.limitExceeded, isFalse);
    });

    test('只认识别出的键，未找到该键返回空且无错误', () {
      const html =
          '<script>var x=["https://a.example/1.jpg"];'
          'mReader.initData({"other":["https://b.example/2.jpg"]});</script>';
      final out = LiteralImageArrayRule.tryParse(_syntheticRule())!
          .extract(html);

      expect(out.values, isEmpty);
      expect(out.error, isEmpty);
      expect(out.rejected, 0);
    });

    test('条数超限：报 limitExceeded 且不产出值', () {
      final items = List<String>.generate(
        LiteralImageArrayRule.maxItems + 1,
        (i) => 'https://x.example/$i.jpg',
      );
      final html = '{"gallery":${jsonEncode(items)}}';
      final out = LiteralImageArrayRule.tryParse(_syntheticRule())!
          .extract(html);

      expect(out.values, isEmpty);
      expect(out.limitExceeded, isTrue);
      expect(out.error, isNotEmpty);
    });

    test('数组文本超长：报 limitExceeded 且不产出值', () {
      final big = 'https://x.example/${'a' * 3000}.jpg';
      final html = '{"gallery":${jsonEncode(List<String>.filled(50, big))}}';
      final out = LiteralImageArrayRule.tryParse(_syntheticRule())!
          .extract(html);

      expect(out.values, isEmpty);
      expect(out.limitExceeded, isTrue);
      expect(out.error, isNotEmpty);
    });

    test('单条超长或含控制字符的条目被丢弃', () {
      final long =
          'https://x.example/${'a' * LiteralImageArrayRule.maxItemLength}.jpg';
      final html = jsonEncode(<String, Object>{
        'gallery': <String>[
          'https://ok.example/1.jpg',
          long,
          'https://bad.example/\u0001child.jpg',
        ],
      });
      final out = LiteralImageArrayRule.tryParse(_syntheticRule())!
          .extract(html);

      expect(out.values, <String>['https://ok.example/1.jpg']);
      expect(out.rejected, 2);
    });
  });
}
