/// 把章节正文（normalizedContent）切分为待朗读的句子片段。
///
/// 纯函数、无 IO；[SpeechSegment.start] / [SpeechSegment.end] 为输入字符串的
/// UTF-16 偏移，区间 [start, end)，可直接用 `content.substring(start, end)` 还原。
///
/// 规则摘要：
/// - 按 `\n` 分段（不覆盖换行符）；空行跳过。
/// - 段内同段闭合的配对引号（「」、“”、『』、"…"、'…'）识别为对白块；未闭合的
///   开引号不算对白，整段按旁白切分。
/// - 对白块包含引号及引号后紧跟的句末标点；块内与旁白块都按句末标点
///   （。！？；…!? 及连续标点与右引号）切句。
/// - 单句超过 200 字在逗号/顿号/分号处二次切分；单个子句仍超过 400 字时硬切。
library;

import 'cast_models.dart';

/// 正文切片器。
class SpeechSegmenter {
  const SpeechSegmenter();

  /// 触发二次切分的句长上限（UTF-16 长度）。
  static const int longSentenceLimit = 200;

  /// 硬切上限：二次切分后仍超过该长度的子句按此长度硬切。
  static const int hardCutLimit = 400;

  static const String _sentenceEnds = '。！？；…!?';
  static const String _softBreaks = '，、；,;';
  static const String _closingQuotes = '」”』"\'';
  static const Map<String, String> _quotePairs = <String, String>{
    '「': '」',
    '“': '”',
    '『': '』',
    '"': '"',
    "'": "'",
  };

  /// 把 [content]（章节 normalizedContent）切分为按 start 升序、不重叠的片段。
  List<SpeechSegment> segment(String content) {
    if (content.isEmpty) return const <SpeechSegment>[];
    final out = <SpeechSegment>[];
    final length = content.length;
    var lineStart = 0;
    while (lineStart <= length) {
      final newline = content.indexOf('\n', lineStart);
      final lineEnd = newline < 0 ? length : newline;
      if (lineEnd > lineStart) {
        _segmentParagraph(content, lineStart, lineEnd, out);
      }
      if (newline < 0) break;
      lineStart = newline + 1;
    }
    return out;
  }

  void _segmentParagraph(
    String content,
    int paragraphStart,
    int paragraphEnd,
    List<SpeechSegment> out,
  ) {
    var cursor = paragraphStart;
    var i = paragraphStart;
    while (i < paragraphEnd) {
      final closer = _quotePairs[content[i]];
      if (closer == null) {
        i++;
        continue;
      }
      final closeIndex = content.indexOf(closer, i + 1);
      if (closeIndex < 0 || closeIndex >= paragraphEnd) {
        // 未闭合的开引号：不作为对白，继续向后寻找其它配对。
        i++;
        continue;
      }
      var blockEnd = closeIndex + 1;
      // 引号后的句末标点并入对白块（如 “你好”。）。
      while (blockEnd < paragraphEnd && _isSentenceEnd(content[blockEnd])) {
        blockEnd++;
      }
      if (i > cursor) {
        _emitBlock(content, cursor, i, false, out);
      }
      _emitBlock(content, i, blockEnd, true, out);
      cursor = blockEnd;
      i = blockEnd;
    }
    if (cursor < paragraphEnd) {
      _emitBlock(content, cursor, paragraphEnd, false, out);
    }
  }

  void _emitBlock(
    String content,
    int blockStart,
    int blockEnd,
    bool isDialogue,
    List<SpeechSegment> out,
  ) {
    var start = blockStart;
    var i = blockStart;
    while (i < blockEnd) {
      if (_isSentenceEnd(content[i])) {
        var end = i + 1;
        // 连续句末标点与右引号并入当前句。
        while (end < blockEnd &&
            (_isSentenceEnd(content[end]) || _isClosingQuote(content[end]))) {
          end++;
        }
        _emitSentence(content, start, end, isDialogue, out);
        start = end;
        i = end;
      } else {
        i++;
      }
    }
    if (start < blockEnd) {
      _emitSentence(content, start, blockEnd, isDialogue, out);
    }
  }

  void _emitSentence(
    String content,
    int start,
    int end,
    bool isDialogue,
    List<SpeechSegment> out,
  ) {
    if (end - start > longSentenceLimit) {
      for (final piece in _splitLongSentence(content, start, end)) {
        _appendSegment(content, piece.$1, piece.$2, isDialogue, out);
      }
    } else {
      _appendSegment(content, start, end, isDialogue, out);
    }
  }

  /// 长句二次切分：先在逗号/顿号/分号处切子句，再按 200 字贪心合并；
  /// 单子句超过 400 字时按 400 字硬切（不拆开代理对）。
  List<(int, int)> _splitLongSentence(String content, int start, int end) {
    final clauses = <(int, int)>[];
    var clauseStart = start;
    var i = start;
    while (i < end) {
      if (_softBreaks.contains(content[i])) {
        var clauseEnd = i + 1;
        while (clauseEnd < end &&
            (_softBreaks.contains(content[clauseEnd]) ||
                _isClosingQuote(content[clauseEnd]))) {
          clauseEnd++;
        }
        clauses.add((clauseStart, clauseEnd));
        clauseStart = clauseEnd;
        i = clauseEnd;
      } else {
        i++;
      }
    }
    if (clauseStart < end) {
      clauses.add((clauseStart, end));
    }

    final result = <(int, int)>[];
    var groupStart = -1;
    var groupEnd = -1;
    void flush() {
      if (groupStart >= 0) {
        result.add((groupStart, groupEnd));
        groupStart = -1;
        groupEnd = -1;
      }
    }

    for (final clause in clauses) {
      final clauseStartIndex = clause.$1;
      final clauseEndIndex = clause.$2;
      final clauseLength = clauseEndIndex - clauseStartIndex;
      if (clauseLength > hardCutLimit) {
        flush();
        var pieceStart = clauseStartIndex;
        while (pieceStart < clauseEndIndex) {
          var pieceEnd = pieceStart + hardCutLimit;
          if (pieceEnd > clauseEndIndex) pieceEnd = clauseEndIndex;
          if (pieceEnd < clauseEndIndex &&
              _splitsSurrogatePair(content, pieceEnd)) {
            pieceEnd--;
          }
          if (pieceEnd <= pieceStart) {
            pieceEnd = pieceStart + hardCutLimit;
            if (pieceEnd > clauseEndIndex) pieceEnd = clauseEndIndex;
          }
          result.add((pieceStart, pieceEnd));
          pieceStart = pieceEnd;
        }
        continue;
      }
      if (groupStart < 0) {
        groupStart = clauseStartIndex;
        groupEnd = clauseEndIndex;
      } else if (groupEnd - groupStart + clauseLength <= longSentenceLimit) {
        groupEnd = clauseEndIndex;
      } else {
        flush();
        groupStart = clauseStartIndex;
        groupEnd = clauseEndIndex;
      }
    }
    flush();
    return result;
  }

  void _appendSegment(
    String content,
    int start,
    int end,
    bool isDialogue,
    List<SpeechSegment> out,
  ) {
    if (end <= start) return;
    final text = content.substring(start, end);
    if (text.trim().isEmpty) return;
    out.add(
      SpeechSegment(
        index: out.length,
        start: start,
        end: end,
        text: text,
        isDialogue: isDialogue,
        speakerId: null,
        confidence: 0,
      ),
    );
  }

  static bool _isSentenceEnd(String ch) => _sentenceEnds.contains(ch);

  static bool _isClosingQuote(String ch) => _closingQuotes.contains(ch);

  static bool _splitsSurrogatePair(String content, int index) {
    if (index <= 0 || index >= content.length) return false;
    final before = content.codeUnitAt(index - 1);
    final after = content.codeUnitAt(index);
    return before >= 0xD800 &&
        before <= 0xDBFF &&
        after >= 0xDC00 &&
        after <= 0xDFFF;
  }
}
