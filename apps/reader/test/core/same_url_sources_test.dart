import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/legado_core.dart';
import 'package:legado_cross/core/persistence/persistence.dart';

import 'fixtures.dart';

Map<String, dynamic> sameUrlJson(String name) => <String, dynamic>{
  ...fullSampleJson(),
  'bookSourceName': name,
};

void main() {
  group('BookSource sourceKey 模型', () {
    test('allocateSourceKey 未占用用 url，已占用用确定性异名键并避开已分出的键', () {
      const url = 'https://example.test/same';
      final k1 = BookSource.allocateSourceKey(url, '甲', <String>[]);
      expect(k1, url);

      final k2 = BookSource.allocateSourceKey(url, '甲', <String>[url]);
      expect(k2, BookSource.variantKey(url, '甲'));
      expect(k2, isNot(url));

      final k3 = BookSource.allocateSourceKey(url, ' 甲 ', <String>[url, k2]);
      expect(k3, '$k2~2');

      final other = BookSource.allocateSourceKey(url, '乙', <String>[
        url,
        k2,
        k3,
      ]);
      expect(other, BookSource.variantKey(url, '乙'));
      expect(BookSource.variantKey(url, '乙 '), other);
    });

    test('普通短键格式保持稳定；超长 url/名称生成有界键并保留碰撞后缀空间', () {
      const url = 'https://example.test/same';
      expect(
        BookSource.variantKey(url, '甲'),
        'legado-local-variant:aHR0cHM6Ly9leGFtcGxlLnRlc3Qvc2FtZQ:55Sy',
      );

      final longUrl = 'https://example.test/${'a' * 3000}';
      final longName = '长名' * 1100;
      expect(longUrl.length, greaterThan(BookSource.maxSourceKeyLength));
      expect(longName.length, greaterThan(BookSource.maxSourceKeyLength));

      // canonicalUrl 本身超长：首项也返回有界本地键，且确定性可复算。
      final longUrlKeyA = BookSource.allocateSourceKey(
        longUrl,
        '甲',
        <String>[],
      );
      expect(longUrlKeyA, isNot(longUrl));
      expect(longUrlKeyA, startsWith('legado-local-variant:'));
      expect(
        longUrlKeyA.length,
        lessThanOrEqualTo(BookSource.maxSourceKeyLength),
      );
      expect(
        BookSource.allocateSourceKey(longUrl, '甲', <String>[]),
        longUrlKeyA,
      );

      final longUrlKeyB = BookSource.allocateSourceKey(longUrl, '乙', <String>[
        longUrlKeyA,
      ]);
      expect(longUrlKeyB, isNot(longUrlKeyA));
      expect(
        longUrlKeyB.length,
        lessThanOrEqualTo(BookSource.maxSourceKeyLength),
      );
      final longUrlCollision = BookSource.allocateSourceKey(
        longUrl,
        '乙',
        <String>[longUrlKeyA, longUrlKeyB],
      );
      expect(longUrlCollision, '$longUrlKeyB~2');
      expect(
        longUrlCollision.length,
        lessThanOrEqualTo(BookSource.maxSourceKeyLength),
      );

      // 超长名称：异名键有界，且同名碰撞可追加后缀仍不越界。
      final longNameKey = BookSource.variantKey(url, longName);
      expect(longNameKey, startsWith('legado-local-variant:'));
      expect(
        longNameKey.length,
        lessThanOrEqualTo(BookSource.maxSourceKeyLength),
      );
      final allocatedNameKey = BookSource.allocateSourceKey(
        url,
        longName,
        <String>[url],
      );
      expect(allocatedNameKey, longNameKey);
      final nameCollision = BookSource.allocateSourceKey(
        url,
        longName,
        <String>[url, longNameKey],
      );
      expect(nameCollision, '$longNameKey~2');
      expect(
        nameCollision.length,
        lessThanOrEqualTo(BookSource.maxSourceKeyLength),
      );
    });

    test('空/纯空白/含控制字符的 canonical 也生成非空安全键', () {
      final controlChars = RegExp(r'[\x00-\x1F\x7F]');
      for (final canonical in <String>[
        '',
        '   ',
        'https://exa\nmple.test/',
        'https://example.test/\u0000a',
      ]) {
        final key = BookSource.allocateSourceKey(canonical, '甲', <String>[]);
        expect(key, isNotEmpty, reason: 'canonical=${canonical.codeUnits}');
        expect(key, startsWith('legado-local-variant:'));
        expect(controlChars.hasMatch(key), isFalse);
        expect(
          key.length,
          lessThanOrEqualTo(BookSource.maxSourceKeyLength),
        );
        expect(BookSource.allocateSourceKey(canonical, '甲', <String>[]), key);

        final collision = BookSource.allocateSourceKey(canonical, '乙', <String>[
          key,
        ]);
        expect(collision, isNot(key));
        expect(controlChars.hasMatch(collision), isFalse);
        expect(
          collision.length,
          lessThanOrEqualTo(BookSource.maxSourceKeyLength),
        );
      }
    });

    test('超长规范化地址生成的键与原 bookSourceUrl 不一致时内部往返仍保留', () {
      final longCanonical = 'https://example.test/${'b' * 3000}';
      final key = BookSource.allocateSourceKey(longCanonical, '甲', <String>[]);
      expect(key.length, lessThanOrEqualTo(BookSource.maxSourceKeyLength));
      expect(key, isNot(longCanonical));

      final source = BookSourceCodec.decode(sameUrlJson('甲'))
          .copyWith(sourceKey: key);
      final internal = source.toInternalJson();
      expect(internal['_sourceKey'], key);
      final restored = BookSource.fromInternalJson(
        jsonDecode(jsonEncode(internal)) as Map<String, dynamic>,
      );
      expect(restored.sourceKey, key);
      expect(restored.bookSourceName, '甲');
    });

    test('外部 JSON 不能指定 sourceKey/_sourceKey，也不会泄漏到 extra 或导出', () {
      final source = BookSource.fromJson(<String, dynamic>{
        ...fullSampleJson(),
        'sourceKey': 'external-key',
        '_sourceKey': 'external-internal',
      });

      expect(source.sourceKey, sampleSourceUrl);
      expect(source.toJson().containsKey('sourceKey'), isFalse);
      expect(source.toJson().containsKey('_sourceKey'), isFalse);
      expect(source.extra.containsKey('sourceKey'), isFalse);
      expect(source.extra.containsKey('_sourceKey'), isFalse);
      final encoded = jsonEncode(source.toJson());
      expect(encoded.contains('external-key'), isFalse);
      expect(encoded.contains('external-internal'), isFalse);
    });

    test('copyWith 保留 sourceKey 并支持开关/排序字段', () {
      final base = BookSourceCodec.decode(fullSampleJson())
          .copyWith(sourceKey: 'legado-local-variant:key');
      final changed = base.copyWith(
        enabled: false,
        enabledExplore: false,
        customOrder: 17,
      );
      expect(changed.sourceKey, 'legado-local-variant:key');
      expect(changed.enabled, isFalse);
      expect(changed.enabledExplore, isFalse);
      expect(changed.customOrder, 17);
      // 不传 sourceKey 时也保留。
      expect(base.copyWith(bookSourceGroup: 'g').sourceKey, base.sourceKey);
    });

    test('内部序列化往返保留 sourceKey；外部 toJson 不含内部字段', () {
      final source = BookSourceCodec.decode(sameUrlJson('乙'))
          .copyWith(sourceKey: BookSource.variantKey(sampleSourceUrl, '乙'));
      final internal = source.toInternalJson();
      expect(internal['_sourceKey'], source.sourceKey);
      expect(internal.containsKey('sourceKey'), isFalse);

      final restored = BookSource.fromInternalJson(
        jsonDecode(jsonEncode(internal)) as Map<String, dynamic>,
      );
      expect(restored.sourceKey, source.sourceKey);
      expect(restored.bookSourceName, '乙');

      final external = source.toJson();
      expect(external.containsKey('_sourceKey'), isFalse);
      expect(external.containsKey('sourceKey'), isFalse);

      // 旧数据无内部字段：键回退为 bookSourceUrl。
      final legacy = BookSource.fromInternalJson(fullSampleJson());
      expect(legacy.sourceKey, sampleSourceUrl);
      expect(legacy.toInternalJson().containsKey('_sourceKey'), isFalse);
    });

    test('原始 URL 内部字段往返保留、导出不含且旧数据兼容为 null', () {
      const rawUrl = ' HTTPS://Example.TEST/Source#frag ';
      final source = BookSourceCodec.decode(
        sameUrlJson('甲'),
      ).copyWith(rawBookSourceUrl: rawUrl);
      expect(source.rawBookSourceUrl, rawUrl);

      final internal = source.toInternalJson();
      expect(internal['_rawBookSourceUrl'], rawUrl);
      final restored = BookSource.fromInternalJson(
        jsonDecode(jsonEncode(internal)) as Map<String, dynamic>,
      );
      expect(restored.rawBookSourceUrl, rawUrl);
      expect(restored.bookSourceName, '甲');
      expect(restored.sourceKey, source.sourceKey);

      // 外部导出不含该内部字段。
      final external = source.toJson();
      expect(external.containsKey('_rawBookSourceUrl'), isFalse);
      expect(jsonEncode(external).contains(rawUrl), isFalse);

      // 外部输入伪造该内部字段时被剥离，不进入 extra。
      final forged = BookSource.fromJson(<String, dynamic>{
        ...fullSampleJson(),
        '_rawBookSourceUrl': rawUrl,
      });
      expect(forged.rawBookSourceUrl, isNull);
      expect(forged.extra.containsKey('_rawBookSourceUrl'), isFalse);
      expect(forged.toJson().containsKey('_rawBookSourceUrl'), isFalse);

      // copyWith 不传时保留。
      expect(source.copyWith(enabled: false).rawBookSourceUrl, rawUrl);

      // 旧数据（无该字段）兼容为 null，且不写出该字段。
      final legacy = BookSource.fromInternalJson(fullSampleJson());
      expect(legacy.rawBookSourceUrl, isNull);
      expect(legacy.toInternalJson().containsKey('_rawBookSourceUrl'), isFalse);

      // 非法类型的内部字段被忽略。
      final badType = BookSource.fromInternalJson(<String, dynamic>{
        ...fullSampleJson(),
        '_rawBookSourceUrl': 123,
      });
      expect(badType.rawBookSourceUrl, isNull);
    });

    test('内部字段非法（空/控制字符/超长）时安全回退为 bookSourceUrl', () {
      for (final bad in <Object?>['', 'bad\nkey', 'x' * 2049, 123]) {
        final raw = <String, dynamic>{...fullSampleJson(), '_sourceKey': bad};
        final restored = BookSource.fromInternalJson(raw);
        expect(restored.sourceKey, sampleSourceUrl, reason: 'bad=$bad');
        expect(restored.toJson().containsKey('_sourceKey'), isFalse);
      }
    });
  });

  group('InMemoryBookSourceRepository 同址异名', () {
    late InMemoryBookSourceRepository repo;

    setUp(() {
      repo = InMemoryBookSourceRepository();
    });

    test('同 url 不同名分别新增，同名更新对应条目；批内同 key 后续失败', () async {
      final first = await repo.importJson(
        jsonEncode(<Object?>[sameUrlJson('甲'), sameUrlJson('乙')]),
      );
      expect(first.hasFailures, isFalse);
      expect(first.importedCount, 2);
      final all = await repo.getAll();
      expect(all.map((s) => s.bookSourceName), <String>['甲', '乙']);
      final keyA = all[0].sourceKey;
      final keyB = all[1].sourceKey;
      expect(keyA, sampleSourceUrl);
      expect(keyB, BookSource.variantKey(sampleSourceUrl, '乙'));

      // 再次导入同名更新，保留其独立键；同批重复同名第二项失败。
      final dup = await repo.importJson(
        jsonEncode(<Object?>[
          <String, dynamic>{...sameUrlJson('乙'), 'customOrder': 8},
          sameUrlJson('乙'),
        ]),
      );
      expect(dup.importedCount, 1);
      expect(dup.failureCount, 1);
      expect(dup.failures.single.issues.single.field, 'bookSourceUrl');
      expect(
        dup.failures.single.issues.single.message,
        contains('bookSourceUrl 重复'),
      );
      expect(dup.imported.single.sourceKey, keyB);
      final after = await repo.getAll();
      expect(after.length, 2);
      expect(after[1].sourceKey, keyB);
      expect(after[1].customOrder, 8);
      expect(after[0].sourceKey, keyA);
    });

    test('改名保留旧键；后来同名新条目避开已占用的旧键', () async {
      await repo.importJson(
        jsonEncode(<Object?>[sameUrlJson('甲'), sameUrlJson('乙')]),
      );
      final b = await repo.getBySourceKey(
        BookSource.variantKey(sampleSourceUrl, '乙'),
      );
      expect(b, isNotNull);
      await repo.save(b!.copyWith(bookSourceName: '乙改', customOrder: 5));

      final renamed = await repo.getBySourceKey(b.sourceKey);
      expect(renamed!.bookSourceName, '乙改');
      expect(renamed.customOrder, 5);
      expect(renamed.sourceKey, b.sourceKey);

      final result = await repo.importJson(jsonEncode(sameUrlJson('乙')));
      expect(result.imported.single.sourceKey, '${b.sourceKey}~2');
      final all = await repo.getAll();
      expect(all.length, 3);
      expect(all[1].sourceKey, b.sourceKey);
      expect(all[1].bookSourceName, '乙改');
      expect(all[2].sourceKey, '${b.sourceKey}~2');
    });

    test('同址条目可独立开关、独立删除、精确读取', () async {
      await repo.importJson(jsonEncode(sameUrlJson('甲')));
      final keyB = BookSource.variantKey(sampleSourceUrl, '乙');
      final b = BookSourceCodec.decode(sameUrlJson('乙'))
          .copyWith(sourceKey: keyB, enabled: false);
      await repo.save(b);

      final keyA = sampleSourceUrl;
      expect((await repo.getBySourceKey(keyA))!.enabled, isTrue);
      final loadedB = await repo.getBySourceKey(keyB);
      expect(loadedB!.enabled, isFalse);
      expect((await repo.getByUrl(keyB))!.bookSourceName, '乙');

      // fromJson(toJson) 往返丢键的旧调用：同名回退更新 B，不覆盖主条目。
      final roundtrip = BookSource.fromJson(<String, dynamic>{
        ...loadedB.toJson(),
        'enabled': true,
        'customOrder': 9,
      });
      expect(roundtrip.sourceKey, sampleSourceUrl);
      final customOrderA = (await repo.getBySourceKey(keyA))!.customOrder;
      await repo.save(roundtrip);
      final all = await repo.getAll();
      expect(all.length, 2);
      expect(all[0].sourceKey, keyA);
      expect(all[0].customOrder, customOrderA);
      expect(all[0].enabled, isTrue);
      expect(all[1].sourceKey, keyB);
      expect(all[1].customOrder, 9);
      expect(all[1].enabled, isTrue);

      // deleteByUrl 传 sourceKey 精确删除 B，A 保留。
      expect(await repo.deleteByUrl(keyB), isTrue);
      expect(await repo.getBySourceKey(keyB), isNull);
      expect(await repo.getBySourceKey(keyA), isNotNull);
      expect(await repo.deleteBySourceKey(keyB), isFalse);
      expect(await repo.deleteBySourceKey(keyA), isTrue);
      expect(await repo.getAll(), isEmpty);
    });

    test('commitBatch 按 sourceKey 合并/删除，同址不同 key 可替换主条目', () async {
      await repo.importJson(
        jsonEncode(<Object?>[sameUrlJson('甲'), sameUrlJson('乙')]),
      );
      final keyB = BookSource.variantKey(sampleSourceUrl, '乙');
      final b = (await repo.getBySourceKey(keyB))!;

      final result = await repo.commitBatch(
        upserts: <BookSource>[b.copyWith(customOrder: 3)],
        deleteUrls: <String>[sampleSourceUrl],
      );
      expect(result.upserted, 1);
      expect(result.removed, 1);
      final remaining = await repo.getAll();
      expect(remaining.length, 1);
      expect(remaining.single.sourceKey, keyB);
      expect(remaining.single.customOrder, 3);

      await expectLater(
        repo.commitBatch(
          upserts: <BookSource>[remaining.single.copyWith(customOrder: 4)],
          deleteUrls: <String>[keyB],
        ),
        throwsA(isA<ArgumentError>()),
      );
      expect((await repo.getBySourceKey(keyB))!.customOrder, 3);

      // deleteUrls 传 sourceKey 精确删除异名条目，不影响其他同址条目。
      // 主条目删除后 url 键空出，新导入的丙使用 url 键。
      final importedC = await repo.importJson(jsonEncode(sameUrlJson('丙')));
      final keyC = importedC.imported.single.sourceKey;
      expect(keyC, sampleSourceUrl);
      expect(keyC, isNot(keyB));
      final removed = await repo.commitBatch(deleteUrls: <String>[keyC]);
      expect(removed.removed, 1);
      expect(await repo.getBySourceKey(keyC), isNull);
      expect(await repo.getBySourceKey(keyB), isNotNull);
    });

    test('commitBatch 删除主条目后再次用旧地址键不回退删除同址条目', () async {
      await repo.importJson(
        jsonEncode(<Object?>[sameUrlJson('甲'), sameUrlJson('乙')]),
      );
      final keyB = BookSource.variantKey(sampleSourceUrl, '乙');
      final first = await repo.commitBatch(
        deleteUrls: <String>[sampleSourceUrl],
      );
      expect(first.removed, 1);
      expect(await repo.getBySourceKey(sampleSourceUrl), isNull);
      expect((await repo.getBySourceKey(keyB))!.bookSourceName, '乙');

      final second = await repo.commitBatch(
        deleteUrls: <String>[sampleSourceUrl],
      );
      expect(second.removed, 0);
      expect(second.upserted, 0);
      expect((await repo.getAll()).single.sourceKey, keyB);
      expect((await repo.getBySourceKey(keyB))!.bookSourceName, '乙');
    });

    test('exportJson 支持精确 sourceKeys/兼容 urls，导出不含内部键且可复原键', () async {
      await repo.importJson(
        jsonEncode(<Object?>[sameUrlJson('甲'), sameUrlJson('乙')]),
      );
      final keyB = BookSource.variantKey(sampleSourceUrl, '乙');
      final text = await repo.exportJson(sourceKeys: <String>[keyB]);
      final decoded = BookSourceCodec.decodeMany(text);
      expect(decoded.single.bookSourceName, '乙');
      final rawList = jsonDecode(text) as List<dynamic>;
      for (final item in rawList) {
        final map = item as Map<String, dynamic>;
        expect(map.containsKey('sourceKey'), isFalse);
        expect(map.containsKey('_sourceKey'), isFalse);
      }

      final byUrlSelector = BookSourceCodec.decodeMany(
        await repo.exportJson(urls: <String>[keyB]),
      );
      expect(byUrlSelector.single.bookSourceName, '乙');

      final byRawUrl = BookSourceCodec.decodeMany(
        await repo.exportJson(urls: <String>[sampleSourceUrl]),
      );
      expect(byRawUrl.single.bookSourceName, '甲');

      final allText = await repo.exportJson();
      final restoredRepo = InMemoryBookSourceRepository();
      final restored = await restoredRepo.importJson(allText);
      expect(restored.importedCount, 2);
      expect(
        (await restoredRepo.getAll()).map((s) => s.sourceKey).toList(),
        <String>[sampleSourceUrl, keyB],
      );
    });

    test('同址同名再次导入更新规则字段并保持原键', () async {
      await repo.importJson(jsonEncode(sameUrlJson('甲')));
      final base = sameUrlJson('甲');
      final updated = <String, dynamic>{
        ...base,
        'searchUrl': 'https://example.test/search-updated?q={{key}}',
        'ruleSearch': <String, dynamic>{
          ...(base['ruleSearch'] as Map<String, dynamic>),
          'bookList': '.updated',
        },
      };
      final result = await repo.importJson(jsonEncode(updated));
      expect(result.importedCount, 1);
      expect(result.hasFailures, isFalse);
      final all = await repo.getAll();
      expect(all.length, 1);
      expect(all.single.sourceKey, sampleSourceUrl);
      expect(all.single.bookSourceName, '甲');
      expect(
        all.single.searchUrl,
        'https://example.test/search-updated?q={{key}}',
      );
      expect(all.single.ruleSearch.bookList, '.updated');
    });

    test('外部输入携带 sourceKey/_sourceKey 被忽略', () async {
      final result = await repo.importJson(
        jsonEncode(<String, dynamic>{
          ...sameUrlJson('甲'),
          'sourceKey': 'hack-key',
          '_sourceKey': 'hack-internal',
        }),
      );
      expect(result.imported.single.sourceKey, sampleSourceUrl);
      expect((await repo.getAll()).single.sourceKey, sampleSourceUrl);
      final exported = await repo.exportJson();
      expect(exported.contains('hack-key'), isFalse);
      expect(exported.contains('hack-internal'), isFalse);
      expect(exported.contains('sourceKey'), isFalse);
    });
  });

  group('FileBookSourceRepository 同址异名持久化', () {
    late Directory tempDir;
    late String sourcesPath;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp(
        'legado_same_url_sources_',
      );
      sourcesPath = '${tempDir.path}${Platform.pathSeparator}sources.v1.json';
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    Future<FileBookSourceRepository> openRepo() =>
        FileBookSourceRepository.open(AtomicJsonStore(sourcesPath));

    test('同址异名落盘保留内部键；重启、改名、排序后键不变', () async {
      final repo = await openRepo();
      await repo.importJson(
        jsonEncode(<Object?>[sameUrlJson('甲'), sameUrlJson('乙')]),
      );
      final keyB = BookSource.variantKey(sampleSourceUrl, '乙');
      final fileMap = jsonDecode(
        File(sourcesPath).readAsStringSync(),
      ) as Map<String, dynamic>;
      final stored = (fileMap['sources'] as List<dynamic>)
          .cast<Map<String, dynamic>>();
      expect(stored.length, 2);
      final primary = stored.firstWhere((m) => m['bookSourceName'] == '甲');
      final variant = stored.firstWhere((m) => m['bookSourceName'] == '乙');
      expect(primary.containsKey('_sourceKey'), isFalse);
      expect(variant['_sourceKey'], keyB);
      expect(variant.containsKey('sourceKey'), isFalse);

      // 改名 + 调整排序字段，保留同一 sourceKey。
      final b = (await repo.getBySourceKey(keyB))!;
      await repo.save(
        b.copyWith(bookSourceName: '乙改', customOrder: 42, enabled: false),
      );
      final renamed = await repo.getBySourceKey(keyB);
      expect(renamed!.bookSourceName, '乙改');
      expect(renamed.customOrder, 42);
      expect(renamed.enabled, isFalse);
      expect((await repo.getBySourceKey(sampleSourceUrl))!.enabled, isTrue);

      // 重启后键与开关状态保持。
      final reopened = await openRepo();
      expect(reopened.revision, repo.revision);
      final all = await reopened.getAll();
      expect(all.length, 2);
      expect(all[0].sourceKey, sampleSourceUrl);
      expect(all[0].bookSourceName, '甲');
      expect(all[1].sourceKey, keyB);
      expect(all[1].bookSourceName, '乙改');
      expect(all[1].customOrder, 42);
      expect(all[1].enabled, isFalse);
      expect((await reopened.getBySourceKey(keyB))!.bookSourceName, '乙改');

      // 删除一条后重启，保留条目的 sourceKey 不变；删除主条目亦不影响异名条目。
      expect(await reopened.deleteBySourceKey(keyB), isTrue);
      final afterDelete = await openRepo();
      final remaining = await afterDelete.getAll();
      expect(remaining.single.sourceKey, sampleSourceUrl);
      expect(remaining.single.bookSourceName, '甲');
      expect(await afterDelete.deleteBySourceKey(keyB), isFalse);
    });

    test('重启后再次新增同 url 同名条目使用同一确定性键，不覆盖主条目', () async {
      final repo = await openRepo();
      await repo.importJson(jsonEncode(sameUrlJson('甲')));
      final keyB = BookSource.variantKey(sampleSourceUrl, '乙');
      await repo.save(
        BookSourceCodec.decode(sameUrlJson('乙')).copyWith(sourceKey: keyB),
      );

      final reopened = await openRepo();
      final again = await reopened.importJson(jsonEncode(sameUrlJson('乙')));
      expect(again.imported.single.sourceKey, keyB);
      expect((await reopened.getAll()).length, 2);
    });

    test('旧文件无 _sourceKey 兼容读取；非法内部键回退 url；外部键不生效', () async {
      File(sourcesPath).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'schemaVersion': 1,
          'revision': 1,
          'sources': <Object?>[
            fullSampleJson(),
            <String, dynamic>{
              ...fullSampleJson(url: sampleSourceUrlB),
              'bookSourceName': '最小书源',
            },
          ],
        }),
      );
      final legacyRepo = await openRepo();
      final legacyAll = await legacyRepo.getAll();
      expect(legacyAll.map((s) => s.sourceKey).toList(), <String>[
        sampleSourceUrl,
        sampleSourceUrlB,
      ]);
      final added = await legacyRepo.importJson(jsonEncode(sameUrlJson('乙')));
      final keyB = added.imported.single.sourceKey;
      expect(keyB, BookSource.variantKey(sampleSourceUrl, '乙'));
      final reopened = await openRepo();
      expect((await reopened.getAll()).length, 3);
      expect((await reopened.getBySourceKey(keyB))!.bookSourceName, '乙');
      expect(
        File(sourcesPath).readAsStringSync().contains('"sourceKey"'),
        isFalse,
      );
    });

    test('文件内非法 _sourceKey 安全回退 url，不导致整份数据损坏', () async {
      File(sourcesPath).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'schemaVersion': 1,
          'revision': 1,
          'sources': <Object?>[
            <String, dynamic>{...fullSampleJson(), '_sourceKey': 'bad\nkey'},
          ],
        }),
      );
      final repo = await openRepo();
      final all = await repo.getAll();
      expect(all.single.sourceKey, sampleSourceUrl);
      expect(all.single.bookSourceName, '示例书源');
    });

    test('超长 url 与超长名称重启后分别保留规则与稳定键', () async {
      final repo = await openRepo();
      final longUrl = 'https://example.test/${'a' * 3000}';
      final longName = '长名' * 1100;
      Map<String, dynamic> withRule(
        Map<String, dynamic> base,
        String bookList,
      ) => <String, dynamic>{
        ...base,
        'ruleSearch': <String, dynamic>{
          ...(base['ruleSearch'] as Map<String, dynamic>),
          'bookList': bookList,
        },
      };
      final itemA = withRule(<String, dynamic>{
        ...sameUrlJson('长址甲'),
        'bookSourceUrl': longUrl,
      }, '.long-url-a');
      final itemB = withRule(<String, dynamic>{
        ...sameUrlJson('长址乙'),
        'bookSourceUrl': longUrl,
      }, '.long-url-b');
      final itemName = withRule(sameUrlJson(longName), '.long-name');

      final imported = await repo.importJson(
        jsonEncode(<Object?>[itemA, itemB, itemName]),
      );
      expect(imported.hasFailures, isFalse);
      expect(imported.importedCount, 3);
      final keys = imported.imported.map((s) => s.sourceKey).toList();
      expect(keys.toSet().length, 3);
      for (final key in keys) {
        expect(key.length, lessThanOrEqualTo(BookSource.maxSourceKeyLength));
      }

      // 调整排序后重启，键与各自规则字段保持。
      await repo.save(imported.imported[1].copyWith(customOrder: 42));
      final reopened = await openRepo();
      final all = await reopened.getAll();
      expect(all.length, 3);
      final byName = <String, BookSource>{
        for (final source in all) source.bookSourceName: source,
      };
      expect(byName['长址甲']!.sourceKey, keys[0]);
      expect(byName['长址甲']!.ruleSearch.bookList, '.long-url-a');
      expect(byName['长址乙']!.sourceKey, keys[1]);
      expect(byName['长址乙']!.ruleSearch.bookList, '.long-url-b');
      expect(byName['长址乙']!.customOrder, 42);
      expect(byName[longName]!.sourceKey, keys[2]);
      expect(byName[longName]!.ruleSearch.bookList, '.long-name');

      // 改名后重启仍保留原键与规则。
      await reopened.save(
        byName[longName]!.copyWith(bookSourceName: '长名改', customOrder: 9),
      );
      final reopenedAgain = await openRepo();
      final renamed = await reopenedAgain.getBySourceKey(keys[2]);
      expect(renamed!.bookSourceName, '长名改');
      expect(renamed.ruleSearch.bookList, '.long-name');
      expect(renamed.customOrder, 9);
      expect((await reopenedAgain.getAll()).length, 3);

      final raw = jsonDecode(
        File(sourcesPath).readAsStringSync(),
      ) as Map<String, dynamic>;
      for (final item
          in (raw['sources'] as List<dynamic>).cast<Map<String, dynamic>>()) {
        final rawKey = item['_sourceKey'];
        if (rawKey is String) {
          expect(
            rawKey.length,
            lessThanOrEqualTo(BookSource.maxSourceKeyLength),
          );
        }
      }
    });

    test('commitBatch 按 sourceKey 保存/删除并持久化，重启后可精确读取', () async {
      final repo = await openRepo();
      await repo.importJson(
        jsonEncode(<Object?>[sameUrlJson('甲'), sameUrlJson('乙')]),
      );
      final keyB = BookSource.variantKey(sampleSourceUrl, '乙');
      final b = (await repo.getBySourceKey(keyB))!;

      final result = await repo.commitBatch(
        upserts: <BookSource>[b.copyWith(customOrder: 6)],
        deleteUrls: <String>[sampleSourceUrl],
      );
      expect(result.upserted, 1);
      expect(result.removed, 1);

      final reopened = await openRepo();
      final all = await reopened.getAll();
      expect(all.single.sourceKey, keyB);
      expect(all.single.bookSourceName, '乙');
      expect(all.single.customOrder, 6);

      // 主条目已删除，再次用旧地址键操作不会回退删除同址的乙。
      final again = await reopened.commitBatch(
        deleteUrls: <String>[sampleSourceUrl],
      );
      expect(again.removed, 0);
      expect(again.upserted, 0);
      expect((await reopened.getBySourceKey(keyB))!.bookSourceName, '乙');
      expect((await reopened.getAll()).single.sourceKey, keyB);

      final exported = await reopened.exportJson(sourceKeys: <String>[keyB]);
      expect(BookSourceCodec.decodeMany(exported).single.bookSourceName, '乙');
      expect(exported.contains('_sourceKey'), isFalse);
    });
  });
}
