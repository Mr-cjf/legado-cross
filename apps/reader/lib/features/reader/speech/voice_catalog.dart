/// Edge 在线朗读的普通话/粤语/台湾国语音色目录与默认音色映射。
library;

import 'cast_models.dart';

/// 一条可选在线音色。
class TtsVoiceOption {
  const TtsVoiceOption({
    required this.id,
    required this.label,
    required this.engine,
    required this.voiceName,
    required this.locale,
    required this.gender,
  });

  /// 形如 `edge:<voiceName>` 的唯一 id。
  final String id;

  /// 中文展示名。
  final String label;

  /// 引擎标识（当前恒为 `edge`）。
  final String engine;

  /// Edge 协议的 voice name（ShortName）。
  final String voiceName;

  /// 语言区域（如 `zh-CN`）。
  final String locale;

  /// 性别（`Female` / `Male`）。
  final String gender;

  @override
  bool operator ==(Object other) => other is TtsVoiceOption && other.id == id;

  @override
  int get hashCode => id.hashCode;

  @override
  String toString() => 'TtsVoiceOption($id, $label)';
}

/// 14 个中文 Edge 音色（大陆 8、香港 3、台湾 3）。
const List<TtsVoiceOption> kEdgeChineseVoices = <TtsVoiceOption>[
  TtsVoiceOption(
    id: 'edge:zh-CN-XiaoxiaoNeural',
    label: '晓晓',
    engine: 'edge',
    voiceName: 'zh-CN-XiaoxiaoNeural',
    locale: 'zh-CN',
    gender: 'Female',
  ),
  TtsVoiceOption(
    id: 'edge:zh-CN-XiaoyiNeural',
    label: '晓伊',
    engine: 'edge',
    voiceName: 'zh-CN-XiaoyiNeural',
    locale: 'zh-CN',
    gender: 'Female',
  ),
  TtsVoiceOption(
    id: 'edge:zh-CN-YunjianNeural',
    label: '云健',
    engine: 'edge',
    voiceName: 'zh-CN-YunjianNeural',
    locale: 'zh-CN',
    gender: 'Male',
  ),
  TtsVoiceOption(
    id: 'edge:zh-CN-YunxiNeural',
    label: '云希',
    engine: 'edge',
    voiceName: 'zh-CN-YunxiNeural',
    locale: 'zh-CN',
    gender: 'Male',
  ),
  TtsVoiceOption(
    id: 'edge:zh-CN-YunxiaNeural',
    label: '云夏',
    engine: 'edge',
    voiceName: 'zh-CN-YunxiaNeural',
    locale: 'zh-CN',
    gender: 'Male',
  ),
  TtsVoiceOption(
    id: 'edge:zh-CN-YunyangNeural',
    label: '云扬',
    engine: 'edge',
    voiceName: 'zh-CN-YunyangNeural',
    locale: 'zh-CN',
    gender: 'Male',
  ),
  TtsVoiceOption(
    id: 'edge:zh-CN-liaoning-XiaobeiNeural',
    label: '晓北·辽宁',
    engine: 'edge',
    voiceName: 'zh-CN-liaoning-XiaobeiNeural',
    locale: 'zh-CN',
    gender: 'Female',
  ),
  TtsVoiceOption(
    id: 'edge:zh-CN-shaanxi-XiaoniNeural',
    label: '晓妮·陕西',
    engine: 'edge',
    voiceName: 'zh-CN-shaanxi-XiaoniNeural',
    locale: 'zh-CN',
    gender: 'Female',
  ),
  TtsVoiceOption(
    id: 'edge:zh-HK-HiuGaaiNeural',
    label: '晓佳',
    engine: 'edge',
    voiceName: 'zh-HK-HiuGaaiNeural',
    locale: 'zh-HK',
    gender: 'Female',
  ),
  TtsVoiceOption(
    id: 'edge:zh-HK-HiuMaanNeural',
    label: '晓曼',
    engine: 'edge',
    voiceName: 'zh-HK-HiuMaanNeural',
    locale: 'zh-HK',
    gender: 'Female',
  ),
  TtsVoiceOption(
    id: 'edge:zh-HK-WanLungNeural',
    label: '云龙',
    engine: 'edge',
    voiceName: 'zh-HK-WanLungNeural',
    locale: 'zh-HK',
    gender: 'Male',
  ),
  TtsVoiceOption(
    id: 'edge:zh-TW-HsiaoChenNeural',
    label: '晓臻',
    engine: 'edge',
    voiceName: 'zh-TW-HsiaoChenNeural',
    locale: 'zh-TW',
    gender: 'Female',
  ),
  TtsVoiceOption(
    id: 'edge:zh-TW-HsiaoYuNeural',
    label: '晓雨',
    engine: 'edge',
    voiceName: 'zh-TW-HsiaoYuNeural',
    locale: 'zh-TW',
    gender: 'Female',
  ),
  TtsVoiceOption(
    id: 'edge:zh-TW-YunJheNeural',
    label: '云哲',
    engine: 'edge',
    voiceName: 'zh-TW-YunJheNeural',
    locale: 'zh-TW',
    gender: 'Male',
  ),
];

/// 按 id（`edge:<voiceName>`）查音色；未找到返回 null。
TtsVoiceOption? edgeVoiceById(String id) {
  for (final voice in kEdgeChineseVoices) {
    if (voice.id == id) return voice;
  }
  return null;
}

/// 各 [VoiceKind] 对应的默认 Edge voice name。
String defaultEdgeVoiceForVoiceKind(VoiceKind kind) {
  switch (kind) {
    case VoiceKind.narrator:
      return 'zh-CN-YunyangNeural';
    case VoiceKind.maleAdult:
      return 'zh-CN-YunxiNeural';
    case VoiceKind.femaleAdult:
      return 'zh-CN-XiaoxiaoNeural';
    case VoiceKind.child:
      return 'zh-CN-YunxiaNeural';
    case VoiceKind.elder:
      return 'zh-CN-YunjianNeural';
  }
}

/// 按音色池 id（narrator/maleAdult/femaleAdult/child/elder）取默认 voice name；
/// 未知 id 回退晓晓。
String defaultEdgeVoiceForPoolId(String id) {
  for (final kind in VoiceKind.values) {
    if (kind.name == id) return defaultEdgeVoiceForVoiceKind(kind);
  }
  return 'zh-CN-XiaoxiaoNeural';
}
