import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/parser/html_formatter.dart';

void main() {
  group('HtmlFormatter', () {
    group('format：标签 → 分段', () {
      test('p / br / 嵌套 div 产生分段换行，内联标签只删标签', () {
        const html = '<div>第一段<span>字</span></div>'
            '<div><p>第二段</p><p>第三段<br>换行</p></div>';
        expect(HtmlFormatter.format(html), '第一段字\n第二段\n第三段\n换行');
      });

      test('标题与列表类块级标签同样分段', () {
        const html =
            '<h2>标题</h2><ul><li>条目一</li><li>条目二</li></ul><p>结尾</p>';
        expect(HtmlFormatter.format(html), '标题\n条目一\n条目二\n结尾');
      });

      test('属性值中的 > 不会截断标签', () {
        expect(HtmlFormatter.format('<div title="a>b">正文</div>'), '正文');
      });

      test('折叠连续换行与空白，不保留缩进', () {
        const html = '<div>一</div>\n\n   <div>二</div>\n\n';
        expect(HtmlFormatter.format(html), '一\n二');
      });
    });

    group('format：空白与实体', () {
      test('&nbsp; / &ensp; / &emsp; 变空格，不可见实体被移除', () {
        expect(HtmlFormatter.format('甲&nbsp;乙&ensp;丙&emsp;丁'), '甲 乙 丙 丁');
        expect(HtmlFormatter.format('甲&thinsp;乙&zwnj;丙&zwj;丁'), '甲乙丙丁');
      });

      test('命名实体与数字实体解码，且只解码一次', () {
        expect(
          HtmlFormatter.format(
            'A &amp; B &lt; C &gt; D &quot;E&quot; &#39;F&#39;',
          ),
          'A & B < C > D "E" \'F\'',
        );
        // 双重转义只解一层：`&amp;lt;` → `&lt;`，不会变成 `<`。
        expect(HtmlFormatter.format('&amp;lt;'), '&lt;');
        expect(HtmlFormatter.format('&amp;amp;'), '&amp;');
        expect(HtmlFormatter.format('A&#160;B'), 'A B');
      });

      test('含 & 的普通文本不被改写', () {
        expect(HtmlFormatter.format('100% & 50%'), '100% & 50%');
      });
    });

    group('format：先单次解实体再剥标签', () {
      test('&lt;br /&gt; 解码成真实标签后按分段处理，不残留字面 <br />', () {
        expect(HtmlFormatter.format('&lt;br /&gt;'), '');
        expect(HtmlFormatter.format('甲&lt;br /&gt;乙'), '甲\n乙');
        expect(HtmlFormatter.format('甲&lt;br&gt;乙'), '甲\n乙');
      });

      test('a &lt; b 保留小于号（解码出的比较符不被当标签删除）', () {
        expect(HtmlFormatter.format('a &lt; b'), 'a < b');
        expect(
          HtmlFormatter.format('a &lt; b &amp;&amp; c &gt; d'),
          'a < b && c > d',
        );
      });

      test(
        '&lt;script&gt;alert(1)&lt;/script&gt; 行为记录：标签剥离，脚本内容按职责边界保留',
        () {
          // 本模块只剥离标签、不清除 script/style 节点内容（见上方职责边界）；
          // 实体解码后 `<script>` 成为真实标签被删除，文本 `alert(1)` 保留。
          expect(
            HtmlFormatter.format('&lt;script&gt;alert(1)&lt;/script&gt;'),
            'alert(1)',
          );
        },
      );

      test('双重编码仍只解一层，&amp;lt; 契约不变', () {
        expect(HtmlFormatter.format('&amp;lt;'), '&lt;');
        expect(HtmlFormatter.format('&amp;lt;br /&amp;gt;'), '&lt;br /&gt;');
        expect(HtmlFormatter.format('&amp;nbsp;'), '&nbsp;');
      });

      test(
        '与 Legado 顺序差异记录：&lt;b&gt; 先解实体再剥标签，不字面保留 <b>',
        () {
          // Legado 是「先剥标签 → 再 unescapeHtml4」，`&lt;b&gt;` 会以字面
          // `<b>` 文本残留；本模块顺序相反（先解实体再剥标签），因此转义出的
          // 标签按真实标签删除。这是有意的差异，见文件头「与 Legado 的差异」。
          expect(HtmlFormatter.format('&lt;b&gt;粗体&lt;/b&gt;'), '粗体');
          expect(HtmlFormatter.format('&lt;b&gt;'), '');
          expect(HtmlFormatter.format('甲&lt;b&gt;乙&lt;/b&gt;丙'), '甲乙丙');
          // 双重转义只解一层：`&amp;lt;b&amp;gt;` 得到字面 `&lt;b&gt;`，不再剥。
          expect(HtmlFormatter.format('&amp;lt;b&amp;gt;'), '&lt;b&gt;');
        },
      );
    });

    group('format：注释与 script/style', () {
      test('删除 HTML 注释（含多行注释）', () {
        expect(HtmlFormatter.format('前<!-- 注释 -->后'), '前后');
        expect(HtmlFormatter.format('前<!--多行\n注释\n-->后'), '前后');
      });

      test('script/style：本模块只剥离标签，内容剔除由 @html 选择器负责', () {
        // 职责边界说明：本模块只做「标签 → 换行 / 删除」与实体还原；
        // `<script>` / `<style>` 的**节点内容**剔除由正文规则的 @html
        // 选择器求值阶段负责（Legado 侧也是 Jsoup 取出正文后才格式化）。
        // 因此这里只断言标签被剥离、文本内容原样保留。
        expect(
          HtmlFormatter.format('<div>正文</div><script>var a = 1;</script>'),
          '正文\nvar a = 1;',
        );
        expect(
          HtmlFormatter.format(
            '<style>.read { color: red; }</style><p>正文</p>',
          ),
          '.read { color: red; }\n正文',
        );
      });
    });

    group('format / formatKeepImg', () {
      test('formatKeepImg 保留 <img>，format 删除', () {
        const html =
            '<div>文字</div><img src="https://img.test/1.jpg" alt="图" />'
            '<p>后面</p>';
        expect(
          HtmlFormatter.formatKeepImg(html),
          '文字\n<img src="https://img.test/1.jpg" alt="图" />\n后面',
        );
        final withoutImg = HtmlFormatter.format(html);
        expect(withoutImg, '文字\n后面');
        expect(withoutImg, isNot(contains('<img')));
      });
    });

    group('纯文本保护', () {
      test('a<b 与 x < y 不被当成标签删除', () {
        expect(HtmlFormatter.format('a<b'), 'a<b');
        expect(HtmlFormatter.format('x < y'), 'x < y');
        expect(HtmlFormatter.format('1 < 2 && 3 > 2'), '1 < 2 && 3 > 2');
        expect(HtmlFormatter.format('没有标签的正文。'), '没有标签的正文。');
        expect(HtmlFormatter.formatKeepImg('a<b'), 'a<b');
      });
    });

    group('幂等', () {
      test('format 结果再 format 不变', () {
        const html =
            '<div><p>第一段&nbsp;文字</p><br/>第二段&amp;结束</p></div><!--x-->';
        final once = HtmlFormatter.format(html);
        expect(once, '第一段 文字\n第二段&结束');
        expect(HtmlFormatter.format(once), once);

        const plain = 'a<b 且 x < y';
        final plainOnce = HtmlFormatter.format(plain);
        expect(HtmlFormatter.format(plainOnce), plainOnce);
      });
    });

    group('looksLikeHtml', () {
      test('识别 HTML 形态', () {
        expect(HtmlFormatter.looksLikeHtml('<div>正文</div>'), isTrue);
        expect(HtmlFormatter.looksLikeHtml('<br>'), isTrue);
        expect(HtmlFormatter.looksLikeHtml('<img src="a.jpg">'), isTrue);
        expect(HtmlFormatter.looksLikeHtml('前<span>中</span>后'), isTrue);
        expect(HtmlFormatter.looksLikeHtml('text<!-- 注释 -->'), isTrue);
        expect(HtmlFormatter.looksLikeHtml('<!DOCTYPE html>'), isTrue);
      });

      test('纯文本比较表达式不误判', () {
        expect(HtmlFormatter.looksLikeHtml('a<b'), isFalse);
        expect(HtmlFormatter.looksLikeHtml('x < y'), isFalse);
        expect(HtmlFormatter.looksLikeHtml('1 < 2 && 3 > 2'), isFalse);
        expect(HtmlFormatter.looksLikeHtml('a<b && c>d'), isFalse);
        expect(HtmlFormatter.looksLikeHtml('普通的一段正文。'), isFalse);
        expect(HtmlFormatter.looksLikeHtml(''), isFalse);
      });
    });
  });
}
