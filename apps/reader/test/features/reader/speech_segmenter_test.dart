import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/speech/cast_models.dart';
import 'package:legado_cross/features/reader/speech/speech_segmenter.dart';

void main() {
  const segmenter = SpeechSegmenter();

  /// 通用不变量：index 连续、区间非空且可还原文本、按 start 升序不重叠、不覆盖换行符。
  void expectInvariants(String content, List<SpeechSegment> segments) {
    for (var i = 0; i < segments.length; i++) {
      final seg = segments[i];
      expect(seg.index, i, reason: 'index 应从 0 连续递增');
      expect(seg.start, greaterThanOrEqualTo(0));
      expect(seg.end, greaterThan(seg.start), reason: '区间 [start, end) 必须非空');
      expect(seg.end, lessThanOrEqualTo(content.length));
      expect(content.substring(seg.start, seg.end), seg.text);
      expect(seg.text.contains('\n'), isFalse, reason: '片段不得覆盖换行符');
      expect(seg.text.trim(), isNotEmpty);
      if (i > 0) {
        expect(
          seg.start,
          greaterThanOrEqualTo(segments[i - 1].end),
          reason: '按 start 升序且不重叠',
        );
      }
    }
  }

  group('空文本与按行分段', () {
    test('空字符串返回空列表', () {
      expect(segmenter.segment(''), isEmpty);
    });

    test('只有换行不产生片段', () {
      expect(segmenter.segment('\n\n\n'), isEmpty);
    });

    test('按换行分段、不覆盖换行符、跳过空行', () {
      const content = '第一行。\n\n第二行！';
      final segments = segmenter.segment(content);
      expect(segments.map((s) => s.text).toList(), ['第一行。', '第二行！']);
      expect(segments.map((s) => s.start).toList(), [0, 6]);
      expect(segments.map((s) => s.end).toList(), [4, 10]);
      expect(segments.every((s) => !s.isDialogue), isTrue);
      expectInvariants(content, segments);
    });

    test('旁白块按句末标点切句', () {
      const content = '第一句。第二句！第三句？第四句';
      final segments = segmenter.segment(content);
      expect(segments.map((s) => s.text).toList(), [
        '第一句。',
        '第二句！',
        '第三句？',
        '第四句',
      ]);
      expect(segments.every((s) => !s.isDialogue), isTrue);
      expectInvariants(content, segments);
    });
  });

  group('引号对白块', () {
    test('“” 包裹的对白独立成块，其余为旁白', () {
      const content = '他说道：“你好。”然后走了。';
      final segments = segmenter.segment(content);
      expect(segments.map((s) => s.text).toList(), [
        '他说道：',
        '“你好。”',
        '然后走了。',
      ]);
      expect(segments.map((s) => s.isDialogue).toList(), [false, true, false]);
      expect(segments[0].start, 0);
      expect(segments[0].end, 4);
      expect(segments[1].start, 4);
      expect(segments[1].end, 9);
      expect(segments[2].start, 9);
      expect(segments[2].end, 14);
      expectInvariants(content, segments);
    });

    test('「」 对白', () {
      const content = '「走吧」他说。';
      final segments = segmenter.segment(content);
      expect(segments.map((s) => s.text).toList(), ['「走吧」', '他说。']);
      expect(segments.map((s) => s.isDialogue).toList(), [true, false]);
      expectInvariants(content, segments);
    });

    test('『』 对白', () {
      const content = '『快走！』他喊道。';
      final segments = segmenter.segment(content);
      expect(segments.map((s) => s.text).toList(), ['『快走！』', '他喊道。']);
      expect(segments.map((s) => s.isDialogue).toList(), [true, false]);
      expectInvariants(content, segments);
    });

    test('"…" 对白', () {
      const content = '她喊："快跑！"';
      final segments = segmenter.segment(content);
      expect(segments.map((s) => s.text).toList(), ['她喊：', '"快跑！"']);
      expect(segments.map((s) => s.isDialogue).toList(), [false, true]);
      expectInvariants(content, segments);
    });

    test("'…' 对白", () {
      const content = "她问：'行吗'";
      final segments = segmenter.segment(content);
      expect(segments.map((s) => s.text).toList(), ['她问：', "'行吗'"]);
      expect(segments.map((s) => s.isDialogue).toList(), [false, true]);
      expectInvariants(content, segments);
    });

    test('同一行多个对白块交替出现', () {
      const content = '张三说道：“你好。”李四问道：“再见。”';
      final segments = segmenter.segment(content);
      expect(segments.map((s) => s.text).toList(), [
        '张三说道：',
        '“你好。”',
        '李四问道：',
        '“再见。”',
      ]);
      expect(segments.map((s) => s.isDialogue).toList(), [
        false,
        true,
        false,
        true,
      ]);
      expectInvariants(content, segments);
    });

    test('对白块内多句仍标记为对白', () {
      const content = '他道：「你好。再见。」';
      final segments = segmenter.segment(content);
      expect(segments.map((s) => s.text).toList(), [
        '他道：',
        '「你好。',
        '再见。」',
      ]);
      expect(segments.map((s) => s.isDialogue).toList(), [false, true, true]);
      expectInvariants(content, segments);
    });
  });

  group('引号边界与破折号', () {
    test('未闭合的开引号不产生对白，整段按旁白处理', () {
      const content = '他说：“你好';
      final segments = segmenter.segment(content);
      expect(segments.length, 1);
      expect(segments.single.text, content);
      expect(segments.single.isDialogue, isFalse);
      expectInvariants(content, segments);
    });

    test('未闭合引号带句末标点时仍为旁白', () {
      const content = '他说：“你好。';
      final segments = segmenter.segment(content);
      expect(segments.length, 1);
      expect(segments.single.text, '他说：“你好。');
      expect(segments.single.isDialogue, isFalse);
      expectInvariants(content, segments);
    });

    test('破折号不是对白分隔符', () {
      const content = '他大喊——快跑！——然后追了上去。';
      final segments = segmenter.segment(content);
      expect(segments.map((s) => s.text).toList(), [
        '他大喊——快跑！',
        '——然后追了上去。',
      ]);
      expect(segments.every((s) => !s.isDialogue), isTrue);
      expectInvariants(content, segments);
    });

    test('跨行引号不在下一行闭合：两行都按未闭合旁白处理', () {
      const content = '第一行：“未闭合\n第二行”结束。';
      final segments = segmenter.segment(content);
      expect(segments.every((s) => !s.isDialogue), isTrue);
      expect(segments.map((s) => s.text).toList(), [
        '第一行：“未闭合',
        '第二行”结束。',
      ]);
      expectInvariants(content, segments);
    });
  });

  group('长句切分', () {
    test('不超过 200 字不切', () {
      final content = '${'甲' * 199}。';
      final segments = segmenter.segment(content);
      expect(segments.length, 1);
      expect(segments.single.text, content);
    });

    test('超过 200 字在逗号处二次切分，且覆盖完整不丢字', () {
      final content = '${'甲' * 100}，${'乙' * 100}。';
      final segments = segmenter.segment(content);
      expect(segments.length, 2);
      expect(segments[0].text, '${'甲' * 100}，');
      expect(segments[1].text, '${'乙' * 100}。');
      expect(segments[0].start, 0);
      expect(segments[0].end, 101);
      expect(segments[1].start, 101);
      expect(segments[1].end, 202);
      expect(segments.map((s) => s.text).join(), content);
      expectInvariants(content, segments);
    });

    test('超过 200 字在顿号/分号处二次切分', () {
      final content = '${'甲' * 100}、${'乙' * 100}；${'丙' * 100}。';
      final segments = segmenter.segment(content);
      expect(segments.length, 3);
      expect(segments[0].text, '${'甲' * 100}、');
      expect(segments[1].text, '${'乙' * 100}；');
      expect(segments[2].text, '${'丙' * 100}。');
      expect(segments.map((s) => s.text).join(), content);
      expect(segments.every((s) => s.text.length <= 400), isTrue);
      expectInvariants(content, segments);
    });

    test('单个超长无标点子句按 400 字硬切', () {
      final content = '${'甲' * 450}。';
      final segments = segmenter.segment(content);
      expect(segments.map((s) => s.text.length).toList(), [400, 51]);
      expect(segments.map((s) => s.text).join(), content);
      expect(segments.every((s) => s.text.length <= 400), isTrue);
      expectInvariants(content, segments);
    });

    test('长句中的超长逗号子句先硬切再拼余下子句', () {
      final content = '${'甲' * 450}，短句。';
      final segments = segmenter.segment(content);
      expect(segments.map((s) => s.text).join(), content);
      expect(segments.every((s) => s.text.length <= 400), isTrue);
      expect(segments.length, 3);
      expect(segments[0].text.length, 400);
      expect(segments[1].text, '${'甲' * 50}，');
      expect(segments[2].text, '短句。');
      expectInvariants(content, segments);
    });
  });

  group('offset 连续性', () {
    test('混合文本：索引连续、升序不重叠、可还原、不覆盖换行', () {
      const content =
          '张三说道：“你好。”\n\n李四喊道：「快走！」（旁白）——结束。\n最后一句';
      final segments = segmenter.segment(content);
      expect(segments, isNotEmpty);
      expectInvariants(content, segments);
      final dialogueTexts = segments
          .where((s) => s.isDialogue)
          .map((s) => s.text)
          .toList();
      expect(dialogueTexts, containsAll(<String>['“你好。”', '「快走！」']));
    });
  });
}
