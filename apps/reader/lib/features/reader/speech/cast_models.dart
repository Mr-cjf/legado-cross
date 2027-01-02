/// 多角色朗读的纯数据层：音色池、角色档案、朗读分段、归属覆盖与角色文档。
///
/// 本文件不依赖 Flutter 与 IO；所有 JSON 解析对损坏/类型不符的数据保持容错，不抛异常。
library;

/// 音色种类：旁白与四类角色声线。
enum VoiceKind { narrator, maleAdult, femaleAdult, child, elder }

/// 角色性别（用于展示与手动编辑，不直接决定音色）。
enum CastGender { male, female, unknown }

/// 一套可选音色的描述。
class VoiceProfile {
  const VoiceProfile({
    required this.id,
    required this.label,
    required this.pitch,
    required this.rateMul,
  });

  /// 音色标识；默认池中与 [VoiceKind] 的名称一致。
  final String id;

  /// 展示名称（旁白 / 男声 / 女声 / 童声 / 年长）。
  final String label;

  /// 音高倍率（TTS pitch）。
  final double pitch;

  /// 语速倍率（TTS rate 的乘数）。
  final double rateMul;

  @override
  bool operator ==(Object other) {
    return other is VoiceProfile &&
        other.id == id &&
        other.label == label &&
        other.pitch == pitch &&
        other.rateMul == rateMul;
  }

  @override
  int get hashCode => Object.hash(id, label, pitch, rateMul);

  @override
  String toString() =>
      'VoiceProfile($id, $label, pitch=$pitch, rateMul=$rateMul)';
}

/// 默认音色池；第一项为旁白，也是未知 id 的回退项。
const List<VoiceProfile> kDefaultVoices = <VoiceProfile>[
  VoiceProfile(id: 'narrator', label: '旁白', pitch: 1.0, rateMul: 1.0),
  VoiceProfile(id: 'maleAdult', label: '男声', pitch: 0.88, rateMul: 1.0),
  VoiceProfile(id: 'femaleAdult', label: '女声', pitch: 1.12, rateMul: 1.0),
  VoiceProfile(id: 'child', label: '童声', pitch: 1.30, rateMul: 1.05),
  VoiceProfile(id: 'elder', label: '年长', pitch: 0.78, rateMul: 0.92),
];

/// 按 id 查默认音色；`edge:` / `openai:` 前缀的在线音色 id 原样保留并给出展示名；
/// 未知的无前缀 id 回退旁白。
VoiceProfile voiceById(String id) {
  for (final voice in kDefaultVoices) {
    if (voice.id == id) return voice;
  }
  if (id.startsWith('edge:')) {
    final name = id.substring(5);
    return VoiceProfile(
      id: id,
      label: name.isEmpty ? '在线音色' : name,
      pitch: 1.0,
      rateMul: 1.0,
    );
  }
  if (id.startsWith('openai:')) {
    final name = id.substring(7);
    return VoiceProfile(
      id: id,
      label: name.isEmpty ? '在线音色' : name,
      pitch: 1.0,
      rateMul: 1.0,
    );
  }
  return kDefaultVoices.first;
}

/// 按音色种类取默认音色。
VoiceProfile defaultVoiceFor(VoiceKind kind) => voiceById(kind.name);

/// 名字两端需要剔除的空白与标点。
const String _nameTrimChars =
    ' \t\r\n\u3000「」『』“”"\'，。！？；：、,.!?;:()（）【】[]《》<>—…-';

/// 把原始名字规范成角色键：去两端空白/标点，去内部空白。
String normalizeCastName(String raw) {
  var text = raw.trim();
  var start = 0;
  var end = text.length;
  while (start < end && _nameTrimChars.contains(text[start])) {
    start++;
  }
  while (end > start && _nameTrimChars.contains(text[end - 1])) {
    end--;
  }
  text = text.substring(start, end);
  if (text.isEmpty) return '';
  return text.replaceAll(RegExp(r'\s+'), '');
}

/// 角色 id 规则：`char:<规范名>`。
String castIdForName(String name) => 'char:${normalizeCastName(name)}';

/// 音色种类字符串解析；未知/非法值回退 [VoiceKind.maleAdult]。
VoiceKind voiceKindFromName(
  Object? raw, {
  VoiceKind fallback = VoiceKind.maleAdult,
}) {
  if (raw is String) {
    for (final kind in VoiceKind.values) {
      if (kind.name == raw) return kind;
    }
  }
  return fallback;
}

/// 性别字符串解析；未知/非法值回退 [CastGender.unknown]。
CastGender castGenderFromName(Object? raw) {
  if (raw is String) {
    for (final gender in CastGender.values) {
      if (gender.name == raw) return gender;
    }
  }
  return CastGender.unknown;
}

/// 角色档案：一位说话人及其别名、性别、默认声线种类与手动指定音色。
///
/// [id] 规则为 `char:<规范名>`（用 [castIdForName] 生成）；旁白不存为角色。
class CharacterProfile {
  const CharacterProfile({
    required this.id,
    required this.name,
    this.aliases = const <String>[],
    this.gender = CastGender.unknown,
    this.kind = VoiceKind.maleAdult,
    this.voiceId,
  });

  final String id;
  final String name;
  final List<String> aliases;
  final CastGender gender;
  final VoiceKind kind;

  /// 手动指定的音色 id；为空时按 [kind] 取默认音色。
  final String? voiceId;

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'name': name,
      'aliases': List<String>.of(aliases),
      'kind': kind.name,
      'gender': gender.name,
      'voiceId': voiceId,
    };
  }

  /// 容错解析：非 Map 返回空档案；缺失或非法字段回退默认值。
  factory CharacterProfile.fromJson(Object? raw) {
    if (raw is! Map) {
      return const CharacterProfile(id: '', name: '');
    }
    final rawId = raw['id'];
    final rawName = raw['name'];
    var id = rawId is String ? rawId.trim() : '';
    var name = rawName is String ? normalizeCastName(rawName) : '';
    if (name.isEmpty && id.startsWith('char:')) {
      name = normalizeCastName(id.substring(5));
    }
    if (id.isEmpty && name.isNotEmpty) {
      id = castIdForName(name);
    }
    if (id.isEmpty || name.isEmpty) {
      return const CharacterProfile(id: '', name: '');
    }
    final aliases = <String>[];
    final rawAliases = raw['aliases'];
    if (rawAliases is List) {
      for (final entry in rawAliases) {
        if (entry is! String) continue;
        final alias = normalizeCastName(entry);
        if (alias.isEmpty || alias == name || aliases.contains(alias)) continue;
        aliases.add(alias);
      }
    }
    final rawVoice = raw['voiceId'];
    final voiceId =
        rawVoice is String && rawVoice.trim().isNotEmpty
            ? rawVoice.trim()
            : null;
    return CharacterProfile(
      id: id,
      name: name,
      aliases: List<String>.unmodifiable(aliases),
      gender: castGenderFromName(raw['gender']),
      kind: voiceKindFromName(raw['kind']),
      voiceId: voiceId,
    );
  }

  /// 生成修改后的副本；清空音色用 `clearVoiceId: true`。
  CharacterProfile copyWith({
    String? name,
    List<String>? aliases,
    CastGender? gender,
    VoiceKind? kind,
    String? voiceId,
    bool clearVoiceId = false,
  }) {
    final String? nextVoiceId;
    if (clearVoiceId) {
      nextVoiceId = null;
    } else if (voiceId != null) {
      final trimmed = voiceId.trim();
      nextVoiceId = trimmed.isEmpty ? null : trimmed;
    } else {
      nextVoiceId = this.voiceId;
    }
    return CharacterProfile(
      id: id,
      name: name ?? this.name,
      aliases: aliases ?? this.aliases,
      gender: gender ?? this.gender,
      kind: kind ?? this.kind,
      voiceId: nextVoiceId,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is CharacterProfile &&
        other.id == id &&
        other.name == name &&
        _listEquals(other.aliases, aliases) &&
        other.gender == gender &&
        other.kind == kind &&
        other.voiceId == voiceId;
  }

  @override
  int get hashCode => Object.hash(
    id,
    name,
    Object.hashAll(aliases),
    gender,
    kind,
    voiceId,
  );

  @override
  String toString() =>
      'CharacterProfile($id, $name, kind=${kind.name}, gender=${gender.name}, voiceId=$voiceId)';
}

/// 一段待朗读的文本切片。
///
/// [start] / [end] 为章节 normalizedContent 的 UTF-16 偏移，区间 [start, end)。
class SpeechSegment {
  const SpeechSegment({
    required this.index,
    required this.start,
    required this.end,
    required this.text,
    required this.isDialogue,
    this.speakerId,
    this.confidence = 0,
  });

  final int index;
  final int start;
  final int end;
  final String text;
  final bool isDialogue;

  /// 归属角色 id；null 表示旁白或未确定（见 [confidence] 与 [isDialogue]）。
  final String? speakerId;

  /// 归属置信度：0 未分析（旁白）/ 0.3 未确定 / ≥0.8 命中 / 1.0 人工覆盖。
  final double confidence;

  int get length => end - start;

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'index': index,
      'start': start,
      'end': end,
      'text': text,
      'isDialogue': isDialogue,
      'speakerId': speakerId,
      'confidence': confidence,
    };
  }

  /// 容错解析：非 Map 返回空段；缺失或非法字段回退默认值。
  factory SpeechSegment.fromJson(Object? raw) {
    if (raw is! Map) {
      return const SpeechSegment(
        index: 0,
        start: 0,
        end: 0,
        text: '',
        isDialogue: false,
      );
    }
    final rawSpeaker = raw['speakerId'];
    final rawDialogue = raw['isDialogue'];
    return SpeechSegment(
      index: _jsonInt(raw['index']),
      start: _jsonInt(raw['start']),
      end: _jsonInt(raw['end']),
      text: raw['text'] is String ? raw['text'] as String : '',
      isDialogue: rawDialogue is bool ? rawDialogue : false,
      speakerId:
          rawSpeaker is String && rawSpeaker.trim().isNotEmpty
              ? rawSpeaker
              : null,
      confidence: _jsonDouble(raw['confidence']),
    );
  }

  SpeechSegment copyWith({
    int? index,
    int? start,
    int? end,
    String? text,
    bool? isDialogue,
    String? speakerId,
    bool clearSpeakerId = false,
    double? confidence,
  }) {
    return SpeechSegment(
      index: index ?? this.index,
      start: start ?? this.start,
      end: end ?? this.end,
      text: text ?? this.text,
      isDialogue: isDialogue ?? this.isDialogue,
      speakerId: clearSpeakerId ? null : (speakerId ?? this.speakerId),
      confidence: confidence ?? this.confidence,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is SpeechSegment &&
        other.index == index &&
        other.start == start &&
        other.end == end &&
        other.text == text &&
        other.isDialogue == isDialogue &&
        other.speakerId == speakerId &&
        other.confidence == confidence;
  }

  @override
  int get hashCode =>
      Object.hash(index, start, end, text, isDialogue, speakerId, confidence);

  @override
  String toString() =>
      'SpeechSegment($index, [$start,$end), dialogue=$isDialogue, speaker=$speakerId, confidence=$confidence, "$text")';
}

/// 人工归属覆盖：把某章某段强制归属到 [speakerId]。
///
/// [speakerId] 为 null 表示强制旁白；[hash] 为段文本的 [fnv1a32OfRange]，
/// 正文变化后 hash 不匹配即忽略该覆盖。
class CastOverride {
  const CastOverride({
    required this.chapterIndex,
    required this.start,
    required this.end,
    required this.hash,
    this.speakerId,
  });

  final int chapterIndex;
  final int start;
  final int end;
  final int hash;
  final String? speakerId;

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'ci': chapterIndex,
      'start': start,
      'end': end,
      'hash': hash,
      'speakerId': speakerId,
    };
  }

  /// 容错解析：非 Map 返回全零覆盖；缺失或非法字段回退零值。
  factory CastOverride.fromJson(Object? raw) {
    if (raw is! Map) {
      return const CastOverride(chapterIndex: 0, start: 0, end: 0, hash: 0);
    }
    final rawSpeaker = raw['speakerId'];
    final ci = raw.containsKey('ci') ? raw['ci'] : raw['chapterIndex'];
    return CastOverride(
      chapterIndex: _jsonInt(ci),
      start: _jsonInt(raw['start']),
      end: _jsonInt(raw['end']),
      hash: _jsonInt(raw['hash']) & 0xFFFFFFFF,
      speakerId:
          rawSpeaker is String && rawSpeaker.trim().isNotEmpty
              ? rawSpeaker.trim()
              : null,
    );
  }

  CastOverride copyWith({
    int? chapterIndex,
    int? start,
    int? end,
    int? hash,
    String? speakerId,
    bool clearSpeakerId = false,
  }) {
    return CastOverride(
      chapterIndex: chapterIndex ?? this.chapterIndex,
      start: start ?? this.start,
      end: end ?? this.end,
      hash: hash ?? this.hash,
      speakerId: clearSpeakerId ? null : (speakerId ?? this.speakerId),
    );
  }

  @override
  bool operator ==(Object other) {
    return other is CastOverride &&
        other.chapterIndex == chapterIndex &&
        other.start == start &&
        other.end == end &&
        other.hash == hash &&
        other.speakerId == speakerId;
  }

  @override
  int get hashCode => Object.hash(chapterIndex, start, end, hash, speakerId);

  @override
  String toString() =>
      'CastOverride(ch=$chapterIndex, [$start,$end), hash=$hash, speaker=$speakerId)';
}

/// 一本书的角色文档：角色名册 + 人工覆盖。
///
/// 上限：角色 60 个、覆盖 200 条；写入（copyWith 与便捷方法）时裁剪最旧的记录，
/// 新加入的记录保留在末尾。
class CastDocument {
  const CastDocument({
    required this.bookId,
    this.characters = const <CharacterProfile>[],
    this.overrides = const <CastOverride>[],
  });

  /// 空白文档。
  factory CastDocument.empty(String bookId) => CastDocument(bookId: bookId);

  static const int maxCharacters = 60;
  static const int maxOverrides = 200;

  static const int _version = 1;

  final String bookId;
  final List<CharacterProfile> characters;
  final List<CastOverride> overrides;

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'v': _version,
      'bookId': bookId,
      'characters':
          characters.map((character) => character.toJson()).toList(
            growable: false,
          ),
      'overrides':
          overrides.map((override) => override.toJson()).toList(growable: false),
      'updatedAt': DateTime.now().millisecondsSinceEpoch,
    };
  }

  /// 容错解析：损坏/类型不符/未知枚举一律回退默认，不抛异常。
  factory CastDocument.fromJson(Object? raw) {
    if (raw is! Map) return CastDocument.empty('');
    final rawBookId = raw['bookId'];
    final bookId = rawBookId is String ? rawBookId : '';

    final characters = <CharacterProfile>[];
    final seenIds = <String>{};
    final rawCharacters = raw['characters'];
    if (rawCharacters is List) {
      for (final entry in rawCharacters) {
        if (entry is! Map) continue;
        final CharacterProfile profile;
        try {
          profile = CharacterProfile.fromJson(entry);
        } catch (_) {
          continue;
        }
        if (profile.id.isEmpty || profile.name.isEmpty) continue;
        if (!seenIds.add(profile.id)) continue;
        characters.add(profile);
      }
    }

    final overrides = <CastOverride>[];
    final rawOverrides = raw['overrides'];
    if (rawOverrides is List) {
      for (final entry in rawOverrides) {
        if (entry is! Map) continue;
        final CastOverride override;
        try {
          override = CastOverride.fromJson(entry);
        } catch (_) {
          continue;
        }
        if (override.chapterIndex < 0 || override.start < 0) continue;
        if (override.end <= override.start) continue;
        overrides.add(override);
      }
    }

    while (characters.length > maxCharacters) {
      characters.removeAt(0);
    }
    while (overrides.length > maxOverrides) {
      overrides.removeAt(0);
    }
    return CastDocument(
      bookId: bookId,
      characters: List<CharacterProfile>.unmodifiable(characters),
      overrides: List<CastOverride>.unmodifiable(overrides),
    );
  }

  /// 生成修改后的副本；写入时按上限裁剪最旧记录（列表前端）。
  CastDocument copyWith({
    String? bookId,
    List<CharacterProfile>? characters,
    List<CastOverride>? overrides,
  }) {
    final nextCharacters = List<CharacterProfile>.of(
      characters ?? this.characters,
    );
    final nextOverrides = List<CastOverride>.of(overrides ?? this.overrides);
    while (nextCharacters.length > maxCharacters) {
      nextCharacters.removeAt(0);
    }
    while (nextOverrides.length > maxOverrides) {
      nextOverrides.removeAt(0);
    }
    return CastDocument(
      bookId: bookId ?? this.bookId,
      characters: List<CharacterProfile>.unmodifiable(nextCharacters),
      overrides: List<CastOverride>.unmodifiable(nextOverrides),
    );
  }

  /// 按 id 查角色；不存在返回 null。
  CharacterProfile? characterById(String id) {
    for (final character in characters) {
      if (character.id == id) return character;
    }
    return null;
  }

  /// 角色显示名：null 或已删除的角色回退「旁白」；`char:` 前缀可还原名字。
  String speakerLabel(String? speakerId) {
    if (speakerId == null || speakerId.trim().isEmpty) return '旁白';
    final character = characterById(speakerId);
    if (character != null) return character.name;
    if (speakerId.startsWith('char:')) {
      final name = normalizeCastName(speakerId.substring(5));
      if (name.isNotEmpty) return name;
    }
    return '旁白';
  }

  /// 新增或按 id 替换角色；新增时若超过上限则裁剪最旧角色。
  CastDocument upsertCharacter(CharacterProfile profile) {
    var name = normalizeCastName(profile.name);
    var id = profile.id.trim();
    if (name.isEmpty && id.startsWith('char:')) {
      name = normalizeCastName(id.substring(5));
    }
    if (id.isEmpty && name.isNotEmpty) id = castIdForName(name);
    if (id.isEmpty || name.isEmpty) return this;
    final rawVoice = profile.voiceId?.trim();
    final voiceId = (rawVoice == null || rawVoice.isEmpty) ? null : rawVoice;
    final normalized = CharacterProfile(
      id: id,
      name: name,
      aliases: _normalizeAliases(profile.aliases, name: name),
      gender: profile.gender,
      kind: profile.kind,
      voiceId: voiceId,
    );
    final index = characters.indexWhere((c) => c.id == normalized.id);
    if (index >= 0) {
      final next = List<CharacterProfile>.of(characters);
      next[index] = normalized;
      return copyWith(characters: next);
    }
    return copyWith(
      characters: <CharacterProfile>[...characters, normalized],
    );
  }

  /// 按 id 修改角色字段；不存在时原样返回。
  ///
  /// 清空音色传 `clearVoiceId: true`；`voiceId` 传空字符串也视为清空。
  CastDocument updateCharacter(
    String id, {
    String? name,
    List<String>? aliases,
    CastGender? gender,
    VoiceKind? kind,
    String? voiceId,
    bool clearVoiceId = false,
  }) {
    final index = characters.indexWhere((c) => c.id == id);
    if (index < 0) return this;
    final current = characters[index];
    final normalizedName = name == null ? current.name : normalizeCastName(name);
    final resolvedName = normalizedName.isEmpty ? current.name : normalizedName;
    final resolvedAliases =
        aliases == null
            ? current.aliases
            : _normalizeAliases(aliases, name: resolvedName);
    final updated = current.copyWith(
      name: resolvedName,
      aliases: resolvedAliases,
      gender: gender,
      kind: kind,
      voiceId: voiceId,
      clearVoiceId: clearVoiceId,
    );
    final next = List<CharacterProfile>.of(characters);
    next[index] = updated;
    return copyWith(characters: next);
  }

  /// 写入一条覆盖：同 chapterIndex + start + end 的旧记录会被替换。
  CastDocument setOverride(CastOverride override) {
    final next = List<CastOverride>.of(overrides)
      ..removeWhere(
        (item) =>
            item.chapterIndex == override.chapterIndex &&
            item.start == override.start &&
            item.end == override.end,
      )
      ..add(override);
    return copyWith(overrides: next);
  }

  /// 删除指定章节与区间上的覆盖；不存在时原样返回。
  CastDocument removeOverride({
    required int chapterIndex,
    required int start,
    required int end,
  }) {
    final next =
        overrides
            .where(
              (item) =>
                  !(item.chapterIndex == chapterIndex &&
                      item.start == start &&
                      item.end == end),
            )
            .toList();
    if (next.length == overrides.length) return this;
    return copyWith(overrides: next);
  }

  @override
  bool operator ==(Object other) {
    return other is CastDocument &&
        other.bookId == bookId &&
        _listEquals(other.characters, characters) &&
        _listEquals(other.overrides, overrides);
  }

  @override
  int get hashCode =>
      Object.hash(bookId, Object.hashAll(characters), Object.hashAll(overrides));

  @override
  String toString() =>
      'CastDocument($bookId, characters=${characters.length}, overrides=${overrides.length})';
}

/// 计算 [content] 在 UTF-16 区间 [start, end) 上的 FNV-1a 32 位哈希（无符号）。
///
/// 越界区间会收敛到合法范围；空区间返回偏移基准值 0x811C9DC5。
int fnv1a32OfRange(String content, int start, int end) {
  final from = start < 0 ? 0 : (start > content.length ? content.length : start);
  final to = end < from ? from : (end > content.length ? content.length : end);
  var hash = 0x811C9DC5;
  for (var i = from; i < to; i++) {
    hash ^= content.codeUnitAt(i) & 0xFFFF;
    hash = (hash * 0x01000193) & 0xFFFFFFFF;
  }
  return hash;
}

List<String> _normalizeAliases(Iterable<String> raw, {String? name}) {
  final out = <String>[];
  for (final item in raw) {
    final alias = normalizeCastName(item);
    if (alias.isEmpty || alias == name || out.contains(alias)) continue;
    out.add(alias);
  }
  return List<String>.unmodifiable(out);
}

bool _listEquals<T>(List<T> a, List<T> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

int _jsonInt(Object? value, {int fallback = 0}) {
  if (value is int) return value;
  if (value is num) {
    if (!value.isFinite) return fallback;
    try {
      return value.round();
    } on Object {
      return fallback;
    }
  }
  if (value is String) return int.tryParse(value.trim()) ?? fallback;
  return fallback;
}

double _jsonDouble(Object? value, {double fallback = 0}) {
  if (value is double) return value.isFinite ? value : fallback;
  if (value is num) return value.isFinite ? value.toDouble() : fallback;
  if (value is String) return double.tryParse(value.trim()) ?? fallback;
  return fallback;
}
