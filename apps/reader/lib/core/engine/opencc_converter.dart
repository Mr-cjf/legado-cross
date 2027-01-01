/// OpenCC 繁简转换（`java.t2s` / `java.s2t` 的纯 Dart 后端）。
///
/// 数据来自 OpenCC（Apache-2.0，见 `opencc_data_ts.dart` / `opencc_data_st.dart`），
/// 以 gzip + base64 常量内嵌：首次转换时懒解压并解析成字典（只做一次，进程内
/// 缓存，`dart:io` 的 `gzip` 仅在 VM/isolate 内可用，纯计算、无文件与网络 IO）。
///
/// 匹配策略与 OpenCC 的默认思路一致：
/// 1. 先按**最长短语**匹配短语表（`TSPhrases` / `STPhrases`）；
/// 2. 短语未命中时用字符表（`TSCharacters` / `STCharacters`）做单字映射；
/// 3. 两者都未命中则保留原字符（英文、数字、标点与未收录字符原样输出）。
///
/// 字典每行只取上游第一个候选值，多候选项不做二次消歧。
library;

import 'dart:convert';
import 'dart:io' show gzip;

import 'opencc_data_st.dart';
import 'opencc_data_ts.dart';

/// OpenCC 繁体/简体转换器。
abstract final class OpenccConverter {
  /// 繁体 → 简体（OpenCC `TSCharacters` + `TSPhrases`，最长短语优先）。
  ///
  /// 空串原样返回。英文、数字、标点与未收录字符原样保留。
  static String t2s(String input) => _convert(input, _simplifiedDictionary);

  /// 简体 → 繁体（OpenCC `STCharacters` + `STPhrases`，最长短语优先）。
  ///
  /// 空串原样返回。英文、数字、标点与未收录字符原样保留。
  static String s2t(String input) => _convert(input, _traditionalDictionary);
}

_OpenccDictionary? _simplifiedDictionaryCache;
_OpenccDictionary? _traditionalDictionaryCache;

_OpenccDictionary get _simplifiedDictionary =>
    _simplifiedDictionaryCache ??= _OpenccDictionary.fromEncoded(
      charactersGzipBase64: openccTsCharactersGzipBase64,
      phrasesGzipBase64: openccTsPhrasesGzipBase64,
    );

_OpenccDictionary get _traditionalDictionary =>
    _traditionalDictionaryCache ??= _OpenccDictionary.fromEncoded(
      charactersGzipBase64: openccStCharactersGzipBase64,
      phrasesGzipBase64: openccStPhrasesGzipBase64,
    );

/// 解析后的 OpenCC 词典：字符表 + 按 key 长度分桶的短语表。
class _OpenccDictionary {
  _OpenccDictionary._({
    required this.characters,
    required this.phrasesByLength,
    required this.phraseFirstUnits,
    required this.maxPhraseLength,
  });

  /// 由 gzip + base64 内嵌文本构建词典（`key\tvalue` 每行一条）。
  factory _OpenccDictionary.fromEncoded({
    required String charactersGzipBase64,
    required String phrasesGzipBase64,
  }) {
    final characters = _decodeDictionary(charactersGzipBase64);
    final phrases = _decodeDictionary(phrasesGzipBase64);
    var maxPhraseLength = 0;
    for (final key in phrases.keys) {
      if (key.length > maxPhraseLength) maxPhraseLength = key.length;
    }
    final phrasesByLength = List<Map<String, String>?>.filled(
      maxPhraseLength + 1,
      null,
    );
    final phraseFirstUnits = <int>{};
    for (final entry in phrases.entries) {
      final length = entry.key.length;
      // 单字短语交给字符表，短语桶只收 2 字及以上。
      if (length < 2) continue;
      (phrasesByLength[length] ??= <String, String>{})[entry.key] =
          entry.value;
      phraseFirstUnits.add(entry.key.codeUnitAt(0));
    }
    return _OpenccDictionary._(
      characters: characters,
      phrasesByLength: phrasesByLength,
      phraseFirstUnits: phraseFirstUnits,
      maxPhraseLength: maxPhraseLength,
    );
  }

  /// 字符级映射（key 单字）。
  final Map<String, String> characters;

  /// 短语级映射，下标为 key 的 code unit 长度（0、1 恒为 null）。
  final List<Map<String, String>?> phrasesByLength;

  /// 短语 key 首字符（code unit）集合：当前字符不在其中时直接跳过短语匹配。
  final Set<int> phraseFirstUnits;

  /// 短语 key 的最大 code unit 长度；0 表示无短语数据。
  final int maxPhraseLength;
}

/// 解压并解析 gzip + base64 内嵌的词表文本（`key\tvalue` 每行一条）。
Map<String, String> _decodeDictionary(String gzipBase64) {
  final text = utf8.decode(gzip.decode(base64Decode(gzipBase64)));
  final dictionary = <String, String>{};
  for (final line in const LineSplitter().convert(text)) {
    if (line.isEmpty) continue;
    final separator = line.indexOf('\t');
    if (separator <= 0 || separator == line.length - 1) continue;
    dictionary[line.substring(0, separator)] = line.substring(separator + 1);
  }
  return dictionary;
}

/// 按最长短语优先 + 字符回退转换 [input]。
String _convert(String input, _OpenccDictionary dictionary) {
  final length = input.length;
  if (length == 0) return input;
  final buffer = StringBuffer();
  var index = 0;
  while (index < length) {
    final remaining = length - index;
    var matchedLength = 0;
    if (dictionary.maxPhraseLength >= 2 &&
        dictionary.phraseFirstUnits.contains(input.codeUnitAt(index))) {
      var maxCandidate = dictionary.maxPhraseLength;
      if (maxCandidate > remaining) maxCandidate = remaining;
      for (var size = maxCandidate; size >= 2; size--) {
        final bucket = dictionary.phrasesByLength[size];
        if (bucket == null) continue;
        final phrase = bucket[input.substring(index, index + size)];
        if (phrase != null) {
          buffer.write(phrase);
          matchedLength = size;
          break;
        }
      }
    }
    if (matchedLength > 0) {
      index += matchedLength;
      continue;
    }
    final character = input[index];
    buffer.write(dictionary.characters[character] ?? character);
    index += 1;
  }
  return buffer.toString();
}
