import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/speech/cast_models.dart';
import 'package:legado_cross/features/reader/speech/voice_catalog.dart';

void main() {
  group('kEdgeChineseVoices', () {
    test('共 14 项、id 前缀 edge:、字段完整', () {
      expect(kEdgeChineseVoices.length, 14);
      expect(kEdgeChineseVoices.map((v) => v.id).toSet().length, 14);
      for (final v in kEdgeChineseVoices) {
        expect(v.id, 'edge:${v.voiceName}');
        expect(v.engine, 'edge');
        expect(v.label, isNotEmpty);
        expect(v.locale, startsWith('zh-'));
        expect(v.gender, anyOf('Female', 'Male'));
      }
      expect(kEdgeChineseVoices.where((v) => v.locale == 'zh-CN').length, 8);
      expect(kEdgeChineseVoices.where((v) => v.locale == 'zh-HK').length, 3);
      expect(kEdgeChineseVoices.where((v) => v.locale == 'zh-TW').length, 3);
    });

    test('edgeVoiceById', () {
      final v = edgeVoiceById('edge:zh-CN-XiaoxiaoNeural');
      expect(v, isNotNull);
      expect(v!.label, '晓晓');
      expect(edgeVoiceById('edge:zh-TW-YunJheNeural')!.label, '云哲');
      expect(edgeVoiceById('edge:no-such'), isNull);
      expect(edgeVoiceById('zh-CN-XiaoxiaoNeural'), isNull);
    });
  });

  group('默认音色映射', () {
    test('VoiceKind → voice name', () {
      expect(defaultEdgeVoiceForVoiceKind(VoiceKind.narrator),
          'zh-CN-YunyangNeural');
      expect(defaultEdgeVoiceForVoiceKind(VoiceKind.maleAdult),
          'zh-CN-YunxiNeural');
      expect(defaultEdgeVoiceForVoiceKind(VoiceKind.femaleAdult),
          'zh-CN-XiaoxiaoNeural');
      expect(defaultEdgeVoiceForVoiceKind(VoiceKind.child),
          'zh-CN-YunxiaNeural');
      expect(defaultEdgeVoiceForVoiceKind(VoiceKind.elder),
          'zh-CN-YunjianNeural');
    });

    test('池 id → voice name，未知回退晓晓', () {
      expect(defaultEdgeVoiceForPoolId('narrator'), 'zh-CN-YunyangNeural');
      expect(defaultEdgeVoiceForPoolId('maleAdult'), 'zh-CN-YunxiNeural');
      expect(defaultEdgeVoiceForPoolId('femaleAdult'), 'zh-CN-XiaoxiaoNeural');
      expect(defaultEdgeVoiceForPoolId('child'), 'zh-CN-YunxiaNeural');
      expect(defaultEdgeVoiceForPoolId('elder'), 'zh-CN-YunjianNeural');
      expect(defaultEdgeVoiceForPoolId('unknown'), 'zh-CN-XiaoxiaoNeural');
      expect(defaultEdgeVoiceForPoolId(''), 'zh-CN-XiaoxiaoNeural');
    });
  });

  group('voiceById 前缀', () {
    test('edge:/openai: 前缀原样保留 id', () {
      final edge = voiceById('edge:zh-CN-XiaoxiaoNeural');
      expect(edge.id, 'edge:zh-CN-XiaoxiaoNeural');
      expect(edge.label, 'zh-CN-XiaoxiaoNeural');
      expect(edge.pitch, 1.0);
      expect(edge.rateMul, 1.0);
      final openai = voiceById('openai:alloy');
      expect(openai.id, 'openai:alloy');
      expect(openai.label, 'alloy');
      expect(voiceById('edge:').label, isNotEmpty);
      expect(voiceById('unknown').id, 'narrator');
      expect(voiceById('').id, 'narrator');
    });
  });
}
