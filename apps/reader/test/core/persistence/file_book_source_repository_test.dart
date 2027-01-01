import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/legado_core.dart';
import 'package:legado_cross/core/persistence/persistence.dart';

import '../fixtures.dart';

Map<String, dynamic> sameUrlJson(String name) => <String, dynamic>{
  ...fullSampleJson(),
  'bookSourceName': name,
};

void main() {
  late Directory tempDir;
  late String sourcesPath;
  late String backupPath;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('legado_sources_repo_');
    sourcesPath = '${tempDir.path}${Platform.pathSeparator}sources.v1.json';
    backupPath = '$sourcesPath.bak';
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  AtomicJsonStore newStore({AtomicStoreHooks? hooks}) =>
      AtomicJsonStore(sourcesPath, hooks: hooks);

  Future<FileBookSourceRepository> openRepo({AtomicStoreHooks? hooks}) =>
      FileBookSourceRepository.open(newStore(hooks: hooks));

  Map<String, Object?> readFileMap(String path) =>
      jsonDecode(File(path).readAsStringSync()) as Map<String, Object?>;

  group('open / 加载', () {
    test('空存储打开为空仓库，revision=0', () async {
      final repo = await openRepo();
      expect(repo.revision, 0);
      expect(repo.recoveredFromBackup, isFalse);
      expect(await repo.getAll(), isEmpty);
      expect(File(sourcesPath).existsSync(), isFalse);
    });

    test('未知 schemaVersion 拒绝打开且不覆盖文件', () async {
      const raw =
          '{"schemaVersion":2,"revision":9,"sources":[{"bookSourceUrl":"https://example.test/x","bookSourceName":"未来源"}]}';
      File(sourcesPath).writeAsStringSync(raw);

      await expectLater(
        openRepo(),
        throwsA(
          isA<UnsupportedSchemaVersionException>()
              .having((e) => e.found, 'found', 2)
              .having((e) => e.supported, 'supported', 1),
        ),
      );
      expect(File(sourcesPath).readAsStringSync(), raw);
    });

    test('缺少 schemaVersion 的非空对象视为损坏', () async {
      File(sourcesPath).writeAsStringSync(
        jsonEncode(<String, Object?>{'revision': 1, 'sources': <Object?>[]}),
      );
      await expectLater(
        openRepo(),
        throwsA(isA<AtomicStoreCorruptException>()),
      );
    });

    test('envelope 损坏（sources 非数组 / revision 非法 / 条目非对象）抛出损坏异常', () async {
      final broken = <Map<String, Object?>>[
        <String, Object?>{'schemaVersion': 1, 'revision': 1, 'sources': 'oops'},
        <String, Object?>{
          'schemaVersion': 1,
          'revision': '1',
          'sources': <Object?>[],
        },
        <String, Object?>{'schemaVersion': 1, 'sources': <Object?>[]},
        <String, Object?>{
          'schemaVersion': 1,
          'revision': 1,
          'sources': <Object?>['not-a-map'],
        },
      ];
      for (final envelope in broken) {
        File(sourcesPath).writeAsStringSync(jsonEncode(envelope));
        await expectLater(
          openRepo(),
          throwsA(isA<AtomicStoreCorruptException>()),
          reason: '应拒绝：$envelope',
        );
      }
    });

    test('主文件损坏时从备份恢复（recoveredFromBackup=true）', () async {
      final repo = await openRepo();
      await repo.importJson(jsonEncode(fullSampleJson()));
      await repo.save(BookSourceCodec.decode(minimalSampleJson()));
      expect(repo.revision, 2);
      expect(readFileMap(backupPath)['revision'], 1);

      File(sourcesPath).writeAsStringSync('{broken');

      final recovered = await openRepo();
      expect(recovered.recoveredFromBackup, isTrue);
      expect(recovered.revision, 1);
      final all = await recovered.getAll();
      expect(all.length, 1);
      expect(all.single.bookSourceUrl, sampleSourceUrl);
    });

    test('主备均损坏时抛出损坏异常', () async {
      File(sourcesPath).writeAsStringSync('bad-main');
      File(backupPath).writeAsStringSync('bad-backup');
      await expectLater(
        openRepo(),
        throwsA(isA<AtomicStoreCorruptException>()),
      );
    });
  });

  group('版本降级保数据', () {
    const String v2Main =
        '{"schemaVersion":2,"revision":9,"sources":[{"bookSourceUrl":"https://example.test/future","bookSourceName":"未来书源","bookSourceGroup":"未来"}]}';

    /// 建立 v1 主文件（revision 2）+ 有效 v1 备份（revision 1）。
    Future<void> seedV1WithBackup() async {
      final store = newStore();
      await store.write(<String, Object?>{
        'schemaVersion': 1,
        'revision': 1,
        'sources': <Object?>[fullSampleJson()],
      });
      await store.write(<String, Object?>{
        'schemaVersion': 1,
        'revision': 2,
        'sources': <Object?>[fullSampleJson()],
      });
      expect(readFileMap(backupPath)['revision'], 1);
    }

    test('主 v2 + 备份 v1：原主文件另存为旁路文件并降级使用备份', () async {
      await seedV1WithBackup();
      File(sourcesPath).writeAsStringSync(v2Main);
      final warnings = <String>[];

      final repo = await FileBookSourceRepository.open(
        newStore(),
        onWarning: warnings.add,
      );
      expect(repo.recoveredFromBackup, isTrue);
      expect(repo.revision, 1);

      final sidecar = File('$sourcesPath.v2.unsupported');
      expect(sidecar.existsSync(), isTrue);
      expect(sidecar.readAsStringSync(), v2Main); // 原始 v2 逐字节保留
      expect(readFileMap(sourcesPath)['schemaVersion'], 1);
      expect((await repo.getAll()).single.bookSourceUrl, sampleSourceUrl);
      expect(repo.openWarning, contains('已另存为'));
      expect(repo.openWarning, contains('v2.unsupported'));
      expect(warnings.any((w) => w.contains('更新版本数据')), isTrue);

      // 二次打开：主文件已是 v1，不再告警、不再新增旁路文件。
      final fileCount = tempDir.listSync().length;
      final reopened = await FileBookSourceRepository.open(newStore());
      expect(reopened.openWarning, isNull);
      expect(reopened.revision, 1);
      expect(tempDir.listSync().length, fileCount);
    });

    test('主 v2 + 备份缺失：抛 UnsupportedSchemaVersionException 且主文件原样未动', () async {
      File(sourcesPath).writeAsStringSync(v2Main);

      await expectLater(
        FileBookSourceRepository.open(newStore()),
        throwsA(
          isA<UnsupportedSchemaVersionException>().having(
            (e) => e.found,
            'found',
            2,
          ),
        ),
      );
      expect(File(sourcesPath).readAsStringSync(), v2Main);
      expect(tempDir.listSync().length, 1);
    });

    test(
      '主 v2 + 备份为非法 v1：抛 UnsupportedSchemaVersionException 且主文件原样未动',
      () async {
        File(sourcesPath).writeAsStringSync(v2Main);
        File(backupPath).writeAsStringSync(
          '{"schemaVersion":1,"revision":1,"sources":"oops"}',
        );

        await expectLater(
          FileBookSourceRepository.open(newStore()),
          throwsA(isA<UnsupportedSchemaVersionException>()),
        );
        expect(File(sourcesPath).readAsStringSync(), v2Main);
        expect(File('$sourcesPath.v2.unsupported').existsSync(), isFalse);
      },
    );

    test('旁路另存失败时不写任何内容并抛 UnsupportedSchemaVersionException', () async {
      await seedV1WithBackup();
      File(sourcesPath).writeAsStringSync(v2Main);
      final store = AtomicJsonStore(
        sourcesPath,
        hooks: AtomicStoreHooks(
          renameFile: (source, target) async {
            if (target.path.endsWith('.unsupported')) {
              throw const FileSystemException('注入：另存重命名失败');
            }
            await source.rename(target.path);
          },
        ),
      );

      await expectLater(
        FileBookSourceRepository.open(store),
        throwsA(
          isA<UnsupportedSchemaVersionException>().having(
            (e) => e.found,
            'found',
            2,
          ),
        ),
      );
      expect(File(sourcesPath).readAsStringSync(), v2Main);
      expect(File('$sourcesPath.v2.unsupported').existsSync(), isFalse);
    });

    test('主文件 envelope 可解析但非法：修复发布失败时有效备份不被轮转覆盖', () async {
      var failPublish = false;
      final store = AtomicJsonStore(
        sourcesPath,
        hooks: AtomicStoreHooks(
          renameFile: (source, target) async {
            if (failPublish && target.path == sourcesPath) {
              throw const FileSystemException('注入：重命名目标失败');
            }
            await source.rename(target.path);
          },
        ),
      );
      final repo = await FileBookSourceRepository.open(store);
      await repo.importJson(jsonEncode(fullSampleJson()));
      await repo.save(BookSourceCodec.decode(minimalSampleJson()));
      expect(repo.revision, 2);
      final backupBefore = File(backupPath).readAsStringSync();
      expect(readFileMap(backupPath)['revision'], 1);

      File(
        sourcesPath,
      ).writeAsStringSync('{"schemaVersion":1,"revision":1,"sources":"oops"}');

      final warnings = <String>[];
      failPublish = true;
      final recovered = await FileBookSourceRepository.open(
        store,
        onWarning: warnings.add,
      );

      expect(recovered.recoveredFromBackup, isTrue);
      expect(recovered.revision, 1);
      expect(warnings.any((w) => w.contains('修复失败')), isTrue);
      expect(File(backupPath).readAsStringSync(), backupBefore);
      expect(readFileMap(backupPath)['sources'], isNotEmpty);
    });
  });

  group('importJson 与持久化', () {
    test('导入后文件为 envelope，重建仓库后书源顺序与内容一致', () async {
      final repo = await openRepo();
      final result = await repo.importJson(
        jsonEncode(<Object?>[fullSampleJson(), minimalSampleJson()]),
      );
      expect(result.hasFailures, isFalse);
      expect(result.importedCount, 2);
      expect(repo.revision, 1);

      final envelope = readFileMap(sourcesPath);
      expect(envelope['schemaVersion'], 1);
      expect(envelope['revision'], 1);
      final rawSources = envelope['sources'] as List<Object?>;
      expect(rawSources.length, 2);
      expect(
        rawSources.map((s) => (s as Map<String, Object?>)['bookSourceUrl']),
        <Object?>[sampleSourceUrl, sampleSourceUrlB],
      );

      final reopened = await openRepo();
      expect(reopened.revision, 1);
      expect(reopened.recoveredFromBackup, isFalse);
      final before = await repo.getAll();
      final after = await reopened.getAll();
      expect(
        after.map((s) => s.toJson()).toList(),
        before.map((s) => s.toJson()).toList(),
      );
      expect(after.map((s) => s.bookSourceUrl).toList(), <String>[
        sampleSourceUrl,
        sampleSourceUrlB,
      ]);
    });

    test('Legado JSON 与未知字段往返（含嵌套 extra、规则扩展字段）', () async {
      final repo = await openRepo();
      final original = BookSourceCodec.decode(fullSampleJson());
      await repo.importJson(jsonEncode(fullSampleJson()));

      final reopened = await openRepo();
      final loaded = (await reopened.getByUrl(sampleSourceUrl))!;
      expect(loaded.toJson(), original.toJson());
      expect(loaded.extra['xFutureFlag'], 'keep-me');
      expect(loaded.extra['xFutureField'], <String, Object?>{
        'nested': <Object?>[1, 2, 3],
      });
      expect(loaded.ruleSearch.extra['xRuleExt'], 'keep-rule-ext');

      // 导出 → 再导入到新仓库 → 未知字段仍保留。
      final exported = await reopened.exportJson(pretty: false);
      final targetStorePath =
          '${tempDir.path}${Platform.pathSeparator}other${Platform.pathSeparator}sources.v1.json';
      final otherRepo = await FileBookSourceRepository.open(
        AtomicJsonStore(targetStorePath),
      );
      await otherRepo.importJson(exported);
      final roundTripped = (await otherRepo.getByUrl(sampleSourceUrl))!;
      expect(roundTripped.toJson(), original.toJson());
    });

    test('部分非法项：合法项入库，仅一次提交；全部失败/空数组不写盘不递增 revision', () async {
      final repo = await openRepo();
      final result = await repo.importJson(
        jsonEncode(<Object?>[
          fullSampleJson(),
          // 地址格式非法与空名称只是 warning（对齐 Legado 导入口径），
          // 这里改用仍会判 error 的取值越界字段。
          <String, Object?>{
            'bookSourceUrl': 'https://example.test/bad-type',
            'bookSourceName': '坏源',
            'bookSourceType': 9,
          },
          minimalSampleJson(),
        ]),
      );
      expect(result.importedCount, 2);
      expect(result.failureCount, 1);
      expect(repo.revision, 1);
      expect(result.failures.single.issues.single.field, 'bookSourceType');

      final empty = await repo.importJson('[]');
      expect(empty.hasFailures, isFalse);
      expect(repo.revision, 1);

      final allBad = await repo.importJson(
        jsonEncode(<Object?>[
          <String, Object?>{
            'bookSourceUrl': 'https://example.test/bad-type',
            'bookSourceName': '',
            'bookSourceType': 9,
          },
        ]),
      );
      expect(allBad.importedCount, 0);
      expect(allBad.hasFailures, isTrue);
      expect(repo.revision, 1);
      expect((await repo.getAll()).length, 2);
    });

    test('空仓库导入空数组不创建文件', () async {
      final repo = await openRepo();
      await repo.importJson('[]');
      expect(repo.revision, 0);
      expect(File(sourcesPath).existsSync(), isFalse);
    });

    test('同批重复 url 后续项失败，upsert 覆盖保持原顺序', () async {
      final repo = await openRepo();
      final first = await repo.importJson(
        jsonEncode(<Object?>[fullSampleJson()]),
      );
      expect(first.importedCount, 1);

      final dup = await repo.importJson(
        jsonEncode(<Object?>[fullSampleJson(), fullSampleJson()]),
      );
      expect(dup.importedCount, 1);
      expect(dup.failureCount, 1);
      expect(dup.failures.single.index, 1);
      expect(
        dup.failures.single.issues.single.message,
        contains('bookSourceUrl 重复'),
      );
      expect(repo.revision, 2);

      final updatedRule = <String, dynamic>{
        ...(fullSampleJson()['ruleSearch'] as Map<String, dynamic>),
        'bookList': '.updated',
      };
      final updated = <String, Object?>{
        ...fullSampleJson(),
        'searchUrl': 'https://example.test/search-updated?q={{key}}',
        'ruleSearch': updatedRule,
      };
      final sameName = await repo.importJson(jsonEncode(updated));
      expect(sameName.importedCount, 1);
      expect(repo.revision, 3);

      final reopened = await openRepo();
      final all = await reopened.getAll();
      expect(all.length, 1);
      expect(all.single.bookSourceName, '示例书源');
      expect(all.single.bookSourceUrl, sampleSourceUrl);
      expect(all.single.sourceKey, sampleSourceUrl);
      expect(
        all.single.searchUrl,
        'https://example.test/search-updated?q={{key}}',
      );
      expect(all.single.ruleSearch.bookList, '.updated');
    });

    test('批量导入线性化后语义不变：同址同名/同址异名/冲突后缀/非法不占键', () async {
      final repo = await openRepo();
      final keyB = BookSource.variantKey(sampleSourceUrl, '乙');
      final keyC = BookSource.variantKey(sampleSourceUrl, '丙');
      final keyB2 = '$keyB~2';

      // 预置：甲（url 主键）+ 乙（异名键 keyB），再把乙改名为「乙改」保留旧键，
      // 使「乙」的异名基础键 keyB 被已改名条目占用。
      final seeded = await repo.importJson(
        jsonEncode(<Object?>[sameUrlJson('甲'), sameUrlJson('乙')]),
      );
      expect(seeded.importedCount, 2);
      expect(seeded.imported[0].sourceKey, sampleSourceUrl);
      expect(seeded.imported[1].sourceKey, keyB);
      await repo.save(seeded.imported[1].copyWith(bookSourceName: '乙改'));

      final result = await repo.importJson(
        jsonEncode(<Object?>[
          // 0：非法且不重复 → 校验失败；不得分配/占用键，不影响后续「乙」的
          // 冲突后缀分配路径。
          <String, Object?>{
            'bookSourceUrl': sampleSourceUrl,
            'bookSourceName': '  ',
            'respondTime': -1,
          },
          // 1：同址同名（甲）→ 更新主条目，保留 url 键。
          <String, Object?>{
            ...sameUrlJson('甲'),
            'searchUrl': 'https://example.test/search-updated?q={{key}}',
          },
          // 2：同址异名（丙）→ 新增，使用确定性异名键 keyC。
          sameUrlJson('丙'),
          // 3：同址异名（乙）→ 旧键 keyB 被改名条目占用，落冲突后缀 keyB~2。
          sameUrlJson('乙'),
          // 4：与 3 同址同名 → 同批重复失败。
          sameUrlJson('乙'),
          // 5：与 2 同址同名 → 同批重复失败。
          sameUrlJson('丙'),
          // 6：既非法又与 3 同址同名 → 保持旧口径：重复原因优先于校验问题。
          <String, Object?>{
            ...sameUrlJson('乙'),
            'respondTime': -1,
          },
        ]),
      );

      expect(result.importedCount, 3);
      expect(result.failureCount, 4);
      expect(result.failures.map((f) => f.index).toList(), <int>[0, 4, 5, 6]);
      expect(result.imported.map((s) => s.sourceKey).toList(), <String>[
        sampleSourceUrl,
        keyC,
        keyB2,
      ]);
      expect(result.imported[0].searchUrl,
          'https://example.test/search-updated?q={{key}}');

      // 0：非法项仅报告校验问题。
      expect(result.failures[0].index, 0);
      expect(result.failures[0].issues.single.field, 'respondTime');
      expect(result.failures[0].issues.single.message, contains('不能为负数'));
      // 4：重复失败指向本批次第 4 项（index 3）。
      expect(result.failures[1].index, 4);
      expect(
        result.failures[1].issues.single.message,
        contains('bookSourceUrl 重复（与本批次第 4 项相同'),
      );
      // 5：重复失败指向本批次第 3 项（index 2）。
      expect(result.failures[2].index, 5);
      expect(
        result.failures[2].issues.single.message,
        contains('bookSourceUrl 重复（与本批次第 3 项相同'),
      );
      // 6：非法但同址同名 → 仍按重复原因失败。
      expect(result.failures[3].index, 6);
      expect(
        result.failures[3].issues.single.message,
        contains('bookSourceUrl 重复（与本批次第 4 项相同'),
      );

      // 内存与落盘结果一致；非法项未占键，改名条目旧键保留。
      final all = await repo.getAll();
      final byName = <String, BookSource>{
        for (final source in all) source.bookSourceName: source,
      };
      expect(all, hasLength(4));
      expect(byName['甲']!.sourceKey, sampleSourceUrl);
      expect(byName['乙改']!.sourceKey, keyB);
      expect(byName['丙']!.sourceKey, keyC);
      expect(byName['乙']!.sourceKey, keyB2);
      final reopened = await openRepo();
      expect((await reopened.getAll()).map((s) => s.sourceKey).toSet(),
          <String>{sampleSourceUrl, keyB, keyC, keyB2});
    });

    test('语法非法 JSON 抛出 BookSourceFormatException 且不写盘', () async {
      final repo = await openRepo();
      await expectLater(
        repo.importJson('{broken'),
        throwsA(isA<BookSourceFormatException>()),
      );
      expect(repo.revision, 0);
      expect(File(sourcesPath).existsSync(), isFalse);
    });

    test('空 bookSourceUrl 条目都入库且 sourceKey 非空且互不相同', () async {
      final repo = await openRepo();
      final result = await repo.importJson(
        jsonEncode(<Object?>[
          <String, Object?>{'bookSourceUrl': '', 'bookSourceName': '空址甲'},
          <String, Object?>{'bookSourceUrl': '', 'bookSourceName': '空址乙'},
          <String, Object?>{'bookSourceUrl': '', 'bookSourceName': '空址甲'},
          <String, Object?>{'bookSourceUrl': '', 'bookSourceName': ''},
        ]),
      );
      expect(result.hasFailures, isFalse);
      expect(result.importedCount, 4);
      final keys = result.imported.map((s) => s.sourceKey).toList();
      expect(keys.where((key) => key.isEmpty), isEmpty);
      expect(keys.toSet(), hasLength(4));

      // 落盘后重新打开仍保留各自键与条目数（同名空地址互不覆盖）。
      final reopened = await openRepo();
      final all = await reopened.getAll();
      expect(all, hasLength(4));
      expect(all.map((s) => s.sourceKey).toSet(), keys.toSet());
      expect(all.where((s) => s.bookSourceName == '空址甲'), hasLength(2));
    });

    test('空 bookSourceUrl 条目不影响正常 URL 的原行为与判重', () async {
      final repo = await openRepo();
      final result = await repo.importJson(
        jsonEncode(<Object?>[
          fullSampleJson(),
          <String, Object?>{'bookSourceUrl': '', 'bookSourceName': '空址'},
          fullSampleJson(),
        ]),
      );
      expect(result.importedCount, 2);
      expect(result.failureCount, 1);
      expect(result.failures.single.index, 2);
      expect(
        result.failures.single.issues.single.message,
        contains('bookSourceUrl 重复'),
      );
      final keys = result.imported.map((s) => s.sourceKey).toList();
      expect(keys[0], sampleSourceUrl);
      expect(keys[1], isNotEmpty);
      expect(keys[1], isNot(sampleSourceUrl));

      final reopened = await openRepo();
      final all = await reopened.getAll();
      expect(all.map((s) => s.sourceKey).toList(), keys);
      expect(all.first.sourceKey, sampleSourceUrl);
    });
  });

  group('exportJson', () {
    test('导出为纯 Legado 数组，不包含内部 envelope 字段', () async {
      final repo = await openRepo();
      await repo.importJson(
        jsonEncode(<Object?>[fullSampleJson(), minimalSampleJson()]),
      );

      final text = await repo.exportJson();
      final decoded = jsonDecode(text);
      expect(decoded, isA<List<Object?>>());
      final list = decoded! as List<Object?>;
      expect(list.length, 2);
      for (final item in list) {
        final map = item! as Map<String, Object?>;
        expect(map.containsKey('schemaVersion'), isFalse);
        expect(map.containsKey('revision'), isFalse);
        expect(map.containsKey('sources'), isFalse);
        expect(map['bookSourceUrl'], isNotNull);
      }
      expect(text.contains('"sources":'), isFalse);

      final codecDecoded = BookSourceCodec.decodeMany(text);
      final all = await repo.getAll();
      expect(
        codecDecoded.map((s) => s.toJson()).toList(),
        all.map((s) => s.toJson()).toList(),
      );
    });

    test('按 urls 过滤并忽略不存在的 url', () async {
      final repo = await openRepo();
      await repo.importJson(
        jsonEncode(<Object?>[fullSampleJson(), minimalSampleJson()]),
      );
      final text = await repo.exportJson(
        urls: <String>[sampleSourceUrlB, 'https://example.test/missing'],
      );
      final decoded = BookSourceCodec.decodeMany(text);
      expect(decoded.length, 1);
      expect(decoded.single.bookSourceUrl, sampleSourceUrlB);
    });

    test('pretty=false 紧凑输出；空仓库导出空数组', () async {
      final repo = await openRepo();
      expect(jsonDecode(await repo.exportJson()), isEmpty);

      await repo.importJson(jsonEncode(minimalSampleJson()));
      final compact = await repo.exportJson(pretty: false);
      expect(compact.contains('\n'), isFalse);
      expect(
        BookSourceCodec.decodeMany(compact).single.bookSourceUrl,
        sampleSourceUrlB,
      );
    });
  });

  group('save / delete 与 revision', () {
    test('save 无条件提交并递增 revision，重建后一致', () async {
      final repo = await openRepo();
      final source = BookSourceCodec.decode(fullSampleJson());
      await repo.save(source);
      expect(repo.revision, 1);
      expect(readFileMap(sourcesPath)['revision'], 1);

      final reopened = await openRepo();
      expect(reopened.revision, 1);
      final loaded = (await reopened.getByUrl(sampleSourceUrl))!;
      expect(loaded.toJson(), source.toJson());
    });

    test('save 非法书源抛出校验异常且不写盘', () async {
      final repo = await openRepo();
      await expectLater(
        // 空地址与空名称只是 warning；用取值越界字段触发校验失败。
        repo.save(
          BookSource(
            bookSourceUrl: 'https://example.test/save-bad',
            bookSourceName: '',
            bookSourceType: 9,
          ),
        ),
        throwsA(isA<BookSourceValidationException>()),
      );
      expect(repo.revision, 0);
      expect(File(sourcesPath).existsSync(), isFalse);
    });

    test('deleteByUrl 仅实际删除时递增 revision', () async {
      final repo = await openRepo();
      await repo.importJson(jsonEncode(fullSampleJson()));
      expect(repo.revision, 1);

      expect(await repo.deleteByUrl(sampleSourceUrl), isTrue);
      expect(repo.revision, 2);
      expect(await repo.deleteByUrl(sampleSourceUrl), isFalse);
      expect(repo.revision, 2);
      expect(await repo.getByUrl(sampleSourceUrl), isNull);

      final reopened = await openRepo();
      expect(reopened.revision, 2);
      expect(await reopened.getAll(), isEmpty);
    });

    test('每次成功提交 revision 递增（save/import/delete）', () async {
      final repo = await openRepo();
      await repo.save(BookSourceCodec.decode(fullSampleJson()));
      expect(repo.revision, 1);
      await repo.importJson(jsonEncode(minimalSampleJson()));
      expect(repo.revision, 2);
      await repo.deleteByUrl(sampleSourceUrlB);
      expect(repo.revision, 3);
      expect(readFileMap(sourcesPath)['revision'], 3);
    });

    test('validate 委托给校验器', () async {
      final repo = await openRepo();
      expect(
        (await repo.validate(
          BookSource(bookSourceUrl: sampleSourceUrl, bookSourceName: '示例'),
        )).isValid,
        isTrue,
      );
      // 空地址与空名称只是 warning，结果仍合法。
      expect(
        (await repo.validate(BookSource(bookSourceUrl: '', bookSourceName: '')))
            .isValid,
        isTrue,
      );
      expect(
        (await repo.validate(
          BookSource(bookSourceUrl: '', bookSourceName: '', bookSourceType: 9),
        )).isValid,
        isFalse,
      );
    });
  });

  group('CAS（saveConditional / deleteByUrlConditional）', () {
    test('期望 revision 匹配时提交并递增 revision', () async {
      final repo = await openRepo();
      final source = BookSourceCodec.decode(fullSampleJson());
      await repo.saveConditional(source, expectedRevision: 0);
      expect(repo.revision, 1);
      expect(await repo.getByUrl(sampleSourceUrl), isNotNull);

      final reopened = await openRepo();
      expect(reopened.revision, 1);
      expect(
        (await reopened.getByUrl(sampleSourceUrl))!.toJson(),
        source.toJson(),
      );
    });

    test('期望 revision 过期时抛 BookSourceConflictException，内存与磁盘不变', () async {
      final repo = await openRepo();
      await repo.importJson(jsonEncode(fullSampleJson()));
      final beforeFile = File(sourcesPath).readAsStringSync();

      final next = BookSourceCodec.decode(minimalSampleJson());
      await expectLater(
        repo.saveConditional(next, expectedRevision: 0),
        throwsA(
          isA<BookSourceConflictException>()
              .having((e) => e.expectedRevision, 'expected', 0)
              .having((e) => e.actualRevision, 'actual', 1),
        ),
      );
      expect(repo.revision, 1);
      expect(await repo.getByUrl(sampleSourceUrlB), isNull);
      expect(File(sourcesPath).readAsStringSync(), beforeFile);

      final reopened = await openRepo();
      expect(reopened.revision, 1);
      expect(await reopened.getByUrl(sampleSourceUrlB), isNull);
    });

    test('deleteByUrlConditional：冲突抛异常；成功删除并递增；缺失 url 不写盘', () async {
      final repo = await openRepo();
      await repo.importJson(
        jsonEncode(<Object?>[fullSampleJson(), minimalSampleJson()]),
      );
      expect(repo.revision, 1);

      await expectLater(
        repo.deleteByUrlConditional(sampleSourceUrl, expectedRevision: 0),
        throwsA(isA<BookSourceConflictException>()),
      );
      expect(repo.revision, 1);
      expect(await repo.getByUrl(sampleSourceUrl), isNotNull);

      // 缺失 url：revision 匹配时返回 false 且不写盘、不递增。
      final beforeFile = File(sourcesPath).readAsStringSync();
      expect(
        await repo.deleteByUrlConditional(
          'https://example.test/missing',
          expectedRevision: 1,
        ),
        isFalse,
      );
      expect(repo.revision, 1);
      expect(File(sourcesPath).readAsStringSync(), beforeFile);

      expect(
        await repo.deleteByUrlConditional(sampleSourceUrl, expectedRevision: 1),
        isTrue,
      );
      expect(repo.revision, 2);

      final reopened = await openRepo();
      expect(reopened.revision, 2);
      expect(await reopened.getByUrl(sampleSourceUrl), isNull);
      expect(await reopened.getByUrl(sampleSourceUrlB), isNotNull);
    });

    test('同一 expectedRevision 的并发条件保存仅一个成功', () async {
      final repo = await openRepo();
      final a = BookSourceCodec.decode(fullSampleJson());
      final b = BookSourceCodec.decode(minimalSampleJson());

      Future<Object?> attempt(Future<void> future) async {
        try {
          await future;
          return 'ok';
        } on BookSourceConflictException catch (error) {
          return error;
        }
      }

      final results = await Future.wait<Object?>(<Future<Object?>>[
        attempt(repo.saveConditional(a, expectedRevision: 0)),
        attempt(repo.saveConditional(b, expectedRevision: 0)),
      ]);
      expect(results.where((r) => r == 'ok').length, 1);
      expect(results.whereType<BookSourceConflictException>().length, 1);
      expect(repo.revision, 1);
      expect((await repo.getAll()).length, 1);
    });
  });

  group('写失败不提前提交', () {
    test('覆盖已有书源写盘失败：抛错、内存/磁盘均保持旧状态，恢复后可重试', () async {
      var failWrites = false;
      final hooks = AtomicStoreHooks(
        writeFile: (file, contents) async {
          if (failWrites) {
            throw const FileSystemException('注入：写盘失败');
          }
          await file.writeAsString(contents, flush: true);
        },
      );
      final repo = await openRepo(hooks: hooks);
      await repo.importJson(jsonEncode(fullSampleJson()));
      expect(repo.revision, 1);
      final beforeFile = File(sourcesPath).readAsStringSync();

      failWrites = true;
      final next = BookSourceCodec.decode(minimalSampleJson());
      await expectLater(repo.save(next), throwsA(isA<FileSystemException>()));
      expect(repo.revision, 1);
      expect(await repo.getByUrl(sampleSourceUrlB), isNull);
      expect(File(sourcesPath).readAsStringSync(), beforeFile);

      await expectLater(
        repo.saveConditional(
          BookSourceCodec.decode(fullSampleJson()),
          expectedRevision: 1,
        ),
        throwsA(isA<FileSystemException>()),
      );
      await expectLater(
        repo.deleteByUrl(sampleSourceUrl),
        throwsA(isA<FileSystemException>()),
      );
      expect(repo.revision, 1);
      expect(await repo.getByUrl(sampleSourceUrl), isNotNull);

      final reopenedBefore = await openRepo();
      expect(reopenedBefore.revision, 1);
      expect(await reopenedBefore.getByUrl(sampleSourceUrl), isNotNull);
      expect(await reopenedBefore.getByUrl(sampleSourceUrlB), isNull);

      failWrites = false;
      await repo.save(next);
      expect(repo.revision, 2);
      final reopenedAfter = await openRepo();
      expect(reopenedAfter.revision, 2);
      expect(await reopenedAfter.getByUrl(sampleSourceUrlB), isNotNull);
    });

    test('首次导入写盘失败：不创建有效数据、revision 保持 0', () async {
      var failWrites = true;
      final repo = await openRepo(
        hooks: AtomicStoreHooks(
          writeFile: (file, contents) async {
            if (failWrites) {
              throw const FileSystemException('注入：写盘失败');
            }
            await file.writeAsString(contents, flush: true);
          },
        ),
      );

      await expectLater(
        repo.importJson(jsonEncode(fullSampleJson())),
        throwsA(isA<FileSystemException>()),
      );
      expect(repo.revision, 0);
      expect(await repo.getAll(), isEmpty);

      final reopened = await openRepo();
      expect(reopened.revision, 0);
      expect(await reopened.getAll(), isEmpty);

      failWrites = false;
      final result = await repo.importJson(jsonEncode(fullSampleJson()));
      expect(result.importedCount, 1);
      expect(repo.revision, 1);
      expect(await repo.getByUrl(sampleSourceUrl), isNotNull);
    });

    test('原子发布失败：旧文件不丢失，内存不提交', () async {
      var failPublish = false;
      final repo = await openRepo(
        hooks: AtomicStoreHooks(
          renameFile: (source, target) async {
            if (failPublish && target.path == sourcesPath) {
              throw const FileSystemException('注入：发布失败');
            }
            await source.rename(target.path);
          },
        ),
      );
      await repo.importJson(jsonEncode(fullSampleJson()));
      final beforeFile = File(sourcesPath).readAsStringSync();

      failPublish = true;
      await expectLater(
        repo.save(BookSourceCodec.decode(minimalSampleJson())),
        throwsA(isA<FileSystemException>()),
      );
      expect(repo.revision, 1);
      expect(await repo.getByUrl(sampleSourceUrlB), isNull);
      expect(File(sourcesPath).readAsStringSync(), beforeFile);

      final reopened = await openRepo();
      expect(reopened.revision, 1);
      expect(await reopened.getByUrl(sampleSourceUrl), isNotNull);
    });
  });

  group('commitBatch', () {
    test('一次提交完成 upsert + 删除，revision 只递增一次且重建后一致', () async {
      final repo = await openRepo();
      await repo.importJson(jsonEncode(fullSampleJson()));
      expect(repo.revision, 1);

      final result = await repo.commitBatch(
        upserts: <BookSource>[
          BookSourceCodec.decode(minimalSampleJson()),
          BookSourceCodec.decode(
            fullSampleJson(url: 'https://example.test/source/new'),
          ),
        ],
        deleteUrls: <String>[sampleSourceUrl],
      );
      expect(result.upserted, 2);
      expect(result.removed, 1);
      expect(repo.revision, 2);

      final reopened = await openRepo();
      expect(reopened.revision, 2);
      expect(await reopened.getByUrl(sampleSourceUrl), isNull);
      expect(await reopened.getByUrl(sampleSourceUrlB), isNotNull);
      expect(
        await reopened.getByUrl('https://example.test/source/new'),
        isNotNull,
      );
    });

    test('空批次不写盘不递增 revision；校验失败与写盘失败均不提交', () async {
      var failWrites = false;
      final repo = await openRepo(
        hooks: AtomicStoreHooks(
          writeFile: (file, contents) async {
            if (failWrites) {
              throw const FileSystemException('注入：写盘失败');
            }
            await file.writeAsString(contents, flush: true);
          },
        ),
      );
      final empty = await repo.commitBatch();
      expect(empty.upserted, 0);
      expect(empty.removed, 0);
      expect(repo.revision, 0);
      expect(File(sourcesPath).existsSync(), isFalse);

      await repo.importJson(jsonEncode(fullSampleJson()));
      final before = File(sourcesPath).readAsStringSync();

      await expectLater(
        repo.commitBatch(
          upserts: <BookSource>[
            BookSource.fromJson(<String, dynamic>{
              'bookSourceUrl': 'https://example.test/batch-bad',
              'bookSourceName': '坏源',
              'bookSourceType': 9,
            }),
          ],
        ),
        throwsA(isA<BookSourceValidationException>()),
      );
      failWrites = true;
      await expectLater(
        repo.commitBatch(
          upserts: <BookSource>[BookSourceCodec.decode(minimalSampleJson())],
          deleteUrls: <String>[sampleSourceUrl],
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(repo.revision, 1);
      expect(await repo.getByUrl(sampleSourceUrl), isNotNull);
      expect(await repo.getByUrl(sampleSourceUrlB), isNull);
      expect(File(sourcesPath).readAsStringSync(), before);
    });
  });
}
