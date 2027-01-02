/// 对白说话人归属与角色名册推断（纯函数、无 IO）。
///
/// 输入章节 normalizedContent、章节序号与已有 [CastDocument]，输出带说话人的
/// 切片与更新后的角色文档。规则见 [CastResolver.analyze]。
library;

import 'cast_models.dart';
import 'speech_segmenter.dart';

/// 一次章节分析的结果：[segments] 带说话人归属，[cast] 为更新后的角色文档。
class CastAnalysis {
  const CastAnalysis({required this.segments, required this.cast});

  final List<SpeechSegment> segments;
  final CastDocument cast;
}

/// 把正文切片归属到角色并维护角色名册。
class CastResolver {
  const CastResolver();

  static const int _preWindow = 30;
  static const int _postWindow = 12;
  static const int _maxAdverbGap = 6;
  static const int _minNameLength = 2;
  static const int _maxNameLength = 4;

  /// 候选名回看窗口：足够盖住前面的停用前缀；超出窗口无法确认前边界时放弃。
  static const int _maxNameLookback = 24;

  /// 分析一章正文。
  ///
  /// 1. [SpeechSegmenter] 切分；
  /// 2. 扫描「{2~4 汉字姓名/称谓} + 说话动词」抽取候选角色：候选名不得含
  ///    结构助词/虚词、不得从更长句子片段中截取（前边界合法），同章 ≥2 次或
  ///    出现在「X说：」/引号后紧随等明确归属位置才入册，每章最多 60 个、
  ///    合计 ≤60；历史上误抽的角色（含「的/地/之」或超长汉字串）会从名册移除；
  /// 3. 对每个切片：命中的 override（章节+区间+hash 全等）优先，置信度 1.0；
  ///    对白段在前 30 字符找最近的「角色名/别名 + 说话动词」、后 12 字符找
  ///    紧随的归属，或引号内「X说：……」；命中置信度 ≥0.8，未确定时
  ///    speakerId 为 null、confidence 为 0.3；旁白段 speakerId 为 null。
  CastAnalysis analyze({
    required String content,
    required int chapterIndex,
    required CastDocument cast,
  }) {
    final rawSegments = const SpeechSegmenter().segment(content);
    final candidates = _extractCandidates(content);
    // 已有角色的 kind/gender/voiceId 按用户设定保留，只把新角色补进名册。
    final nextCast = _mergeNewCharacters(cast, candidates);
    final roster = _buildRoster(nextCast);
    final overrides = _buildOverrideIndex(nextCast, chapterIndex);

    final resolved = <SpeechSegment>[];
    for (final segment in rawSegments) {
      final override = overrides[_overrideKey(chapterIndex, segment.start, segment.end)];
      if (override != null &&
          override.hash ==
              fnv1a32OfRange(content, segment.start, segment.end)) {
        resolved.add(_withSpeaker(segment, override.speakerId, 1.0));
        continue;
      }
      if (!segment.isDialogue) {
        resolved.add(_withSpeaker(segment, null, 0.0));
        continue;
      }
      final attribution = _attributeDialogue(content, segment, roster);
      resolved.add(
        _withSpeaker(segment, attribution.speakerId, attribution.confidence),
      );
    }
    return CastAnalysis(
      segments: List<SpeechSegment>.unmodifiable(resolved),
      cast: nextCast,
    );
  }

  /// 解析说话人对应音色：null/旁白 → narrator；角色 voiceId 非空 → voiceById，
  /// 否则按 kind 取默认音色；未知 id 回退旁白。
  VoiceProfile resolveVoice(CastDocument cast, String? speakerId) {
    if (speakerId == null || speakerId.trim().isEmpty) {
      return defaultVoiceFor(VoiceKind.narrator);
    }
    final character = cast.characterById(speakerId);
    if (character != null) {
      final voiceId = character.voiceId?.trim();
      if (voiceId != null && voiceId.isNotEmpty) return voiceById(voiceId);
      return defaultVoiceFor(character.kind);
    }
    for (final voice in kDefaultVoices) {
      if (voice.id == speakerId) return voice;
    }
    return defaultVoiceFor(VoiceKind.narrator);
  }

  // ---------------------------------------------------------------------------
  // 名册维护
  // ---------------------------------------------------------------------------

  CastDocument _mergeNewCharacters(
    CastDocument cast,
    Map<String, _Candidate> candidates,
  ) {
    var next = _dropMisExtractedCharacters(cast);
    final eligible = candidates.values
        .where((candidate) => candidate.explicitPosition || candidate.count >= 2)
        .toList()
      ..sort((a, b) {
        final byCount = b.count.compareTo(a.count);
        if (byCount != 0) return byCount;
        return a.firstIndex.compareTo(b.firstIndex);
      });
    var added = 0;
    for (final candidate in eligible) {
      if (added >= CastDocument.maxCharacters) break;
      if (next.characters.length >= CastDocument.maxCharacters) break;
      if (_findCharacterByName(next, candidate.name) != null) continue;
      final heuristic = _inferKindAndGender(candidate.name);
      final profile = CharacterProfile(
        id: castIdForName(candidate.name),
        name: candidate.name,
        gender: heuristic.gender,
        kind: heuristic.kind,
      );
      if (next.characterById(profile.id) != null) continue;
      next = next.upsertCharacter(profile);
      added++;
    }
    return next;
  }

  CharacterProfile? _findCharacterByName(CastDocument cast, String name) {
    final normalized = normalizeCastName(name);
    if (normalized.isEmpty) return null;
    for (final character in cast.characters) {
      if (normalizeCastName(character.name) == normalized) return character;
      for (final alias in character.aliases) {
        if (normalizeCastName(alias) == normalized) return character;
      }
    }
    return null;
  }

  /// 移除历史上被误抽进名册的角色（如「黄结实的脖子」），只剔除明显不是
  /// 人名的条目：名字含结构助词「的/地/之」，或是超过 4 个汉字的纯汉字串。
  CastDocument _dropMisExtractedCharacters(CastDocument cast) {
    final kept = cast.characters
        .where((character) => !_isMisExtractedName(character.name))
        .toList(growable: false);
    if (kept.length == cast.characters.length) return cast;
    return cast.copyWith(characters: kept);
  }

  /// 明显误抽的名字：含结构助词，或超过姓名长度上限的纯汉字串。
  bool _isMisExtractedName(String rawName) {
    final name = normalizeCastName(rawName);
    if (name.isEmpty) return false;
    for (var i = 0; i < name.length; i++) {
      if (_misExtractMarkerChars.contains(name[i])) return true;
    }
    if (name.length <= _maxNameLength) return false;
    for (var i = 0; i < name.length; i++) {
      if (!_isHanChar(name[i])) return false;
    }
    return true;
  }

  List<_RosterEntry> _buildRoster(CastDocument cast) {
    final entries = <_RosterEntry>[];
    for (final character in cast.characters) {
      if (_isMisExtractedName(character.name)) continue;
      final name = normalizeCastName(character.name);
      if (name.isNotEmpty) {
        entries.add(_RosterEntry(name, character.id));
      }
      for (final rawAlias in character.aliases) {
        if (_isMisExtractedName(rawAlias)) continue;
        final alias = normalizeCastName(rawAlias);
        if (alias.isNotEmpty && alias != name) {
          entries.add(_RosterEntry(alias, character.id));
        }
      }
    }
    return entries;
  }

  Map<String, CastOverride> _buildOverrideIndex(
    CastDocument cast,
    int chapterIndex,
  ) {
    final map = <String, CastOverride>{};
    for (final override in cast.overrides) {
      if (override.chapterIndex != chapterIndex) continue;
      map[_overrideKey(chapterIndex, override.start, override.end)] = override;
    }
    return map;
  }

  String _overrideKey(int chapterIndex, int start, int end) =>
      '$chapterIndex:$start:$end';

  SpeechSegment _withSpeaker(
    SpeechSegment segment,
    String? speakerId,
    double confidence,
  ) {
    return SpeechSegment(
      index: segment.index,
      start: segment.start,
      end: segment.end,
      text: segment.text,
      isDialogue: segment.isDialogue,
      speakerId: speakerId,
      confidence: confidence,
    );
  }

  // ---------------------------------------------------------------------------
  // 对白归属
  // ---------------------------------------------------------------------------

  _Attribution _attributeDialogue(
    String content,
    SpeechSegment segment,
    List<_RosterEntry> roster,
  ) {
    if (roster.isEmpty) return const _Attribution(null, 0.3);
    final inside = _insideBlockHit(content, segment, roster);
    if (inside != null) {
      return _Attribution(inside.characterId, 0.9);
    }
    final hits = <_Hit>[];
    final preStart = segment.start - _preWindow < 0
        ? 0
        : segment.start - _preWindow;
    hits.addAll(
      _findHits(
        content,
        preStart,
        segment.start,
        roster,
        post: false,
        segmentStart: segment.start,
        segmentEnd: segment.end,
      ),
    );
    final postEnd = segment.end + _postWindow > content.length
        ? content.length
        : segment.end + _postWindow;
    hits.addAll(
      _findHits(
        content,
        segment.end,
        postEnd,
        roster,
        post: true,
        segmentStart: segment.start,
        segmentEnd: segment.end,
      ),
    );
    if (hits.isEmpty) return const _Attribution(null, 0.3);
    hits.sort((a, b) {
      final byDistance = a.distance.compareTo(b.distance);
      if (byDistance != 0) return byDistance;
      if (a.isPost != b.isPost) return a.isPost ? 1 : -1;
      return b.nameStart.compareTo(a.nameStart);
    });
    final best = hits.first;
    final distinctSpeakers = <String>{for (final hit in hits) hit.characterId};
    final confidence =
        distinctSpeakers.length == 1 && best.distance <= 5 ? 0.9 : 0.8;
    return _Attribution(best.characterId, confidence);
  }

  /// 引号内「X说：……」/「X：……」直接归属 X。
  _Hit? _insideBlockHit(
    String content,
    SpeechSegment segment,
    List<_RosterEntry> roster,
  ) {
    if (segment.start >= content.length) return null;
    if (!_openingQuoteChars.contains(content[segment.start])) return null;
    final innerStart = segment.start + 1;
    final innerEnd = segment.end;
    if (innerStart >= innerEnd) return null;
    for (final entry in roster) {
      final name = entry.name;
      if (name.isEmpty) continue;
      var from = innerStart;
      while (true) {
        final idx = content.indexOf(name, from);
        if (idx < 0 || idx + name.length > innerEnd) break;
        if (idx - innerStart > 1) break;
        if (idx > innerStart && !_isSkippablePunct(content[idx - 1])) {
          from = idx + 1;
          continue;
        }
        var cursor = idx + name.length;
        final verb = _matchVerbAt(content, cursor);
        if (verb != null) cursor += verb.length;
        while (cursor < innerEnd && _isWhitespace(content[cursor])) {
          cursor++;
        }
        if (cursor < innerEnd &&
            (content[cursor] == '：' || content[cursor] == ':')) {
          return _Hit(entry.characterId, 0, false, idx);
        }
        from = idx + 1;
      }
    }
    return null;
  }

  List<_Hit> _findHits(
    String content,
    int windowStart,
    int windowEnd,
    List<_RosterEntry> roster, {
    required bool post,
    required int segmentStart,
    required int segmentEnd,
  }) {
    if (windowStart >= windowEnd) return const <_Hit>[];
    final occurrences = <_Occurrence>[];
    for (final entry in roster) {
      final name = entry.name;
      if (name.isEmpty) continue;
      var from = windowStart;
      while (true) {
        final idx = content.indexOf(name, from);
        if (idx < 0 || idx + name.length > windowEnd) break;
        occurrences.add(_Occurrence(entry, idx, idx + name.length));
        from = idx + 1;
      }
    }
    if (occurrences.isEmpty) return const <_Hit>[];

    // 最长匹配：被更长名字完整覆盖的短名 occurrence 丢弃（张三 ≠ 张三丰）。
    final filtered = <_Occurrence>[];
    for (final occurrence in occurrences) {
      final occurrenceLength = occurrence.end - occurrence.start;
      var covered = false;
      for (final other in occurrences) {
        if (identical(other, occurrence)) continue;
        final otherLength = other.end - other.start;
        if (otherLength <= occurrenceLength) continue;
        if (other.start <= occurrence.start && other.end >= occurrence.end) {
          covered = true;
          break;
        }
      }
      if (!covered) filtered.add(occurrence);
    }

    final hits = <_Hit>[];
    for (final occurrence in filtered) {
      final hit = _hitAt(
        content,
        occurrence,
        post: post,
        segmentStart: segmentStart,
        segmentEnd: segmentEnd,
      );
      if (hit != null) hits.add(hit);
    }
    return hits;
  }

  _Hit? _hitAt(
    String content,
    _Occurrence occurrence, {
    required bool post,
    required int segmentStart,
    required int segmentEnd,
  }) {
    if (!_hasNameBoundaryBefore(content, occurrence.start)) return null;
    if (post) {
      // 后置归属：对白结束到名字之间只能有标点/空白。
      for (var i = segmentEnd; i < occurrence.start; i++) {
        if (!_isSkippablePunct(content[i]) && !_isWhitespace(content[i])) {
          return null;
        }
      }
    }
    // 选项 B：名字后直接冒号（如「张三：「……」」）。
    var cursor = occurrence.end;
    while (cursor < content.length && _isWhitespace(content[cursor])) {
      cursor++;
    }
    if (cursor < content.length &&
        (content[cursor] == '：' || content[cursor] == ':')) {
      return _buildHit(
        content,
        occurrence,
        cursor + 1,
        post: post,
        segmentStart: segmentStart,
        segmentEnd: segmentEnd,
      );
    }
    // 选项 A：名字 + 至多 6 个副词字符 + 说话动词。
    cursor = occurrence.end;
    var gap = 0;
    while (gap <= _maxAdverbGap) {
      final verb = _matchVerbAt(content, cursor);
      if (verb != null) {
        return _buildHit(
          content,
          occurrence,
          cursor + verb.length,
          post: post,
          segmentStart: segmentStart,
          segmentEnd: segmentEnd,
        );
      }
      if (cursor >= content.length) break;
      if (!_adverbGapChars.contains(content[cursor])) break;
      cursor++;
      gap++;
    }
    return null;
  }

  _Hit? _buildHit(
    String content,
    _Occurrence occurrence,
    int verbEnd, {
    required bool post,
    required int segmentStart,
    required int segmentEnd,
  }) {
    final quotePos = _introducedQuotePos(content, verbEnd);
    if (quotePos != null) {
      if (post) return null; // 该归属介绍的是后面另一段对白。
      if (quotePos != segmentStart) return null; // 该归属属于别的对白。
    }
    if (!post) {
      if (verbEnd > segmentStart) return null;
      // 归属动词与当前对白之间不能隔着另一个句子的句末标点。
      for (var i = verbEnd; i < segmentStart; i++) {
        if (_isSentenceEnd(content[i])) return null;
      }
      final distance = segmentStart - verbEnd;
      return _Hit(occurrence.entry.characterId, distance, false, occurrence.start);
    }
    final distance = occurrence.start - segmentEnd;
    return _Hit(
      occurrence.entry.characterId,
      distance < 0 ? 0 : distance,
      true,
      occurrence.start,
    );
  }

  /// 若 [from] 之后（跳过空白与可选冒号/逗号）紧跟开引号，返回该引号位置。
  int? _introducedQuotePos(String content, int from) {
    var i = from;
    while (i < content.length && _isWhitespace(content[i])) {
      i++;
    }
    if (i < content.length &&
        (content[i] == '：' || content[i] == ':' || content[i] == '，' || content[i] == ',')) {
      i++;
      while (i < content.length && _isWhitespace(content[i])) {
        i++;
      }
    }
    if (i < content.length && _openingQuoteChars.contains(content[i])) {
      return i;
    }
    return null;
  }

  // ---------------------------------------------------------------------------
  // 名册抽取
  // ---------------------------------------------------------------------------

  Map<String, _Candidate> _extractCandidates(String content) {
    final result = <String, _Candidate>{};
    var i = 0;
    final length = content.length;
    while (i < length) {
      final verb = _matchVerbAt(content, i);
      if (verb == null) {
        i++;
        continue;
      }
      final match = _nameBefore(content, i);
      if (match != null) {
        final candidate = result.putIfAbsent(
          match.name,
          () => _Candidate(match.name, match.start),
        );
        if (candidate.positions.add(match.start)) {
          candidate.count++;
          if (_looksExplicitAttribution(
            content,
            match.start,
            i + verb.length,
          )) {
            candidate.explicitPosition = true;
          }
        }
      }
      i += verb.length;
    }
    return result;
  }

  /// 明确归属位置：动词后紧跟「：」/「:」，或名字紧跟在右引号（可隔标点）之后。
  bool _looksExplicitAttribution(String content, int nameStart, int verbEnd) {
    var cursor = verbEnd;
    while (cursor < content.length && _isWhitespace(content[cursor])) {
      cursor++;
    }
    if (cursor < content.length &&
        (content[cursor] == '：' || content[cursor] == ':')) {
      return true;
    }
    var back = nameStart - 1;
    var steps = 0;
    while (back >= 0 && steps < 3) {
      final ch = content[back];
      if (_closingQuoteChars.contains(ch)) return true;
      if (_isSkippablePunct(ch) || _isWhitespace(ch)) {
        back--;
        steps++;
        continue;
      }
      break;
    }
    return false;
  }

  String? _matchVerbAt(String content, int index) {
    for (final verb in _verbsByLength) {
      if (content.startsWith(verb, index)) return verb;
    }
    return null;
  }

  /// 从说话动词前回看汉字串，清洗并校验出候选姓名。
  ///
  /// 精确性优先：候选名必须是 2~4 个汉字的姓名/称谓（「王小明」「欧阳修」
  /// 「司马相如」均可），不含结构助词与虚词、不是停用词，且名字前必须是明确
  /// 边界。这样「黄结实的脖子说道」不会被整段截成 6 字名，也不会从更长句子
  /// 里切出任意子串。
  _NameMatch? _nameBefore(String content, int verbStart) {
    var lo = verbStart;
    while (lo > 0 &&
        verbStart - lo < _maxNameLookback &&
        _isHanChar(content[lo - 1])) {
      lo--;
    }
    // 汉字串超出回看窗口时无法确认前边界，宁缺毋滥。
    if (lo > 0 &&
        verbStart - lo >= _maxNameLookback &&
        _isHanChar(content[lo - 1])) {
      return null;
    }
    var hi = verbStart;
    if (hi <= lo) return null;
    // 去掉尾部副词短语、助词与说话动词残片（如「张三突然说道」「张三笑着说」）。
    var trimmed = true;
    while (trimmed && hi - lo >= _minNameLength) {
      trimmed = false;
      for (final token in _trailingAdverbTokensByLength) {
        if (hi - lo - token.length >= _minNameLength &&
            content.startsWith(token, hi - token.length)) {
          hi -= token.length;
          trimmed = true;
          break;
        }
      }
      if (trimmed) continue;
      while (hi > lo && _trailingSkipChars.contains(content[hi - 1])) {
        hi--;
        trimmed = true;
      }
    }
    if (hi - lo < _minNameLength) return null;
    var text = content.substring(lo, hi);
    // 连接词/介词之后才是最近的名字（如「李四和张三说道」）。
    final cut = _lastConnectorIndex(text);
    if (cut >= 0 && text.length - cut - 1 >= _minNameLength) {
      lo += cut + 1;
      text = content.substring(lo, hi);
    }
    // 去掉前部停用词/副词（保留至少 2 字）。
    var changed = true;
    while (changed && text.isNotEmpty) {
      changed = false;
      for (final token in _leadingStopTokensByLength) {
        if (text.startsWith(token) &&
            text.length - token.length >= _minNameLength) {
          lo += token.length;
          text = text.substring(token.length);
          changed = true;
          break;
        }
      }
    }
    if (!_isCandidateName(content, lo, text)) return null;
    return _NameMatch(text, lo);
  }

  /// 候选名校验：2~4 个汉字、不得含结构助词/虚词、不是停用词，且前边界合法。
  bool _isCandidateName(String content, int start, String text) {
    if (text.length < _minNameLength || text.length > _maxNameLength) {
      return false;
    }
    for (var i = 0; i < text.length; i++) {
      final ch = text[i];
      if (!_isHanChar(ch)) return false;
      if (_forbiddenNameChars.contains(ch)) return false;
    }
    if (_nameStopWords.contains(text)) return false;
    return _hasNameBoundaryBefore(content, start);
  }

  int _lastConnectorIndex(String text) {
    var last = -1;
    for (var i = 0; i < text.length; i++) {
      if (_connectorChars.contains(text[i])) last = i;
    }
    return last;
  }

  /// 名字前一个字符必须是边界（非汉字、行首，或代词/副词/否定词/能愿词等），
  /// 避免把「张三丰说道」里的「三丰」当别名命中，也避免把「对张三说道」的
  /// 听者、「黄结实的脖子说道」的领属语当成说话人。结构性助词（的/地/得/
  /// 着/了）与介词（和/与/跟/对/向/把/被/给/让等）不在边界集内。
  bool _hasNameBoundaryBefore(String content, int start) {
    if (start <= 0) return true;
    final ch = content[start - 1];
    if (!_isHanChar(ch)) return true;
    return _preBoundaryChars.contains(ch);
  }

  // ---------------------------------------------------------------------------
  // 类型启发
  // ---------------------------------------------------------------------------

  /// 由称呼词推断 kind/gender：年长、儿童称呼优先于泛性别称呼；
  /// 不使用任何「女性气质字」；无法判断回退 maleAdult + unknown。
  _Heuristic _inferKindAndGender(String rawName) {
    final name = normalizeCastName(rawName);
    for (final term in _elderTerms) {
      if (name.contains(term)) {
        return const _Heuristic(VoiceKind.elder, CastGender.unknown);
      }
    }
    for (final term in _childTerms) {
      if (name.contains(term)) {
        return const _Heuristic(VoiceKind.child, CastGender.unknown);
      }
    }
    for (final term in _femaleTerms) {
      if (name.contains(term)) {
        return const _Heuristic(VoiceKind.femaleAdult, CastGender.female);
      }
    }
    for (final term in _maleTerms) {
      if (name.contains(term)) {
        return const _Heuristic(VoiceKind.maleAdult, CastGender.male);
      }
    }
    return const _Heuristic(VoiceKind.maleAdult, CastGender.unknown);
  }

  // ---------------------------------------------------------------------------
  // 静态词表
  // ---------------------------------------------------------------------------

  static const List<String> _verbs = <String>[
    '低声道', '轻声道', '沉声道', '冷声道', '冷冷道', '淡淡道', '慢慢道',
    '说道', '问道', '答道', '喊道', '吼道', '笑道', '叹道', '喝道', '叫道',
    '骂道', '哭道', '惊呼', '反问', '回答', '开口', '低声', '轻声',
    '说', '道', '问', '答', '喊', '叫', '笑', '吼',
  ];

  static final List<String> _verbsByLength = List<String>.of(_verbs)
    ..sort((a, b) => b.length.compareTo(a.length));

  static const List<String> _leadingStopTokens = <String>[
    '我们', '你们', '他们', '她们', '它们', '咱们', '大家', '众人', '有人',
    '那人', '此人', '对方', '别人', '旁人', '自己',
    '这时', '此时', '那时', '同时', '随即', '然后', '于是', '接着', '忽然',
    '突然', '猛然', '连忙', '急忙', '赶紧', '不禁',
    '随后', '闻言', '听罢', '说罢', '说完', '见状', '最后', '后来',
    '半晌', '片刻', '良久',
    '两人', '二人', '三人', '四人', '几人', '一个', '一些', '所有',
    '冷冷', '淡淡', '微微', '轻轻', '缓缓', '低声', '轻声', '沉声', '冷声',
    '怒声', '大声', '小声', '厉声', '柔声', '颤声', '失声', '知道', '难道',
    '他', '她', '它', '我', '你', '这', '那', '又', '也', '便', '就', '才',
    '都', '还', '只', '正', '在', '再', '已', '却', '竟', '连', '忙', '急',
    '忽', '突', '猛', '微', '轻', '缓', '冷', '淡', '低', '沉', '怒', '哼',
    '着', '地', '的', '了', '得', '和', '与', '跟', '对', '向', '把', '被',
    '给', '让', '是', '有', '见', '看', '想', '但', '而', '并', '且',
  ];

  static final List<String> _leadingStopTokensByLength =
      List<String>.of(_leadingStopTokens)
        ..sort((a, b) => b.length.compareTo(a.length));

  static const String _trailingSkipChars =
      '着地得了的又也便就才都在还只正再已刚却竟连忙急忽突猛微轻缓冷淡低沉怒哼'
      '大小声笑慢细重深高响脆尖沙哑苦说问答喊叫吼道应回知';

  /// 常见副词/情态短语：优先整词去掉，避免把「突然」「厉声」的残字并进名字。
  static const List<String> _trailingAdverbTokens = <String>[
    '突然', '忽然', '猛然', '顿时', '立刻', '连忙', '急忙', '赶紧', '赶忙',
    '随即', '瞬间', '当即', '厉声', '柔声', '颤声', '失声', '怒声', '大声',
    '小声', '高声', '低声', '轻声', '沉声', '冷声', '冷冷', '淡淡', '微微',
    '轻轻', '缓缓', '冷笑', '苦笑', '微笑', '大笑', '狂笑', '轻笑', '嗤笑',
  ];

  static final List<String> _trailingAdverbTokensByLength =
      List<String>.of(_trailingAdverbTokens)
        ..sort((a, b) => b.length.compareTo(a.length));

  /// 不得出现在候选名任意位置的虚词/结构助词/指示代词（精确性优先）。
  static const String _forbiddenNameChars =
      '的地得之其所以于与和及或了着过吗呢吧啊呀嘛哦么把被让给向往从在是有个些'
      '这那哪谁们';

  /// 历史误抽角色的印记字：结构助词。
  static const String _misExtractMarkerChars = '的地之';

  static const Set<String> _nameStopWords = <String>{
    '他', '她', '它', '我', '你', '我们', '你们', '他们', '她们', '它们',
    '咱们', '大家', '众人', '有人', '那人', '此人', '对方', '别人', '旁人',
    '自己', '谁', '什么', '这时', '此时', '那时', '同时', '随即', '然后',
    '于是', '接着', '忽然', '突然', '猛然', '连忙', '急忙', '赶紧', '不禁',
    '低声', '轻声', '沉声', '冷声', '怒声', '大声', '小声', '厉声', '柔声',
    '颤声', '失声', '冷笑', '苦笑', '微笑', '狂笑', '大笑', '轻笑', '嗤笑',
    '知道', '难道', '味道', '街道', '道理', '报道', '频道', '通道', '轨道',
    '霸道', '力道', '厚道', '听说', '小说', '说明', '据说', '虽说', '说服',
    '说话', '声音', '笑声', '响声', '回答', '反问', '惊呼', '开口',
    '两人', '二人', '三人', '四人', '几人', '一人', '个人', '人群', '各位',
    '诸位', '某人',
    '这个', '那个', '怎么', '怎样', '为什么', '这么', '那么', '这样',
    '那样', '这里', '那里', '哪里', '脖子', '眼睛',
  };

  static const String _connectorChars = '和与跟对向及同把被给让冲朝替';

  static const String _preBoundaryChars =
      '他她它我你您们这那其该某各每谁啥又也便就才都还在只正再已刚先却竟连忙'
      '急忽突猛微轻缓冷淡低沉怒哼大小声笑慢细重深高响脆尖沙哑苦'
      '是的有见听看想但然而并且或如若因于之所个位'
      '名来去时后前里外上下中说道问答喊叫吼不没很更最太真倒岂可会要将敢愿知';

  static const String _adverbGapChars =
      '冷淡淡微轻缓低沉怒大小声笑忙急连赶颤失厉柔忽突猛又也便就才都还只正再'
      '先已刚却竟慢细重深高响脆尖沙哑苦哼着地得的了继续'
      '立即顿刻随间上马当是然先时后赶';

  static const String _openingQuoteChars = '「“『"\'';
  static const String _closingQuoteChars = '」”』"\'';
  static const String _skippablePunctChars = '，,。、；;：:！!？?…—－-~～·';

  static const List<String> _elderTerms = <String>[
    '老者', '老人', '长老', '师父', '师傅', '师尊', '爷爷', '奶奶', '外婆',
    '外公', '老头子', '老太太', '前辈', '掌门', '阿婆', '大爷', '老翁',
    '老太婆', '老大爷', '老爷子', '婆婆', '姥姥',
  ];

  static const List<String> _childTerms = <String>[
    '小孩', '孩子', '童子', '孩童', '娃娃', '幼童', '稚童', '小童', '小儿',
  ];

  static const List<String> _femaleTerms = <String>[
    '姑娘', '小姐', '夫人', '太太', '姐姐', '妹妹', '阿姨', '娘亲', '师姐',
    '师妹', '嫂', '娘',
  ];

  static const List<String> _maleTerms = <String>[
    '公子', '少爷', '大哥', '兄弟', '叔叔', '伯伯', '师兄', '师弟', '先生',
    '少年', '小哥', '兄台', '大叔', '大伯', '汉子', '男子',
  ];

  static bool _isSentenceEnd(String ch) => '。！？；…!?'.contains(ch);

  static bool _isSkippablePunct(String ch) => _skippablePunctChars.contains(ch);

  static bool _isWhitespace(String ch) =>
      ch == ' ' || ch == '\u3000' || ch == '\t' || ch == '\n' || ch == '\r';

  static bool _isHanChar(String ch) {
    if (ch.isEmpty) return false;
    final code = ch.codeUnitAt(0);
    return (code >= 0x4E00 && code <= 0x9FFF) ||
        (code >= 0x3400 && code <= 0x4DBF) ||
        (code >= 0xF900 && code <= 0xFAFF);
  }
}

class _NameMatch {
  const _NameMatch(this.name, this.start);

  final String name;
  final int start;
}

class _Candidate {
  _Candidate(this.name, this.firstIndex);

  final String name;
  final int firstIndex;
  int count = 0;
  bool explicitPosition = false;
  final Set<int> positions = <int>{};
}

class _RosterEntry {
  const _RosterEntry(this.name, this.characterId);

  final String name;
  final String characterId;
}

class _Occurrence {
  const _Occurrence(this.entry, this.start, this.end);

  final _RosterEntry entry;
  final int start;
  final int end;
}

class _Hit {
  const _Hit(this.characterId, this.distance, this.isPost, this.nameStart);

  final String characterId;
  final int distance;
  final bool isPost;
  final int nameStart;
}

class _Attribution {
  const _Attribution(this.speakerId, this.confidence);

  final String? speakerId;
  final double confidence;
}

class _Heuristic {
  const _Heuristic(this.kind, this.gender);

  final VoiceKind kind;
  final CastGender gender;
}
