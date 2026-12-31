/// 候选验证 / 书源校验使用的搜索关键词词表与随机选取。
///
/// 关键词取自固定词表：显式传入的关键词优先、不受随机化影响；未显式配置时
/// 从词表随机取一个，避免所有候选都用同一关键词。
library;

import 'dart:math';

/// 校验用搜索关键词词表（顺序稳定：非空、无重复）。
const List<String> kVerifySearchKeywords = <String>[
  '我',
  '的',
  '爱',
  '看',
  '小说',
  '完本',
];

/// 默认随机源：返回 `[0, max)` 的整数。
int _defaultRandomInt(int max) => Random().nextInt(max);

/// 关键词规范化：去首尾空白、丢弃空项、按首次出现去重（保持原顺序）。
List<String> _normalizeKeywords(Iterable<String> keywords) {
  final seen = <String>{};
  final result = <String>[];
  for (final raw in keywords) {
    final keyword = raw.trim();
    if (keyword.isEmpty) continue;
    if (seen.add(keyword)) result.add(keyword);
  }
  return result;
}

/// 从词表 [keywords] 中随机取一个可用关键词。
///
/// - 先把候选去重、跳过空项；
/// - 候选为空（`max <= 0`）或 [randomInt] 返回 null / 越界值时安全回退到
///   首项，不抛异常；
/// - [randomInt] 收到的是候选数量 `max`，应返回 `[0, max)` 的整数；未注入时
///   使用 `Random().nextInt`，注入固定实现即可复现选词结果。
String pickVerifyKeyword({
  int? Function(int max)? randomInt,
  List<String> keywords = kVerifySearchKeywords,
}) {
  final candidates = _normalizeKeywords(keywords);
  if (candidates.isEmpty) return kVerifySearchKeywords.first;
  final max = candidates.length;
  final index = (randomInt ?? _defaultRandomInt)(max);
  if (index == null || index < 0 || index >= max) return candidates.first;
  return candidates[index];
}
