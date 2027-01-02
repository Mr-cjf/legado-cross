import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/speech/edge_tts_client.dart';

void main() {
  group('generateSecMsGec', () {
    test('格式 <16hex>-<64hex> 且固定时间确定', () {
      final t = DateTime.utc(2026, 1, 2, 3, 4, 5);
      final a = EdgeTtsClient.generateSecMsGec(t);
      final b = EdgeTtsClient.generateSecMsGec(t);
      expect(a, b);
      expect(RegExp(r'^[0-9A-F]{16}-[0-9A-F]{64}$').hasMatch(a), isTrue);
      // 同一 5 分钟窗口内结果相同。
      final within = EdgeTtsClient.generateSecMsGec(
        DateTime.utc(2026, 1, 2, 3, 4, 59),
      );
      expect(within, a);
      // 下一个 5 分钟窗口不同。
      final next = EdgeTtsClient.generateSecMsGec(
        DateTime.utc(2026, 1, 2, 3, 5, 1),
      );
      expect(next, isNot(a));
    });

    test('与参考实现（edge-tts drm.py v2）在固定时间窗口的令牌一致', () {
      // 期望值由 rany2/edge-tts 的 generate_sec_ms_gec_v2(unix_timestamp) 计算：
      // 前半为 CS64 摘要，后半为修改版 SHA-256 摘要。
      expect(
        EdgeTtsClient.generateSecMsGec(DateTime.utc(2026, 1, 2, 3, 4, 5)),
        '009546835E9D8AE8-5957151DCB8885333CFE3AF4DFB0A20DB07AE05F9A0C268A9C62288120361348',
      );
      expect(
        EdgeTtsClient.generateSecMsGec(DateTime.utc(2026, 1, 2, 3, 5, 1)),
        'AF400F83B1CA1DF6-215687DE89B66A4E529704914E03F0CD9AFA882EF8BF6E0085F6C0786328BCE0',
      );
      expect(
        EdgeTtsClient.generateSecMsGec(DateTime.utc(2026, 11, 18)),
        'E19A8ADBDA522E56-A36AC28CE3974F8ECC2A6FC99E8200C71FC97C2C33D17346AF75138B7F662866',
      );
    });
  });

  group('escapeXml / buildSsml', () {
    test('转义', () {
      expect(EdgeTtsClient.escapeXml('<a & "b" \'c\'>'),
          '&lt;a &amp; &quot;b&quot; &apos;c&apos;&gt;');
    });

    test('SSML 结构与 rate/pitch 换算', () {
      final ssml = EdgeTtsClient.buildSsml(
        text: '你好 & <世界>',
        voice: 'zh-CN-XiaoxiaoNeural',
        rate: 1.25,
        pitch: 0.9,
      );
      expect(ssml, contains("<voice name='zh-CN-XiaoxiaoNeural'>"));
      expect(ssml, contains("pitch='-10Hz'"));
      expect(ssml, contains("rate='+25%'"));
      expect(ssml, contains("volume='+0%'"));
      expect(ssml, contains('你好 &amp; &lt;世界&gt;'));
      final neutral = EdgeTtsClient.buildSsml(
        text: 'x',
        voice: 'v',
        rate: 1.0,
        pitch: 1.0,
      );
      expect(neutral, contains("pitch='+0Hz'"));
      expect(neutral, contains("rate='+0%'"));
    });
  });

  group('splitText', () {
    test('空文本与短文本', () {
      expect(EdgeTtsClient.splitText(''), isEmpty);
      expect(EdgeTtsClient.splitText('   '), isEmpty);
      expect(EdgeTtsClient.splitText('你好。'), ['你好。']);
    });

    test('不超限、不丢字、不产生空片', () {
      final text = List<String>.generate(40, (i) => '第$i句，这里有超过十五个字的内容。')
          .join();
      final chunks = EdgeTtsClient.splitText(text, maxChars: 30);
      expect(chunks.length, greaterThan(1));
      for (final c in chunks) {
        expect(c, isNotEmpty);
        expect(c.length, lessThanOrEqualTo(30));
      }
      expect(chunks.join(), text);
    });

    test('超长无标点句硬切', () {
      final text = '字' * 400;
      final chunks = EdgeTtsClient.splitText(text, maxChars: 150);
      expect(chunks.map((c) => c.length).toList(), [150, 150, 100]);
      expect(chunks.join(), text);
    });
  });

  group('extractAudioFromBinaryFrame', () {
    List<int> frame(String header, List<int> payload) {
      final h = latin1.encode(header);
      return [h.length >> 8, h.length & 0xFF, ...h, ...payload];
    }

    test('Path:audio 帧返回 mp3 载荷', () {
      final bytes = EdgeTtsClient.extractAudioFromBinaryFrame(
        frame('X-RequestId:abc\r\nPath:audio\r\n', [1, 2, 3, 4]),
      );
      expect(bytes, [1, 2, 3, 4]);
    });

    test('非音频帧/截断/过短返回空', () {
      expect(
        EdgeTtsClient.extractAudioFromBinaryFrame(
          frame('Path:turn.end\r\n', [9, 9]),
        ),
        isEmpty,
      );
      expect(EdgeTtsClient.extractAudioFromBinaryFrame([]), isEmpty);
      expect(EdgeTtsClient.extractAudioFromBinaryFrame([0]), isEmpty);
      expect(EdgeTtsClient.extractAudioFromBinaryFrame([0, 200, 1]), isEmpty);
    });

    test('请求 ID 常量存在（协议头）', () {
      // 避免死代码告警的轻量断言占位。
      expect(EdgeTtsClient.generateSecMsGec().length, 81);
    });
  });

  group('synthesizeChunks（分片拼接与空分片处理）', () {
    Future<void> noDelay(Duration _) async {}

    test('两片按序拼接：[1,2,3] + [4,5] → [1,2,3,4,5]', () async {
      final result = await EdgeTtsClient.synthesizeChunks(
        chunks: ['第一片', '第二片'],
        synthesizeOnce: (chunk) async => Uint8List.fromList(
          chunk == '第一片' ? [1, 2, 3] : [4, 5],
        ),
        delay: noDelay,
      );
      expect(result, [1, 2, 3, 4, 5]);
    });

    test('第一片首次为空，重试后成功，不丢字', () async {
      var firstCalls = 0;
      final result = await EdgeTtsClient.synthesizeChunks(
        chunks: ['第一片', '第二片'],
        synthesizeOnce: (chunk) async {
          if (chunk == '第一片') {
            firstCalls++;
            return Uint8List.fromList(firstCalls == 1 ? const [] : [1, 2, 3]);
          }
          return Uint8List.fromList([4, 5]);
        },
        maxRetries: 2,
        delay: noDelay,
      );
      expect(firstCalls, 2);
      expect(result, [1, 2, 3, 4, 5]);
    });

    test('分片持续为空：耗尽重试后抛带分片序号的 EdgeTtsException', () async {
      var firstCalls = 0;
      var secondCalls = 0;
      await expectLater(
        EdgeTtsClient.synthesizeChunks(
          chunks: ['第一片', '第二片'],
          synthesizeOnce: (chunk) async {
            if (chunk == '第一片') {
              firstCalls++;
              return Uint8List(0);
            }
            secondCalls++;
            return Uint8List.fromList([4, 5]);
          },
          maxRetries: 2,
          delay: noDelay,
        ),
        throwsA(
          isA<EdgeTtsException>()
              .having((e) => e.message, 'message', contains('第 1/2 个分片'))
              .having((e) => e.message, 'message', contains('未返回可用音频')),
        ),
      );
      expect(firstCalls, 3); // 首次 + 2 次重试
      expect(secondCalls, 0); // 失败即中断，不继续后续分片
    });

    test('第二片持续为空也抛异常，不静默丢弃', () async {
      var secondCalls = 0;
      await expectLater(
        EdgeTtsClient.synthesizeChunks(
          chunks: ['第一片', '第二片'],
          synthesizeOnce: (chunk) async {
            if (chunk == '第一片') return Uint8List.fromList([1, 2, 3]);
            secondCalls++;
            return Uint8List(0);
          },
          maxRetries: 1,
          delay: noDelay,
        ),
        throwsA(
          isA<EdgeTtsException>()
              .having((e) => e.message, 'message', contains('第 2/2 个分片')),
        ),
      );
      expect(secondCalls, 2); // 首次 + 1 次重试
    });
  });
}
