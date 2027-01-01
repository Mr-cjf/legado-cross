/// OpenCC 繁简转换（[OpenccConverter]）测试。
///
/// 覆盖：
/// - 繁体 → 简体：常见词（字符级映射）与短语表条目（短语优先于逐字映射）；
/// - 简体 → 繁体：常见词与短语表条目；
/// - 英文、数字、标点、emoji 与未收录字符原样保留；
/// - 空串与长文本混合转换。
///
/// 期望值取自 OpenCC 上游 `TSCharacters`/`TSPhrases`/`STCharacters`/`STPhrases`
/// 数据集（每行首个候选值，最长短语优先）。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/engine/opencc_converter.dart';

void main() {
  group('OpenccConverter.t2s', () {
    test('常见繁体词按字符级映射转为简体', () {
      expect(OpenccConverter.t2s('漢字'), '汉字');
      expect(OpenccConverter.t2s('臺灣'), '台湾');
      expect(OpenccConverter.t2s('繁體字'), '繁体字');
      expect(OpenccConverter.t2s('簡單'), '简单');
      expect(OpenccConverter.t2s('鼠標'), '鼠标');
      expect(OpenccConverter.t2s('說明書'), '说明书');
    });

    test('短语优先于字符级映射', () {
      // TSPhrases 短语：一目瞭然 → 一目了然（逐字会保留「瞭」）。
      expect(OpenccConverter.t2s('一目瞭然'), '一目了然');
      // 短语保护人名/地名用字：乾隆 不转成逐字结果的「干隆」。
      expect(OpenccConverter.t2s('乾隆'), '乾隆');
      // TSPhrases 短语：七逕 → 七迳（逐字会得「七径」）。
      expect(OpenccConverter.t2s('七逕'), '七迳');
    });

    test('英文、数字、标点与 emoji 不变', () {
      expect(OpenccConverter.t2s('Hello, World! 123'), 'Hello, World! 123');
      expect(OpenccConverter.t2s('abc-123_中文'), 'abc-123_中文');
      expect(OpenccConverter.t2s('【測試】'), '【测试】');
      expect(OpenccConverter.t2s('😀'), '😀');
    });

    test('空串原样返回', () {
      expect(OpenccConverter.t2s(''), '');
    });
  });

  group('OpenccConverter.s2t', () {
    test('常见简体词按字符级映射转为繁体', () {
      expect(OpenccConverter.s2t('汉字'), '漢字');
      expect(OpenccConverter.s2t('台湾'), '臺灣');
      expect(OpenccConverter.s2t('繁体字'), '繁體字');
      expect(OpenccConverter.s2t('简单'), '簡單');
      expect(OpenccConverter.s2t('鼠标'), '鼠標');
    });

    test('短语优先于字符级映射', () {
      // STPhrases 短语：一分钟 → 一分鐘（逐字会得「一分鍾」）。
      expect(OpenccConverter.s2t('一分钟'), '一分鐘');
      // STPhrases 短语：一出 → 一齣（逐字会保留「一出」）。
      expect(OpenccConverter.s2t('一出'), '一齣');
      expect(OpenccConverter.s2t('一目了然'), '一目瞭然');
    });

    test('英文、数字、标点与 emoji 不变', () {
      expect(OpenccConverter.s2t('Hello, World! 123'), 'Hello, World! 123');
      expect(OpenccConverter.s2t('abc-123_中文'), 'abc-123_中文');
      expect(OpenccConverter.s2t('😀'), '😀');
    });

    test('空串原样返回', () {
      expect(OpenccConverter.s2t(''), '');
    });
  });

  test('长文本混合转换保持长度，英文与数字原样', () {
    final source = '漢字與繁體中文（測試 2024）' * 200;
    final simplified = OpenccConverter.t2s(source);
    expect(simplified.length, source.length);
    expect(simplified.contains('汉字与繁体中文（测试 2024）'), isTrue);
    expect(OpenccConverter.s2t(simplified), source);
  });
}
