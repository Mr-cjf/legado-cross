import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/features/reader/speech/cast_models.dart';
import 'package:legado_cross/features/reader/speech/cast_store.dart';

class _ThrowingStorage implements ReaderStorage {
  @override
  Future<String?> readString(String key) async => throw StateError('read boom');

  @override
  Future<void> writeString(String key, String value) async =>
      throw StateError('write boom');

  @override
  Future<void> remove(String key) async {}
}

void main() {
  group('CastStore 键与往返', () {
    test('keyPrefix 与 keyFor', () {
      final store = CastStore(InMemoryReaderStorage());
      expect(CastStore.keyPrefix, 'reader.cast.v1.');
      expect(store.keyFor('book-1'), 'reader.cast.v1.book-1');
      expect(store.keyFor(''), 'reader.cast.v1.');
    });

    test('save 写入 v1 JSON 形状，load 往返相等', () async {
      final storage = InMemoryReaderStorage();
      final store = CastStore(storage);
      final doc = CastDocument.empty('book-1')
          .upsertCharacter(
            const CharacterProfile(
              id: 'char:张三',
              name: '张三',
              aliases: <String>['三哥'],
              gender: CastGender.male,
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
          .setOverride(
            const CastOverride(
              chapterIndex: 3,
              start: 10,
              end: 20,
              hash: 12345,
              speakerId: 'char:张三',
            ),
          );

      await store.save(doc);

      expect(storage.snapshot.keys, <String>['reader.cast.v1.book-1']);
      final raw =
          jsonDecode(storage.snapshot['reader.cast.v1.book-1']!)
              as Map<String, dynamic>;
      expect(raw.keys.toSet(), <String>{
        'v',
        'bookId',
        'characters',
        'overrides',
        'updatedAt',
      });
      expect(raw['v'], 1);
      expect(raw['bookId'], 'book-1');
      expect(raw['updatedAt'], isA<int>());
      final chars = (raw['characters'] as List<dynamic>)
          .cast<Map<String, dynamic>>();
      expect(chars, hasLength(2));
      expect(chars.first.keys.toSet(), <String>{
        'id',
        'name',
        'aliases',
        'kind',
        'gender',
        'voiceId',
      });
      expect(chars.first['id'], 'char:张三');
      expect(chars.first['name'], '张三');
      expect(chars.first['aliases'], <String>['三哥']);
      expect(chars.first['kind'], 'maleAdult');
      expect(chars.first['gender'], 'male');
      expect(chars.first['voiceId'], isNull);
      final overrideMaps = (raw['overrides'] as List<dynamic>)
          .cast<Map<String, dynamic>>();
      expect(overrideMaps.single, <String, dynamic>{
        'ci': 3,
        'start': 10,
        'end': 20,
        'hash': 12345,
        'speakerId': 'char:张三',
      });

      final restored = await store.load('book-1');
      expect(restored, doc);
      expect(restored.hashCode, doc.hashCode);
      expect(restored.characters, hasLength(2));
      expect(restored.overrides.single.speakerId, 'char:张三');
    });

    test('多本书各自独立存储；不存在的书返回空文档', () async {
      final storage = InMemoryReaderStorage();
      final store = CastStore(storage);
      await store.save(
        CastDocument.empty('book-a').upsertCharacter(
          const CharacterProfile(id: 'char:甲', name: '甲'),
        ),
      );
      await store.save(
        CastDocument.empty('book-b').upsertCharacter(
          const CharacterProfile(id: 'char:乙', name: '乙'),
        ),
      );
      expect((await store.load('book-a')).characters.single.name, '甲');
      expect((await store.load('book-b')).characters.single.name, '乙');
      expect(await store.load('book-c'), CastDocument.empty('book-c'));
      expect(storage.snapshot.keys.toSet(), <String>{
        'reader.cast.v1.book-a',
        'reader.cast.v1.book-b',
      });
    });

    test('存储内 bookId 与请求不一致时 load 归属到请求的 bookId，保存不污染原书', () async {
      final storage = InMemoryReaderStorage();
      final store = CastStore(storage);
      // 写入 B 的键，但 JSON 内 bookId 是 A（模拟复制/旧数据污染）。
      final polluted = CastDocument.empty('book-a').upsertCharacter(
        const CharacterProfile(id: 'char:甲', name: '甲'),
      );
      await storage.writeString(
        store.keyFor('book-b'),
        jsonEncode(polluted.toJson()),
      );
      final loaded = await store.load('book-b');
      expect(loaded.bookId, 'book-b');
      expect(loaded.characterById('char:甲'), isNotNull);
      // 以 load 的文档保存仍写到 B，不会写到 A。
      await store.save(loaded);
      expect(storage.snapshot.keys.toSet(), <String>{'reader.cast.v1.book-b'});
      final rawA = storage.snapshot['reader.cast.v1.book-a'];
      expect(rawA, isNull);
      final reread = await store.load('book-b');
      expect(reread.bookId, 'book-b');
      expect(reread.characterById('char:甲'), isNotNull);
    });
  });

  group('CastStore 容错', () {
    test('无数据时返回该书的空文档', () async {
      final store = CastStore(InMemoryReaderStorage());
      final doc = await store.load('missing');
      expect(doc, CastDocument.empty('missing'));
      expect(doc.bookId, 'missing');
      expect(doc.characters, isEmpty);
      expect(doc.overrides, isEmpty);
    });

    test('损坏 JSON / 非对象 JSON 返回空文档且不抛异常', () async {
      final storage = InMemoryReaderStorage();
      final store = CastStore(storage);
      for (final raw in <String>[
        '{not json',
        '[1, 2, 3]',
        '"just a string"',
        '123',
        'null',
        '{}',
      ]) {
        await storage.writeString(store.keyFor('bad'), raw);
        final doc = await store.load('bad');
        expect(doc, CastDocument.empty('bad'), reason: '损坏数据 $raw 应回退空文档');
        expect(doc.bookId, 'bad');
      }
    });

    test('字段类型错误时按容错解析，不抛异常', () async {
      final storage = InMemoryReaderStorage();
      final store = CastStore(storage);
      await storage.writeString(
        store.keyFor('partial'),
        jsonEncode(<String, dynamic>{
          'v': 999,
          'bookId': 'partial',
          'characters': <Object?>[
            null,
            'oops',
            <String, dynamic>{
              'id': 'char:王五',
              'name': '王五',
              'kind': 'unknownKind',
              'gender': 'robot',
              'aliases': 'not-a-list',
              'voiceId': 42,
            },
          ],
          'overrides': <Object?>[
            null,
            <String, dynamic>{
              'ci': 0,
              'start': 5,
              'end': 9,
              'hash': 7,
              'speakerId': 3,
            },
            // end <= start 的非法覆盖应被丢弃。
            <String, dynamic>{'ci': 0, 'start': 9, 'end': 5, 'hash': 7},
          ],
        }),
      );
      final doc = await store.load('partial');
      expect(doc.bookId, 'partial');
      expect(doc.characters, hasLength(1));
      final wang = doc.characters.single;
      expect(wang.id, 'char:王五');
      expect(wang.name, '王五');
      expect(wang.kind, VoiceKind.maleAdult);
      expect(wang.gender, CastGender.unknown);
      expect(wang.aliases, isEmpty);
      expect(wang.voiceId, isNull);
      expect(doc.overrides, hasLength(1));
      expect(doc.overrides.single.start, 5);
      expect(doc.overrides.single.end, 9);
      expect(doc.overrides.single.speakerId, isNull);
    });

    test('读取或写入抛异常时吞掉异常', () async {
      final store = CastStore(_ThrowingStorage());
      expect(await store.load('any'), CastDocument.empty('any'));
      await expectLater(store.save(CastDocument.empty('any')), completes);
    });
  });

  group('上限裁剪', () {
    test('角色上限 60：新加保留、裁最旧', () {
      var doc = CastDocument.empty('book');
      for (var i = 0; i < 61; i++) {
        doc = doc.upsertCharacter(
          CharacterProfile(id: 'char:角色$i', name: '角色$i'),
        );
      }
      expect(CastDocument.maxCharacters, 60);
      expect(doc.characters, hasLength(60));
      expect(doc.characters.first.id, 'char:角色1');
      expect(doc.characters.last.id, 'char:角色60');
      expect(doc.characterById('char:角色0'), isNull);
      expect(doc.characterById('char:角色60'), isNotNull);
    });

    test('覆盖上限 200：新加保留、裁最旧', () {
      var doc = CastDocument.empty('book');
      for (var i = 0; i < 201; i++) {
        doc = doc.setOverride(
          CastOverride(
            chapterIndex: 0,
            start: i * 2,
            end: i * 2 + 1,
            hash: i,
            speakerId: 'char:张三',
          ),
        );
      }
      expect(CastDocument.maxOverrides, 200);
      expect(doc.overrides, hasLength(200));
      expect(doc.overrides.first.start, 2);
      expect(doc.overrides.last.start, 400);
    });

    test('save/load 往返后仍受上限约束', () async {
      final storage = InMemoryReaderStorage();
      final store = CastStore(storage);
      var doc = CastDocument.empty('big');
      for (var i = 0; i < 70; i++) {
        doc = doc.upsertCharacter(
          CharacterProfile(id: 'char:角色$i', name: '角色$i'),
        );
      }
      for (var i = 0; i < 210; i++) {
        doc = doc.setOverride(
          CastOverride(chapterIndex: 1, start: i * 2, end: i * 2 + 1, hash: i),
        );
      }
      expect(doc.characters, hasLength(60));
      expect(doc.overrides, hasLength(200));
      await store.save(doc);
      final restored = await store.load('big');
      expect(restored.characters, hasLength(60));
      expect(restored.characters.first.name, '角色10');
      expect(restored.characters.last.name, '角色69');
      expect(restored.overrides, hasLength(200));
      expect(restored.overrides.first.start, 20);
      expect(restored.overrides.last.start, 418);
      expect(restored, doc);
    });

    test('copyWith 直接传入超长列表也会裁剪最旧', () {
      final characters = List<CharacterProfile>.generate(
        65,
        (i) => CharacterProfile(id: 'char:角色$i', name: '角色$i'),
      );
      final overrides = List<CastOverride>.generate(
        205,
        (i) => CastOverride(
          chapterIndex: 0,
          start: i * 2,
          end: i * 2 + 1,
          hash: i,
        ),
      );
      final doc = CastDocument.empty('book').copyWith(
        characters: characters,
        overrides: overrides,
      );
      expect(doc.characters, hasLength(60));
      expect(doc.characters.first.id, 'char:角色5');
      expect(doc.overrides, hasLength(200));
      expect(doc.overrides.first.start, 10);
    });

    test('fromJson 超长列表同样裁剪', () {
      final raw = <String, dynamic>{
        'v': 1,
        'bookId': 'book',
        'characters': List<Map<String, dynamic>>.generate(
          65,
          (i) => <String, dynamic>{'id': 'char:角色$i', 'name': '角色$i'},
        ),
        'overrides': List<Map<String, dynamic>>.generate(
          205,
          (i) => <String, dynamic>{
            'ci': 0,
            'start': i * 2,
            'end': i * 2 + 1,
            'hash': i,
          },
        ),
      };
      final doc = CastDocument.fromJson(raw);
      expect(doc.characters, hasLength(60));
      expect(doc.characters.first.id, 'char:角色5');
      expect(doc.overrides, hasLength(200));
      expect(doc.overrides.first.start, 10);
    });
  });
}
