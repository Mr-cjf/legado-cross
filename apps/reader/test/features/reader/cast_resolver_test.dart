import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/speech/cast_models.dart';
import 'package:legado_cross/features/reader/speech/cast_resolver.dart';

void main() {
  const resolver = CastResolver();

  group('公开 API 与音色', () {
    test('kDefaultVoices 与各音色的默认参数', () {
      expect(
        kDefaultVoices.map((v) => v.id).toList(),
        <String>['narrator', 'maleAdult', 'femaleAdult', 'child', 'elder'],
      );
      expect(
        voiceById('narrator'),
        const VoiceProfile(
          id: 'narrator',
          label: '旁白',
          pitch: 1.0,
          rateMul: 1.0,
        ),
      );
      expect(
        voiceById('maleAdult'),
        const VoiceProfile(
          id: 'maleAdult',
          label: '男声',
          pitch: 0.88,
          rateMul: 1.0,
        ),
      );
      expect(
        voiceById('femaleAdult'),
        const VoiceProfile(
          id: 'femaleAdult',
          label: '女声',
          pitch: 1.12,
          rateMul: 1.0,
        ),
      );
      expect(
        voiceById('child'),
        const VoiceProfile(
          id: 'child',
          label: '童声',
          pitch: 1.30,
          rateMul: 1.05,
        ),
      );
      expect(
        voiceById('elder'),
        const VoiceProfile(
          id: 'elder',
          label: '年长',
          pitch: 0.78,
          rateMul: 0.92,
        ),
      );
    });

    test('voiceById 未知回退旁白；defaultVoiceFor 按 kind 取默认', () {
      expect(voiceById('no-such-voice').id, 'narrator');
      expect(voiceById('').id, 'narrator');
      for (final kind in VoiceKind.values) {
        expect(defaultVoiceFor(kind).id, kind.name);
      }
    });

    test('analyze 返回分段与角色文档，且不修改传入的 cast', () {
      final base = CastDocument.empty('book-1');
      final analysis = resolver.analyze(
        content: '张三说道：“你好。”',
        chapterIndex: 0,
        cast: base,
      );
      expect(analysis, isA<CastAnalysis>());
      expect(analysis.segments, isNotEmpty);
      expect(analysis.cast, isA<CastDocument>());
      expect(analysis.cast.bookId, 'book-1');
      expect(base.characters, isEmpty);
      expect(analysis.cast.characterById('char:张三'), isNotNull);
    });

    test('resolveVoice：旁白/未知回退 narrator，按 kind 或手动 voiceId', () {
      final cast = CastDocument.empty('b')
          .upsertCharacter(
            const CharacterProfile(
              id: 'char:张三',
              name: '张三',
              kind: VoiceKind.maleAdult,
            ),
          )
          .upsertCharacter(
            const CharacterProfile(
              id: 'char:李四',
              name: '李四',
              kind: VoiceKind.child,
              voiceId: 'elder',
            ),
          )
          .upsertCharacter(
            const CharacterProfile(
              id: 'char:王五',
              name: '王五',
              kind: VoiceKind.femaleAdult,
              voiceId: 'does-not-exist',
            ),
          );

      expect(resolver.resolveVoice(cast, null), voiceById('narrator'));
      expect(resolver.resolveVoice(cast, ''), voiceById('narrator'));
      expect(resolver.resolveVoice(cast, 'char:不存在'), voiceById('narrator'));
      expect(resolver.resolveVoice(cast, 'char:张三'), voiceById('maleAdult'));
      expect(resolver.resolveVoice(cast, 'char:李四'), voiceById('elder'));
      expect(resolver.resolveVoice(cast, 'char:王五'), voiceById('narrator'));
      expect(
        resolver.resolveVoice(cast, 'femaleAdult'),
        voiceById('femaleAdult'),
      );
    });
  });

  group('对白归属', () {
    test('前置归属：名 + 说话动词 + 冒号 + 对白', () {
      const content = '张三说道：“今天天气不错。”';
      final analysis = resolver.analyze(
        content: content,
        chapterIndex: 0,
        cast: CastDocument.empty('b'),
      );
      final dialogues = analysis.segments.where((s) => s.isDialogue).toList();
      expect(dialogues, hasLength(1));
      expect(dialogues.single.text, '“今天天气不错。”');
      expect(dialogues.single.speakerId, 'char:张三');
      expect(dialogues.single.confidence, greaterThanOrEqualTo(0.8));
      final narration = analysis.segments
          .where((s) => !s.isDialogue)
          .toList();
      expect(narration.map((s) => s.text).toList(), <String>['张三说道：']);
      expect(narration.single.speakerId, isNull);
      expect(narration.single.confidence, 0);
      expect(analysis.cast.characterById('char:张三')?.name, '张三');
    });

    test('后置归属：对白后紧跟 名 + 说话动词', () {
      const content = '“今天天气不错。”张三说道。';
      final analysis = resolver.analyze(
        content: content,
        chapterIndex: 0,
        cast: CastDocument.empty('b'),
      );
      final dialogue = analysis.segments.where((s) => s.isDialogue).single;
      expect(dialogue.text, '“今天天气不错。”');
      expect(dialogue.speakerId, 'char:张三');
      expect(dialogue.confidence, greaterThanOrEqualTo(0.8));
    });

    test('同一行两段对白分别归属各自说话人', () {
      const content = '张三说道：“你好。”李四问道：“再见。”';
      final analysis = resolver.analyze(
        content: content,
        chapterIndex: 0,
        cast: CastDocument.empty('b'),
      );
      expect(analysis.segments.map((s) => s.text).toList(), <String>[
        '张三说道：',
        '“你好。”',
        '李四问道：',
        '“再见。”',
      ]);
      expect(analysis.segments[1].speakerId, 'char:张三');
      expect(analysis.segments[3].speakerId, 'char:李四');
      expect(analysis.segments[0].isDialogue, isFalse);
      expect(analysis.segments[2].isDialogue, isFalse);
      expect(
        analysis.cast.characterById('char:张三')?.kind,
        VoiceKind.maleAdult,
      );
      expect(
        analysis.cast.characterById('char:李四')?.kind,
        VoiceKind.maleAdult,
      );
    });

    test('无归属对白回退：speakerId=null、confidence=0.3、isDialogue 仍为 true', () {
      final analysis = resolver.analyze(
        content: '“谁在那边？”',
        chapterIndex: 0,
        cast: CastDocument.empty('b'),
      );
      expect(analysis.segments, hasLength(1));
      final seg = analysis.segments.single;
      expect(seg.isDialogue, isTrue);
      expect(seg.speakerId, isNull);
      expect(seg.confidence, 0.3);
      expect(analysis.cast.characters, isEmpty);
    });

    test('引号内「X说：…」归属 X', () {
      final analysis = resolver.analyze(
        content: '“张三说：今天不来了。”',
        chapterIndex: 0,
        cast: CastDocument.empty('b'),
      );
      final dialogue = analysis.segments.where((s) => s.isDialogue).single;
      expect(dialogue.text, '“张三说：今天不来了。”');
      expect(dialogue.speakerId, 'char:张三');
      expect(dialogue.confidence, greaterThanOrEqualTo(0.8));
    });

    test('别名命中同一角色，且不会重复入册', () {
      final base = CastDocument.empty('b').upsertCharacter(
        const CharacterProfile(
          id: 'char:张三',
          name: '张三',
          aliases: <String>['三哥'],
        ),
      );
      final analysis = resolver.analyze(
        content: '“走。”三哥说道。',
        chapterIndex: 0,
        cast: base,
      );
      final dialogue = analysis.segments.where((s) => s.isDialogue).single;
      expect(dialogue.speakerId, 'char:张三');
      expect(analysis.cast.characters.map((c) => c.id).toList(), <String>[
        'char:张三',
      ]);
      expect(analysis.cast.characters.single.aliases, <String>['三哥']);
    });
  });

  group('最长匹配：张三 ≠ 张三丰', () {
    final base = CastDocument.empty('b')
        .upsertCharacter(const CharacterProfile(id: 'char:张三', name: '张三'))
        .upsertCharacter(const CharacterProfile(id: 'char:张三丰', name: '张三丰'));

    test('“张三丰说道” 归属张三丰而非张三', () {
      final analysis = resolver.analyze(
        content: '“走吧。”张三丰说道。',
        chapterIndex: 0,
        cast: base,
      );
      final dialogue = analysis.segments.where((s) => s.isDialogue).single;
      expect(dialogue.speakerId, 'char:张三丰');
      expect(dialogue.confidence, greaterThanOrEqualTo(0.8));
    });

    test('“张三说道” 归属张三', () {
      final analysis = resolver.analyze(
        content: '“走吧。”张三说道。',
        chapterIndex: 0,
        cast: base,
      );
      final dialogue = analysis.segments.where((s) => s.isDialogue).single;
      expect(dialogue.speakerId, 'char:张三');
    });

    test('名册只有张三时，新出现的张三丰仍按最长名入册并归属', () {
      final analysis = resolver.analyze(
        content: '“走吧。”张三丰说道。',
        chapterIndex: 0,
        cast: CastDocument.empty('b').upsertCharacter(
          const CharacterProfile(id: 'char:张三', name: '张三'),
        ),
      );
      final dialogue = analysis.segments.where((s) => s.isDialogue).single;
      expect(dialogue.speakerId, 'char:张三丰');
      expect(analysis.cast.characterById('char:张三丰'), isNotNull);
      expect(analysis.cast.characterById('char:张三'), isNotNull);
    });
  });

  group('角色名册抽取', () {
    test('单次非明确出现不入册', () {
      final analysis = resolver.analyze(
        content: '张三说完便走了。',
        chapterIndex: 0,
        cast: CastDocument.empty('b'),
      );
      expect(analysis.cast.characters, isEmpty);
    });

    test('同章 ≥2 次入册', () {
      final analysis = resolver.analyze(
        content: '张三说完便走了。张三问道原因。',
        chapterIndex: 0,
        cast: CastDocument.empty('b'),
      );
      final zhang = analysis.cast.characterById('char:张三');
      expect(zhang, isNotNull);
      expect(zhang!.name, '张三');
      expect(zhang.kind, VoiceKind.maleAdult);
      expect(zhang.gender, CastGender.unknown);
      expect(analysis.cast.characters, hasLength(1));
    });

    test('明确「X说：」位置单次即可入册', () {
      final analysis = resolver.analyze(
        content: '张三说：“好。”',
        chapterIndex: 0,
        cast: CastDocument.empty('b'),
      );
      expect(analysis.cast.characterById('char:张三'), isNotNull);
      final dialogue = analysis.segments.where((s) => s.isDialogue).single;
      expect(dialogue.speakerId, 'char:张三');
    });

    test('引号后紧邻「名+动词」也是明确位置，单次即可入册', () {
      final analysis = resolver.analyze(
        content: '“走！”张三喝道。',
        chapterIndex: 0,
        cast: CastDocument.empty('b'),
      );
      expect(analysis.cast.characterById('char:张三'), isNotNull);
      final dialogue = analysis.segments.where((s) => s.isDialogue).single;
      expect(dialogue.speakerId, 'char:张三');
      expect(dialogue.confidence, greaterThanOrEqualTo(0.8));
    });

    test('代词被过滤，不产生角色', () {
      final analysis = resolver.analyze(
        content: '他说道：“好。”他们说道：“嗯。”',
        chapterIndex: 0,
        cast: CastDocument.empty('b'),
      );
      expect(analysis.cast.characters, isEmpty);
      final dialogues = analysis.segments.where((s) => s.isDialogue).toList();
      expect(dialogues, hasLength(2));
      for (final dialogue in dialogues) {
        expect(dialogue.speakerId, isNull);
        expect(dialogue.confidence, 0.3);
      }
    });

    test('已有角色不被重复新增，别名也不另立角色', () {
      final base = CastDocument.empty('b').upsertCharacter(
        const CharacterProfile(
          id: 'char:张三',
          name: '张三',
          aliases: <String>['三哥'],
        ),
      );
      final analysis = resolver.analyze(
        content: '张三说道：“一。”三哥笑道：“二。”',
        chapterIndex: 0,
        cast: base,
      );
      expect(analysis.cast.characters, hasLength(1));
      expect(analysis.cast.characters.single.id, 'char:张三');
      final dialogues = analysis.segments.where((s) => s.isDialogue).toList();
      expect(dialogues, hasLength(2));
      expect(dialogues.every((s) => s.speakerId == 'char:张三'), isTrue);
    });
  });

  group('类型启发', () {
    test('称呼词决定 kind/gender，年长与儿童优先', () {
      const content =
          '王姑娘说道：“你好。”刘老太太说道：“乖。”李公子说道：“嗯。”张老者笑道：“好。”小童问道：“走吗？”';
      final analysis = resolver.analyze(
        content: content,
        chapterIndex: 0,
        cast: CastDocument.empty('b'),
      );
      CharacterProfile? find(String name) =>
          analysis.cast.characterById('char:$name');
      expect(find('王姑娘')?.kind, VoiceKind.femaleAdult);
      expect(find('王姑娘')?.gender, CastGender.female);
      expect(find('刘老太太')?.kind, VoiceKind.elder);
      expect(find('刘老太太')?.gender, CastGender.unknown);
      expect(find('李公子')?.kind, VoiceKind.maleAdult);
      expect(find('李公子')?.gender, CastGender.male);
      expect(find('张老者')?.kind, VoiceKind.elder);
      expect(find('张老者')?.gender, CastGender.unknown);
      expect(find('小童')?.kind, VoiceKind.child);
      expect(find('小童')?.gender, CastGender.unknown);

      String? speaker(String text) =>
          analysis.segments.firstWhere((s) => s.text == text).speakerId;
      expect(speaker('“你好。”'), 'char:王姑娘');
      expect(speaker('“乖。”'), 'char:刘老太太');
      expect(speaker('“嗯。”'), 'char:李公子');
      expect(speaker('“好。”'), 'char:张老者');
      expect(speaker('“走吗？”'), 'char:小童');
    });

    test('中性字不误判：西门吹雪 / 李寻欢 / 徐凤年 均不是 femaleAdult', () {
      const content = '西门吹雪说道：“剑来。”李寻欢笑道：“好。”徐凤年问道：“为何？”';
      final analysis = resolver.analyze(
        content: content,
        chapterIndex: 0,
        cast: CastDocument.empty('b'),
      );
      for (final name in <String>['西门吹雪', '李寻欢', '徐凤年']) {
        final character = analysis.cast.characterById('char:$name');
        expect(character, isNotNull, reason: '$name 应入册');
        expect(
          character!.kind,
          isNot(VoiceKind.femaleAdult),
          reason: '$name 含中性字不应判为女声',
        );
        expect(character.kind, VoiceKind.maleAdult, reason: '$name 回退男声');
        expect(character.gender, CastGender.unknown, reason: '$name 性别不推断');
      }
      String? speaker(String text) =>
          analysis.segments.firstWhere((s) => s.text == text).speakerId;
      expect(speaker('“剑来。”'), 'char:西门吹雪');
      expect(speaker('“好。”'), 'char:李寻欢');
      expect(speaker('“为何？”'), 'char:徐凤年');
    });

    test('已有角色的 kind/gender/voiceId 不被覆盖', () {
      final base = CastDocument.empty('b')
          .upsertCharacter(
            const CharacterProfile(
              id: 'char:刘老太太',
              name: '刘老太太',
              kind: VoiceKind.femaleAdult,
              gender: CastGender.female,
              voiceId: 'child',
            ),
          )
          .upsertCharacter(
            const CharacterProfile(
              id: 'char:张老者',
              name: '张老者',
              kind: VoiceKind.maleAdult,
              gender: CastGender.unknown,
              voiceId: 'femaleAdult',
            ),
          );
      final analysis = resolver.analyze(
        content: '刘老太太说道：“乖。”张老者说道：“好。”',
        chapterIndex: 0,
        cast: base,
      );
      final liu = analysis.cast.characterById('char:刘老太太')!;
      expect(liu.kind, VoiceKind.femaleAdult);
      expect(liu.gender, CastGender.female);
      expect(liu.voiceId, 'child');
      final zhang = analysis.cast.characterById('char:张老者')!;
      expect(zhang.kind, VoiceKind.maleAdult);
      expect(zhang.gender, CastGender.unknown);
      expect(zhang.voiceId, 'femaleAdult');
    });

    test('默认音色：resolveVoice 按已有角色的 kind / 手动 voiceId', () {
      final cast = CastDocument.empty('b')
          .upsertCharacter(
            const CharacterProfile(
              id: 'char:童童',
              name: '童童',
              kind: VoiceKind.child,
            ),
          )
          .upsertCharacter(
            const CharacterProfile(
              id: 'char:老张',
              name: '老张',
              kind: VoiceKind.elder,
            ),
          );
      expect(resolver.resolveVoice(cast, 'char:童童'), voiceById('child'));
      expect(resolver.resolveVoice(cast, 'char:老张'), voiceById('elder'));
      expect(resolver.resolveVoice(cast, null), voiceById('narrator'));
    });
  });

  group('override 优先', () {
    const content = '张三说道：“你好。”李四问道：“再见。”';
    final base = resolver.analyze(
      content: content,
      chapterIndex: 0,
      cast: CastDocument.empty('b'),
    );
    final dialogue = base.segments[1];
    final narration = base.segments[0];
    final correctHash = fnv1a32OfRange(content, dialogue.start, dialogue.end);

    test('基准：自动归属正确', () {
      expect(base.segments, hasLength(4));
      expect(dialogue.text, '“你好。”');
      expect(dialogue.speakerId, 'char:张三');
      expect(narration.text, '张三说道：');
      expect(narration.isDialogue, isFalse);
    });

    test('章节+区间+hash 全等：speakerId 被覆盖，confidence=1.0', () {
      final cast = CastDocument.empty('b').setOverride(
        CastOverride(
          chapterIndex: 0,
          start: dialogue.start,
          end: dialogue.end,
          hash: correctHash,
          speakerId: 'char:李四',
        ),
      );
      final analysis = resolver.analyze(
        content: content,
        chapterIndex: 0,
        cast: cast,
      );
      final seg = analysis.segments[1];
      expect(seg.speakerId, 'char:李四');
      expect(seg.confidence, 1.0);
      expect(seg.isDialogue, isTrue);
      expect(seg.text, dialogue.text);
    });

    test('override 的 speakerId=null 强制旁白', () {
      final cast = CastDocument.empty('b').setOverride(
        CastOverride(
          chapterIndex: 0,
          start: dialogue.start,
          end: dialogue.end,
          hash: correctHash,
        ),
      );
      final seg = resolver
          .analyze(content: content, chapterIndex: 0, cast: cast)
          .segments[1];
      expect(seg.speakerId, isNull);
      expect(seg.confidence, 1.0);
      expect(seg.isDialogue, isTrue);
    });

    test('override 也能指定旁白段的说话人', () {
      final cast = CastDocument.empty('b').setOverride(
        CastOverride(
          chapterIndex: 0,
          start: narration.start,
          end: narration.end,
          hash: fnv1a32OfRange(content, narration.start, narration.end),
          speakerId: 'char:李四',
        ),
      );
      final seg = resolver
          .analyze(content: content, chapterIndex: 0, cast: cast)
          .segments[0];
      expect(seg.speakerId, 'char:李四');
      expect(seg.confidence, 1.0);
      expect(seg.isDialogue, isFalse);
    });

    test('hash 不匹配的 override 被忽略，回退自动归属', () {
      final cast = CastDocument.empty('b').setOverride(
        CastOverride(
          chapterIndex: 0,
          start: dialogue.start,
          end: dialogue.end,
          hash: correctHash ^ 0xFFFFFFFF,
          speakerId: 'char:李四',
        ),
      );
      final seg = resolver
          .analyze(content: content, chapterIndex: 0, cast: cast)
          .segments[1];
      expect(seg.speakerId, 'char:张三');
      expect(seg.confidence, greaterThanOrEqualTo(0.8));
      expect(seg.confidence, lessThan(1.0));
    });

    test('章节不匹配的 override 被忽略', () {
      final cast = CastDocument.empty('b').setOverride(
        CastOverride(
          chapterIndex: 7,
          start: dialogue.start,
          end: dialogue.end,
          hash: correctHash,
          speakerId: 'char:李四',
        ),
      );
      final seg = resolver
          .analyze(content: content, chapterIndex: 0, cast: cast)
          .segments[1];
      expect(seg.speakerId, 'char:张三');
    });

    test('区间不匹配的 override 不生效', () {
      final cast = CastDocument.empty('b').setOverride(
        CastOverride(
          chapterIndex: 0,
          start: dialogue.start,
          end: dialogue.end - 1,
          hash: fnv1a32OfRange(content, dialogue.start, dialogue.end - 1),
          speakerId: 'char:李四',
        ),
      );
      final seg = resolver
          .analyze(content: content, chapterIndex: 0, cast: cast)
          .segments[1];
      expect(seg.speakerId, 'char:张三');
    });
  });

  group('角色名误抽防护与归属精确性', () {
    test('复现：「黄结实的脖子说道」不抽入角色，对白回退未确定', () {
      final analysis = resolver.analyze(
        content: '「你这就不懂了。」黄结实的脖子说道。',
        chapterIndex: 0,
        cast: CastDocument.empty('b'),
      );
      expect(
        analysis.cast.characters.where((c) => c.name.contains('的')),
        isEmpty,
        reason: '不得抽入含「的」的 6 字串「黄结实的脖子」',
      );
      expect(
        analysis.cast.characters.where((c) => c.name.length > 4),
        isEmpty,
        reason: '候选名不得超过 4 个汉字',
      );
      expect(analysis.cast.characters, isEmpty);
      final dialogue = analysis.segments.where((s) => s.isDialogue).single;
      expect(dialogue.text, '「你这就不懂了。」');
      expect(dialogue.speakerId, isNull);
      expect(dialogue.confidence, 0.3);
    });

    test('同章反复出现「X的Y说道」也不入册、不归属', () {
      const content = '黄结实的脖子说道：「一。」黄结实的脖子笑道：「二。」';
      final analysis = resolver.analyze(
        content: content,
        chapterIndex: 0,
        cast: CastDocument.empty('b'),
      );
      expect(analysis.cast.characters, isEmpty);
      final dialogues = analysis.segments.where((s) => s.isDialogue).toList();
      expect(dialogues, hasLength(2));
      for (final dialogue in dialogues) {
        expect(dialogue.speakerId, isNull);
        expect(dialogue.confidence, 0.3);
      }
    });

    test('虚词短语（他的脖子 / 大大的眼睛 / 冷冷地道）不产生角色', () {
      const content = '他的脖子说道：「一。」大大的眼睛笑道：「二。」他冷冷地说道：「三。」';
      final analysis = resolver.analyze(
        content: content,
        chapterIndex: 0,
        cast: CastDocument.empty('b'),
      );
      expect(analysis.cast.characters, isEmpty);
      final dialogues = analysis.segments.where((s) => s.isDialogue).toList();
      expect(dialogues, hasLength(3));
      for (final dialogue in dialogues) {
        expect(dialogue.speakerId, isNull);
        expect(dialogue.confidence, 0.3);
      }
    });

    test('历史误抽角色（含「的」）从名册移除，归属回退旁白', () {
      final base = CastDocument.empty('b').upsertCharacter(
        const CharacterProfile(id: 'char:黄结实的脖子', name: '黄结实的脖子'),
      );
      final analysis = resolver.analyze(
        content: '「你这就不懂了。」黄结实的脖子说道。',
        chapterIndex: 0,
        cast: base,
      );
      expect(analysis.cast.characterById('char:黄结实的脖子'), isNull);
      expect(analysis.cast.characters, isEmpty);
      final dialogue = analysis.segments.where((s) => s.isDialogue).single;
      expect(dialogue.speakerId, isNull);
      expect(dialogue.confidence, 0.3);
    });

    test('「张三说道：『……』」「『……』李四笑道」仍正确归属', () {
      const content = '张三说道：『你好。』『再见。』李四笑道。';
      final analysis = resolver.analyze(
        content: content,
        chapterIndex: 0,
        cast: CastDocument.empty('b'),
      );
      expect(analysis.cast.characterById('char:张三'), isNotNull);
      expect(analysis.cast.characterById('char:李四'), isNotNull);
      final dialogues = analysis.segments.where((s) => s.isDialogue).toList();
      expect(dialogues, hasLength(2));
      expect(dialogues[0].text, '『你好。』');
      expect(dialogues[0].speakerId, 'char:张三');
      expect(dialogues[0].confidence, greaterThanOrEqualTo(0.8));
      expect(dialogues[1].text, '『再见。』');
      expect(dialogues[1].speakerId, 'char:李四');
      expect(dialogues[1].confidence, greaterThanOrEqualTo(0.8));
    });

    test('3~4 字姓名（王小明 / 欧阳修 / 司马相如）可抽并正确归属', () {
      const content = '王小明说道：“一。”欧阳修笑道：“二。”司马相如问道：“三？”';
      final analysis = resolver.analyze(
        content: content,
        chapterIndex: 0,
        cast: CastDocument.empty('b'),
      );
      for (final name in <String>['王小明', '欧阳修', '司马相如']) {
        expect(
          analysis.cast.characterById('char:$name'),
          isNotNull,
          reason: '$name 应入册',
        );
      }
      final dialogues = analysis.segments.where((s) => s.isDialogue).toList();
      expect(dialogues, hasLength(3));
      expect(dialogues[0].speakerId, 'char:王小明');
      expect(dialogues[1].speakerId, 'char:欧阳修');
      expect(dialogues[2].speakerId, 'char:司马相如');
    });

    test('副词修饰不并入名字：「张三突然说道」抽张三而非「张三突然」', () {
      final analysis = resolver.analyze(
        content: '张三突然说道：“好。”',
        chapterIndex: 0,
        cast: CastDocument.empty('b'),
      );
      expect(analysis.cast.characterById('char:张三'), isNotNull);
      expect(analysis.cast.characterById('char:张三突然'), isNull);
      final dialogue = analysis.segments.where((s) => s.isDialogue).single;
      expect(dialogue.speakerId, 'char:张三');
      expect(dialogue.confidence, greaterThanOrEqualTo(0.8));
    });

    test('「对张三说道」的听者不是说话人：不抽张三、对白回退未确定', () {
      final analysis = resolver.analyze(
        content: '“好。”他对张三说道。',
        chapterIndex: 0,
        cast: CastDocument.empty('b'),
      );
      expect(analysis.cast.characterById('char:张三'), isNull);
      final dialogue = analysis.segments.where((s) => s.isDialogue).single;
      expect(dialogue.speakerId, isNull);
      expect(dialogue.confidence, 0.3);
    });
  });
}
