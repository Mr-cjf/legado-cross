import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/source_http_client.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/parser/parser.dart';
import 'package:legado_cross/core/parser/verify_search_keywords.dart';
import 'package:legado_cross/core/persistence/atomic_json_store.dart';
import 'package:legado_cross/core/persistence/file_book_source_repository.dart';
import 'package:legado_cross/core/services/services.dart';
import 'package:legado_cross/services/agent/source_draft_service.dart';

import '../../core/parser/parser_test_support.dart';

const String _draftUrl = 'https://example.test';

BookSource _source({String url = _draftUrl, String name = '示例源'}) {
  return BookSource.fromJson(<String, dynamic>{
    'bookSourceUrl': url,
    'bookSourceName': name,
    'searchUrl': 'https://example.test/search?q={{key}}&page={{page}}',
    'ruleSearch': <String, dynamic>{
      'bookList': '.result',
      'name': 'h3@text',
      'author': '.author@text',
      'intro': '.intro@text',
      'bookUrl': 'h3@href',
      'coverUrl': 'img@src',
    },
    'exploreUrl': '[{"title":"玄幻","url":"/list/{{page}}.html"}]',
    'ruleExplore': <String, dynamic>{
      'bookList': '.item',
      'name': '.name@text',
      'bookUrl': '.link@href',
    },
    'ruleBookInfo': <String, dynamic>{
      'init': '.info',
      'name': 'h1@text',
      'author': '.author@text',
      'intro': '#intro@text',
      'coverUrl': 'img@src',
      'tocUrl': 'a.toc@href',
    },
    'ruleToc': <String, dynamic>{
      'chapterList': 'li.chapter',
      'chapterName': 'a@text',
      'chapterUrl': 'a@href',
    },
    'ruleContent': <String, dynamic>{
      'content': '#content@html',
      'title': 'h1@text',
    },
  });
}

RuleHandler _handler([Map<String, Object> overrides = const {}]) =>
    keyedRules(<String, Object>{
      '.result': <String>['item-1', 'item-2'],
      'h3@text': '示例书籍',
      '.author@text': '作者甲',
      'h3@href': '/book/1',
      'img@src': '/cover.jpg',
      '.item': <String>['item-1'],
      '.name@text': '发现书籍',
      '.link@href': '/book/2',
      '.info': 'detail-container',
      'h1@text': '详情书籍',
      '#intro@text': '这是一段简介',
      'a.toc@href': '/toc',
      'li.chapter': <String>['c1', 'c2'],
      'a@text': '第一章 起点',
      'a@href': '/chap/1',
      '#content@html': '这是正文内容。',
      ...overrides,
    });

Map<String, Object> _routes() => <String, Object>{
  'https://example.test/search?q=abc&page=1':
      '<html><body>search</body></html>',
  'https://example.test/list/1.html': '<html><body>explore</body></html>',
  'https://example.test/book/1': '<html><body>detail</body></html>',
  'https://example.test/toc': '<html><body>toc</body></html>',
  'https://example.test/chap/1': '<html><body>chapter</body></html>',
};

/// 可在测试中注入一次写盘失败的写文件钩子。
class _FlakyWrites {
  bool failNext = false;
  int failures = 0;

  Future<void> writeFile(File file, String contents) async {
    if (failNext) {
      failNext = false;
      failures += 1;
      throw FileSystemException('注入写盘失败', file.path);
    }
    await file.writeAsString(contents, flush: true);
  }
}

class _Harness {
  _Harness._(this.dir);

  final Directory dir;
  final _FlakyWrites flaky = _FlakyWrites();

  late AtomicJsonStore draftsStore;
  late AtomicJsonStore sourcesStore;
  late FileBookSourceRepository repository;
  late FakeSourceHttpClient http;
  late SourceDebugger debugger;
  late SourceDraftService service;

  Map<String, Object>? _routesOverride;
  Map<String, Object> _handlerOverrides = const {};
  String _searchKeyword = 'abc';
  Duration _timeout = const Duration(seconds: 5);
  bool _closed = false;

  String get draftsPath => '${dir.path}${Platform.pathSeparator}drafts.v1.json';
  String get sourcesPath =>
      '${dir.path}${Platform.pathSeparator}sources.v1.json';

  static Future<_Harness> open({
    Map<String, Object>? routes,
    Map<String, Object> handlerOverrides = const {},
    String searchKeyword = 'abc',
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final dir = await Directory.systemTemp.createTemp('legado_drafts_test_');
    final harness = _Harness._(dir)
      .._routesOverride = routes
      .._handlerOverrides = handlerOverrides
      .._searchKeyword = searchKeyword
      .._timeout = timeout;
    await harness._bootstrap();
    return harness;
  }

  Future<void> _bootstrap() async {
    draftsStore = AtomicJsonStore(
      draftsPath,
      hooks: AtomicStoreHooks(writeFile: flaky.writeFile),
    );
    sourcesStore = AtomicJsonStore(sourcesPath);
    repository = await FileBookSourceRepository.open(sourcesStore);
    http = FakeSourceHttpClient(_routesOverride ?? _routes());
    final parser = SourceParser(
      ruleEngine: FakeRuleEngine(_handler(_handlerOverrides)),
      httpClient: http,
    );
    debugger = SourceDebugger(
      repository: repository,
      parser: parser,
      defaultTimeout: _timeout,
    );
    service = await SourceDraftService.open(
      store: draftsStore,
      repository: repository,
      debugger: debugger,
      searchKeyword: _searchKeyword,
    );
    _closed = false;
  }

  /// 模拟重启：关闭当前服务（落盘）后以全新 store / repository / service 重新打开。
  Future<void> restart() async {
    if (!_closed) {
      await service.close();
      _closed = true;
    }
    await _bootstrap();
  }

  Future<void> closeService() async {
    if (!_closed) {
      await service.close();
      _closed = true;
    }
  }

  Future<void> seedFormal(BookSource source) async {
    await repository.commitConditional(
      expectedRevision: repository.revision,
      upserts: <BookSource>[source],
    );
  }

  Map<String, dynamic> readDraftsEnvelope() {
    return jsonDecode(File(draftsPath).readAsStringSync())
        as Map<String, dynamic>;
  }

  Future<void> dispose() async {
    try {
      await service.flush();
    } catch (_) {
      // 已关闭或注入失败场景忽略。
    }
    try {
      await draftsStore.close();
    } catch (_) {
      // 注入写失败会让 close 重抛首个写错误，测试收尾时忽略。
    }
    try {
      await sourcesStore.close();
    } catch (_) {}
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  }
}

Future<void> _expectOpenRejected(String content) async {
  final dir = await Directory.systemTemp.createTemp('legado_drafts_bad_');
  final draftsPath = '${dir.path}${Platform.pathSeparator}drafts.v1.json';
  final sourcesPath = '${dir.path}${Platform.pathSeparator}sources.v1.json';
  await File(draftsPath).writeAsString(content, flush: true);
  final draftsStore = AtomicJsonStore(draftsPath);
  final sourcesStore = AtomicJsonStore(sourcesPath);
  try {
    final repository = await FileBookSourceRepository.open(sourcesStore);
    final debugger = SourceDebugger(
      repository: repository,
      parser: SourceParser(
        ruleEngine: FakeRuleEngine(_handler()),
        httpClient: FakeSourceHttpClient(_routes()),
      ),
    );
    await expectLater(
      SourceDraftService.open(
        store: draftsStore,
        repository: repository,
        debugger: debugger,
      ),
      throwsA(isA<DraftStoreException>()),
    );
    expect(await File(draftsPath).readAsString(), content);
  } finally {
    await draftsStore.close();
    await sourcesStore.close();
    await dir.delete(recursive: true);
  }
}

void main() {
  group('SourceDraftService 打开与 CRUD', () {
    test('空启动：草案为空且不主动创建文件', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);

      expect(await h.service.list(), isEmpty);
      expect(await h.service.get('missing'), isNull);
      expect(File(h.draftsPath).existsSync(), isFalse);
    });

    test('createDraft 新建 revision=1 的 unverified 草案并写盘', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);

      final draft = await h.service.createDraft(_source());
      expect(draft.revision, 1);
      expect(draft.operation, DraftOperation.upsert);
      expect(draft.status, DraftStatus.unverified);
      expect(draft.applied, isFalse);
      expect(draft.verification, isNull);
      expect(draft.verifiedAgainstRevision, isNull);
      expect(draft.bookSourceUrl, _draftUrl);
      expect(draft.name, '示例源');
      expect(draft.candidate!.bookSourceName, '示例源');

      final envelope = h.readDraftsEnvelope();
      expect(envelope['schemaVersion'], 1);
      expect(envelope['revision'], 1);
      expect((envelope['drafts'] as List).length, 1);
      expect((await h.service.list()).single.id, draft.id);
    });

    test('createDraft 同 URL 等价修订：同 id、revision+1 并失效验证', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);

      final first = await h.service.createDraft(_source());
      final verified = await h.service.verifyDraft(first.id);
      expect(verified.status, DraftStatus.verified);

      final second = await h.service.createDraft(_source(name: '示例源 v2'));
      expect(second.id, first.id);
      expect(second.revision, 2);
      expect(second.name, '示例源 v2');
      expect(second.candidate!.bookSourceName, '示例源 v2');
      expect(second.status, DraftStatus.unverified);
      expect(second.verification, isNull);
      expect(second.verifiedAgainstRevision, isNull);
      expect(second.applied, isFalse);
      expect((await h.service.list()).length, 1);
    });

    test('createDraft 空 URL 抛 ArgumentError 且不写盘', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);

      await expectLater(
        h.service.createDraft(_source(url: '   ')),
        throwsA(isA<ArgumentError>()),
      );
      expect(await h.service.list(), isEmpty);
      expect(File(h.draftsPath).existsSync(), isFalse);
    });

    test('reviseDraft：revision+1 并清空验证与 applied', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);

      final created = await h.service.createDraft(_source());
      await h.service.verifyDraft(created.id);
      final revised = await h.service.reviseDraft(
        created.id,
        _source(name: '修订源'),
      );
      expect(revised.id, created.id);
      expect(revised.revision, 2);
      expect(revised.name, '修订源');
      expect(revised.status, DraftStatus.unverified);
      expect(revised.verification, isNull);
      expect(revised.verifiedAgainstRevision, isNull);
      expect(revised.applied, isFalse);
      expect((await h.service.get(created.id))!.revision, 2);
    });

    test('reviseDraft / reviseDeleteDraft / verifyDraft 对不存在 id 抛 DraftNotFoundException', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);

      await expectLater(
        h.service.reviseDraft('missing', _source()),
        throwsA(isA<DraftNotFoundException>()),
      );
      await expectLater(
        h.service.reviseDeleteDraft('missing'),
        throwsA(isA<DraftNotFoundException>()),
      );
      await expectLater(
        h.service.verifyDraft('missing'),
        throwsA(isA<DraftNotFoundException>()),
      );
      await expectLater(
        h.service.confirm('missing', expectedRevision: 1),
        throwsA(isA<DraftNotFoundException>()),
      );
    });

    test('reviseDraft 可用于把 delete 草案改为 upsert 草案', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);

      final del = await h.service.createDeleteDraft(_draftUrl);
      expect(del.operation, DraftOperation.delete);
      final upsert = await h.service.reviseDraft(del.id, _source());
      expect(upsert.operation, DraftOperation.upsert);
      expect(upsert.candidate, isNotNull);
      expect(upsert.revision, 2);
    });

    test('createDeleteDraft：candidate 为空，名称取自正式源（不存在则为空串）', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);

      final missing = await h.service.createDeleteDraft('https://absent.test');
      expect(missing.operation, DraftOperation.delete);
      expect(missing.candidate, isNull);
      expect(missing.name, '');
      expect(missing.status, DraftStatus.unverified);

      await h.seedFormal(_source(name: '正式源'));
      final existing = await h.service.createDeleteDraft(_draftUrl);
      expect(existing.operation, DraftOperation.delete);
      expect(existing.candidate, isNull);
      expect(existing.name, '正式源');
      expect(existing.revision, 1);
    });

    test('createDeleteDraft 同 URL 修订与 reviseDeleteDraft 递增 revision', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);

      final first = await h.service.createDeleteDraft(_draftUrl);
      final second = await h.service.createDeleteDraft(_draftUrl);
      expect(second.id, first.id);
      expect(second.revision, 2);

      final third = await h.service.reviseDeleteDraft(first.id);
      expect(third.id, first.id);
      expect(third.revision, 3);
      expect(third.operation, DraftOperation.delete);
      expect(third.candidate, isNull);
      expect((await h.service.list()).length, 1);
    });

    test('createDeleteDraft 可接管同 URL 已有 upsert 草案', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);

      final upsert = await h.service.createDraft(_source());
      final del = await h.service.createDeleteDraft(_draftUrl);
      expect(del.id, upsert.id);
      expect(del.revision, 2);
      expect(del.operation, DraftOperation.delete);
      expect(del.candidate, isNull);
    });

    test('草案 JSON 往返且忽略未知字段', () {
      final source = _source();
      final draft = SourceDraft(
        id: 'draft-1',
        bookSourceUrl: _draftUrl,
        name: '示例源',
        operation: DraftOperation.upsert,
        revision: 1,
        candidate: source,
        status: DraftStatus.unverified,
        createdAt: DateTime.utc(2026, 12, 23, 10),
        updatedAt: DateTime.utc(2026, 12, 23, 11),
      );
      final raw = draft.toJson()
        ..['unknownField'] = 'ignored'
        ..['candidate'] = <String, dynamic>{
          ...source.toJson(),
          'futureField': <String, dynamic>{'x': 1},
        };
      final restored = SourceDraft.fromJson(raw);
      expect(restored.id, 'draft-1');
      expect(restored.operation, DraftOperation.upsert);
      expect(restored.status, DraftStatus.unverified);
      expect(restored.candidate!.bookSourceUrl, _draftUrl);
      expect(restored.createdAt, DateTime.utc(2026, 12, 23, 10));
      expect(restored.toJson().containsKey('unknownField'), isFalse);

      expect(
        () => SourceDraft.fromJson(raw..['operation'] = 'unknown-operation'),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('SourceDraftService 验证', () {
    test('verifyDraft upsert 成功：记录 verifiedAgainstRevision 且不写正式库', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);

      final draft = await h.service.createDraft(_source());
      final verified = await h.service.verifyDraft(draft.id);

      expect(verified.status, DraftStatus.verified);
      expect(verified.verifiedAgainstRevision, 0);
      expect(verified.lastError, isNull);
      final verification = verified.verification!;
      expect(verification.verified, isTrue);
      expect(verification.stages.map((s) => s.stage).toList(), <String>[
        'search',
        'bookInfo',
        'toc',
        'content',
      ]);
      expect(verification.stages.every((s) => s.ok), isTrue);

      expect(h.repository.revision, 0);
      expect(await h.repository.getAll(), isEmpty);
    });

    test('verifyDraft upsert 失败：status=failed、无 verifiedAgainstRevision、记录 lastError', () async {
      final h = await _Harness.open(
        handlerOverrides: <String, Object>{'#content@html': ''},
      );
      addTearDown(h.dispose);

      final draft = await h.service.createDraft(_source());
      final failed = await h.service.verifyDraft(draft.id);

      expect(failed.status, DraftStatus.failed);
      expect(failed.verifiedAgainstRevision, isNull);
      expect(failed.lastError, isNotNull);
      expect(failed.lastError, contains('content'));
      expect(failed.verification!.verified, isFalse);
      expect(h.http.requests, isNotEmpty);
    });

    test('未显式配置关键词时由校验路径从词表取词并记录在搜索阶段文案', () async {
      final h = await _Harness.open(searchKeyword: '');
      addTearDown(h.dispose);

      final draft = await h.service.createDraft(_source());
      final verified = await h.service.verifyDraft(draft.id);

      final searchStage = verified.verification!.stages.firstWhere(
        (stage) => stage.stage == 'search',
      );
      // 默认不显式指定关键词：实际关键词来自词表，并记录在搜索阶段文案中。
      final matched = RegExp(r'搜索关键词：(.+)$').firstMatch(searchStage.message);
      expect(matched, isNotNull);
      expect(kVerifySearchKeywords, contains(matched!.group(1)));
    });

    test('失败草案修订后回到 unverified 并清空失败信息', () async {
      final h = await _Harness.open(
        handlerOverrides: <String, Object>{'#content@html': ''},
      );
      addTearDown(h.dispose);

      final draft = await h.service.createDraft(_source());
      await h.service.verifyDraft(draft.id);
      final revised = await h.service.reviseDraft(draft.id, _source());
      expect(revised.status, DraftStatus.unverified);
      expect(revised.lastError, isNull);
      expect(revised.verification, isNull);
    });

    test('verifyDraft delete 目标存在：verified 且记录存在与当前仓库 revision', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);

      await h.seedFormal(_source(name: '正式源'));
      final draft = await h.service.createDeleteDraft(_draftUrl);
      final verified = await h.service.verifyDraft(draft.id);

      expect(verified.status, DraftStatus.verified);
      expect(verified.verifiedAgainstRevision, 1);
      expect(verified.verification!.verified, isTrue);
      expect(verified.verification!.stages.single.stage, 'delete');
      expect(verified.verification!.stages.single.message, contains('存在'));
      expect(await h.repository.getByUrl(_draftUrl), isNotNull);
      expect(h.repository.revision, 1);
    });

    test('verifyDraft delete 目标不存在：仍 verified 且提示不存在', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);

      final draft = await h.service.createDeleteDraft(_draftUrl);
      final verified = await h.service.verifyDraft(draft.id);

      expect(verified.status, DraftStatus.verified);
      expect(verified.verifiedAgainstRevision, 0);
      expect(verified.verification!.stages.single.message, contains('不存在'));
    });

    test('重申验证失败时不再保留旧的 verifiedAgainstRevision', () async {
      final h = await _Harness.open(
        handlerOverrides: <String, Object>{'#content@html': ''},
      );
      addTearDown(h.dispose);

      final draft = await h.service.createDraft(_source());
      final first = await h.service.verifyDraft(draft.id);
      final second = await h.service.verifyDraft(draft.id);
      expect(first.status, DraftStatus.failed);
      expect(second.status, DraftStatus.failed);
      expect(second.verifiedAgainstRevision, isNull);
    });
  });

  group('SourceDraftService 确认', () {
    test('confirm upsert 成功：仓库写入并持久化 applied', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);

      final draft = await h.service.createDraft(_source());
      await h.service.verifyDraft(draft.id);
      final result = await h.service.confirm(draft.id, expectedRevision: 1);

      expect(result.applied, isTrue);
      expect(result.alreadyApplied, isFalse);
      expect(result.repositoryRevision, 1);
      expect(result.message, contains('保存'));

      final saved = await h.repository.getByUrl(_draftUrl);
      expect(saved, isNotNull);
      expect(saved!.bookSourceName, '示例源');
      expect(h.repository.revision, 1);

      final applied = await h.service.get(draft.id);
      expect(applied!.applied, isTrue);
      expect(applied.status, DraftStatus.applied);
      final envelope = h.readDraftsEnvelope();
      final storedDraft = (envelope['drafts'] as List).single as Map;
      expect(storedDraft['applied'], isTrue);
      expect(storedDraft['status'], 'applied');
    });

    test('confirm upsert 覆盖已有正式源（CAS 以验证时仓库 revision 为基线）', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);

      await h.seedFormal(_source(name: '旧版'));
      final draft = await h.service.createDraft(_source(name: '新版'));
      final verified = await h.service.verifyDraft(draft.id);
      expect(verified.verifiedAgainstRevision, 1);

      final result = await h.service.confirm(draft.id, expectedRevision: 1);
      expect(result.alreadyApplied, isFalse);
      expect(result.repositoryRevision, 2);
      expect((await h.repository.getByUrl(_draftUrl))!.bookSourceName, '新版');
    });

    test('confirm delete 成功：目标从正式库移除', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);

      await h.seedFormal(_source(name: '正式源'));
      final draft = await h.service.createDeleteDraft(_draftUrl);
      await h.service.verifyDraft(draft.id);
      final result = await h.service.confirm(draft.id, expectedRevision: 1);

      expect(result.applied, isTrue);
      expect(result.alreadyApplied, isFalse);
      expect(result.repositoryRevision, 2);
      expect(result.message, contains('删除'));
      expect(await h.repository.getByUrl(_draftUrl), isNull);
      final applied = await h.service.get(draft.id);
      expect(applied!.applied, isTrue);
      expect(applied.status, DraftStatus.applied);
    });

    test('未验证草案 confirm 抛 DraftNotVerifiedException 且不写库', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);

      final draft = await h.service.createDraft(_source());
      await expectLater(
        h.service.confirm(draft.id, expectedRevision: 1),
        throwsA(isA<DraftNotVerifiedException>()),
      );
      expect(h.repository.revision, 0);
      expect(await h.repository.getAll(), isEmpty);
      expect((await h.service.get(draft.id))!.status, DraftStatus.unverified);
    });

    test('失败草案 confirm 抛 DraftNotVerifiedException', () async {
      final h = await _Harness.open(
        handlerOverrides: <String, Object>{'#content@html': ''},
      );
      addTearDown(h.dispose);

      final draft = await h.service.createDraft(_source());
      await h.service.verifyDraft(draft.id);
      await expectLater(
        h.service.confirm(draft.id, expectedRevision: 1),
        throwsA(isA<DraftNotVerifiedException>()),
      );
      expect(h.repository.revision, 0);
    });

    test(
      'expectedRevision 与草案 revision 不符：抛 DraftRevisionConflictException',
      () async {
        final h = await _Harness.open();
        addTearDown(h.dispose);

        final draft = await h.service.createDraft(_source());
        await h.service.verifyDraft(draft.id);
        await expectLater(
          h.service.confirm(draft.id, expectedRevision: 99),
          throwsA(
            isA<DraftRevisionConflictException>()
                .having((e) => e.expectedRevision, 'expectedRevision', 99)
                .having((e) => e.actualRevision, 'actualRevision', 1),
          ),
        );
        expect(h.repository.revision, 0);
        expect((await h.service.get(draft.id))!.status, DraftStatus.verified);
      },
    );

    test('验证后正式库被外部修改：置 stale 抛 DraftStaleException 且不写库', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);

      final draft = await h.service.createDraft(_source());
      final verified = await h.service.verifyDraft(draft.id);
      expect(verified.verifiedAgainstRevision, 0);

      await h.seedFormal(_source(url: 'https://other.test', name: '外部源'));
      expect(h.repository.revision, 1);

      await expectLater(
        h.service.confirm(draft.id, expectedRevision: 1),
        throwsA(
          isA<DraftStaleException>()
              .having((e) => e.verifiedAgainstRevision, 'verified', 0)
              .having((e) => e.currentRepositoryRevision, 'current', 1),
        ),
      );
      final stale = await h.service.get(draft.id);
      expect(stale!.status, DraftStatus.stale);
      expect(stale.applied, isFalse);
      expect(stale.lastError, contains('重新验证'));
      // 仓库中只有外部源，候选未被写入。
      expect(await h.repository.getByUrl(_draftUrl), isNull);
      expect(h.repository.revision, 1);

      // stale 后再次 confirm 被拒绝（需重新验证）。
      await expectLater(
        h.service.confirm(draft.id, expectedRevision: 1),
        throwsA(isA<DraftNotVerifiedException>()),
      );
    });

    test('stale 草案重新验证后可成功确认', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);

      final draft = await h.service.createDraft(_source());
      await h.service.verifyDraft(draft.id);
      await h.seedFormal(_source(url: 'https://other.test', name: '外部源'));
      await expectLater(
        h.service.confirm(draft.id, expectedRevision: 1),
        throwsA(isA<DraftStaleException>()),
      );

      final reverified = await h.service.verifyDraft(draft.id);
      expect(reverified.status, DraftStatus.verified);
      expect(reverified.verifiedAgainstRevision, 1);
      // 以新基线 upsert，同时保留外部源。
      final result = await h.service.confirm(draft.id, expectedRevision: 1);
      expect(result.applied, isTrue);
      expect(result.alreadyApplied, isFalse);
      expect(result.repositoryRevision, 2);
      expect((await h.repository.getAll()).length, 2);
    });

    test('applied 幂等：二次 confirm 不写库、不重写草案文件', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);

      final draft = await h.service.createDraft(_source());
      await h.service.verifyDraft(draft.id);
      await h.service.confirm(draft.id, expectedRevision: 1);
      final envelopeBefore = h.readDraftsEnvelope();

      final again = await h.service.confirm(draft.id, expectedRevision: 1);
      expect(again.applied, isTrue);
      expect(again.alreadyApplied, isTrue);
      expect(again.repositoryRevision, 1);
      expect(h.repository.revision, 1);
      expect((await h.repository.getAll()).length, 1);
      final envelopeAfter = h.readDraftsEnvelope();
      expect(envelopeAfter['revision'], envelopeBefore['revision']);
    });

    test('applied 后修订草案：revision+1 并重新进入 unverified', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);

      final draft = await h.service.createDraft(_source());
      await h.service.verifyDraft(draft.id);
      await h.service.confirm(draft.id, expectedRevision: 1);

      final revised = await h.service.reviseDraft(
        draft.id,
        _source(name: '第二版'),
      );
      expect(revised.revision, 2);
      expect(revised.applied, isFalse);
      expect(revised.status, DraftStatus.unverified);
    });

    test('草案 applied 落盘失败后重试：仓库已提交，自愈补记不再二次写库', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);

      final draft = await h.service.createDraft(_source());
      await h.service.verifyDraft(draft.id);

      h.flaky.failNext = true;
      await expectLater(
        h.service.confirm(draft.id, expectedRevision: 1),
        throwsA(isA<FileSystemException>()),
      );
      expect(h.flaky.failures, 1);
      // 仓库写入已成功，但草案 applied 尚未落盘。
      expect(h.repository.revision, 1);
      expect((await h.repository.getByUrl(_draftUrl))!.bookSourceName, '示例源');
      final stillVerified = await h.service.get(draft.id);
      expect(stillVerified!.applied, isFalse);
      expect(stillVerified.status, DraftStatus.verified);

      // 重试 confirm：识别仓库已应用并补记 applied，不再调用仓库 CAS。
      final healed = await h.service.confirm(draft.id, expectedRevision: 1);
      expect(healed.applied, isTrue);
      expect(healed.alreadyApplied, isTrue);
      expect(healed.repositoryRevision, 1);
      expect(h.repository.revision, 1);
      expect((await h.repository.getAll()).length, 1);

      final drained = await h.service.get(draft.id);
      expect(drained!.applied, isTrue);
      expect(drained.status, DraftStatus.applied);
      final storedDraft =
          (h.readDraftsEnvelope()['drafts'] as List).single as Map;
      expect(storedDraft['applied'], isTrue);
    });

    test('外部修改使 revision 变为 verified+1 且内容恰与候选一致时自愈（不重复写库）', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);

      final draft = await h.service.createDraft(_source());
      await h.service.verifyDraft(draft.id);
      // 模拟“仓库已提交但草案 applied 落盘前崩溃”的现场：外部以同样内容提交一次。
      await h.seedFormal(_source());
      expect(h.repository.revision, 1);

      final healed = await h.service.confirm(draft.id, expectedRevision: 1);
      expect(healed.applied, isTrue);
      expect(healed.alreadyApplied, isTrue);
      expect(h.repository.revision, 1);
      final stored = await h.service.get(draft.id);
      expect(stored!.applied, isTrue);
      expect(stored.status, DraftStatus.applied);
    });
  });

  group('SourceDraftService 同址异名兼容保护', () {
    // 同址异名 B：内部键为非 URL 的来源键。
    BookSource sameUrlB({String name = '同址源 B'}) {
      return _source(name: name).copyWith(
        sourceKey: BookSource.allocateSourceKey(_draftUrl, name, <String>[
          _draftUrl,
        ]),
      );
    }

    test('多条同址：upsert 草案创建即被拒绝，草案存储与正式库均不改动', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);
      await h.seedFormal(_source(name: '主源 A'));
      await h.seedFormal(sameUrlB());
      expect(h.repository.revision, 2);
      expect(sameUrlB().sourceKey, isNot(_draftUrl));

      await expectLater(
        h.service.createDraft(_source(name: '同址源 B 更新')),
        throwsA(
          isA<DraftConflictException>()
              .having(
                (e) => e.kind,
                'kind',
                DraftConflictKind.ambiguousSource,
              )
              .having((e) => e.message, 'message', contains('该地址对应多个书源')),
        ),
      );
      expect(await h.service.list(), isEmpty);
      expect(File(h.draftsPath).existsSync(), isFalse);
      expect(h.repository.revision, 2);
      final all = await h.repository.getAll();
      expect(all.length, 2);
      expect(
        (await h.repository.getBySourceKey(_draftUrl))!.bookSourceName,
        '主源 A',
      );
      expect(
        (await h.repository.getBySourceKey(sameUrlB().sourceKey))!
            .bookSourceName,
        '同址源 B',
      );
    });

    test('多条同址：已验证旧草案确认被拦，不覆盖主项', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);
      await h.seedFormal(_source(name: '主源 A'));

      final draft = await h.service.createDraft(_source(name: '同址源 B 更新'));
      final verified = await h.service.verifyDraft(draft.id);
      expect(verified.status, DraftStatus.verified);
      expect(verified.verifiedAgainstRevision, 1);

      // 验证后外部新增同址兄弟：此时 URL 命中多条，旧草案也无法确定目标。
      await h.seedFormal(sameUrlB());
      expect(h.repository.revision, 2);

      await expectLater(
        h.service.confirm(draft.id, expectedRevision: 1),
        throwsA(isA<DraftNotVerifiedException>()),
      );
      final failed = await h.service.get(draft.id);
      expect(failed!.status, DraftStatus.failed);
      expect(failed.applied, isFalse);
      expect(failed.lastError, contains('该地址对应多个书源'));
      expect(h.repository.revision, 2);
      expect(
        (await h.repository.getBySourceKey(_draftUrl))!.bookSourceName,
        '主源 A',
      );
      expect(
        (await h.repository.getBySourceKey(sameUrlB().sourceKey))!
            .bookSourceName,
        '同址源 B',
      );
    });

    test('多条同址：delete 草案创建即被拒绝，不产生草案也不删任何书源', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);
      await h.seedFormal(_source(name: '主源 A'));
      await h.seedFormal(sameUrlB());

      await expectLater(
        h.service.createDeleteDraft(_draftUrl),
        throwsA(
          isA<DraftConflictException>()
              .having(
                (e) => e.kind,
                'kind',
                DraftConflictKind.ambiguousSource,
              )
              .having((e) => e.message, 'message', contains('该地址对应多个书源')),
        ),
      );
      expect(await h.service.list(), isEmpty);
      expect(File(h.draftsPath).existsSync(), isFalse);
      expect(h.repository.revision, 2);
      final all = await h.repository.getAll();
      expect(all.length, 2);
      expect(await h.repository.getByUrl(_draftUrl), isNotNull);
    });

    test('多条同址：已验证旧删除草案确认被拦，不误删主项或兄弟', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);
      await h.seedFormal(_source(name: '主源 A'));

      final draft = await h.service.createDeleteDraft(_draftUrl);
      final verified = await h.service.verifyDraft(draft.id);
      expect(verified.status, DraftStatus.verified);

      await h.seedFormal(sameUrlB());
      expect(h.repository.revision, 2);

      await expectLater(
        h.service.confirm(draft.id, expectedRevision: 1),
        throwsA(isA<DraftNotVerifiedException>()),
      );
      final failed = await h.service.get(draft.id);
      expect(failed!.status, DraftStatus.failed);
      expect(failed.lastError, contains('该地址对应多个书源'));
      expect(h.repository.revision, 2);
      expect(
        (await h.repository.getBySourceKey(_draftUrl))!.bookSourceName,
        '主源 A',
      );
      expect(
        (await h.repository.getBySourceKey(sameUrlB().sourceKey))!
            .bookSourceName,
        '同址源 B',
      );
    });

    test('仅剩同址非 URL 内部键 B：upsert 在 B 原键提交，不制造副本', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);
      final b = sameUrlB();
      await h.seedFormal(b);
      expect(h.repository.revision, 1);

      final draft = await h.service.createDraft(_source(name: '同址源 B 更新'));
      final verified = await h.service.verifyDraft(draft.id);
      expect(verified.status, DraftStatus.verified);
      expect(verified.verifiedAgainstRevision, 1);

      final result = await h.service.confirm(draft.id, expectedRevision: 1);
      expect(result.applied, isTrue);
      expect(h.repository.revision, 2);

      final all = await h.repository.getAll();
      expect(all.length, 1);
      expect(all.single.sourceKey, b.sourceKey);
      expect(all.single.bookSourceName, '同址源 B 更新');
      expect(await h.repository.getBySourceKey(_draftUrl), isNull);
    });

    test('仅剩同址非 URL 内部键 B：delete 精确删除该键并保留并发校验', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);
      final b = sameUrlB();
      await h.seedFormal(b);
      await h.seedFormal(_source(url: 'https://other.test', name: '其他源'));
      expect(h.repository.revision, 2);

      final draft = await h.service.createDeleteDraft(_draftUrl);
      final verified = await h.service.verifyDraft(draft.id);
      expect(verified.status, DraftStatus.verified);
      expect(verified.verifiedAgainstRevision, 2);

      // 验证后外部变化：确认被并发校验拦下（stale），不删除 B。
      await h.seedFormal(_source(url: 'https://other2.test', name: '外部源'));
      expect(h.repository.revision, 3);
      await expectLater(
        h.service.confirm(draft.id, expectedRevision: 1),
        throwsA(isA<DraftStaleException>()),
      );
      expect(await h.repository.getBySourceKey(b.sourceKey), isNotNull);
      expect(h.repository.revision, 3);

      // 重新验证后确认：精确删除 B 原键，其他书源保留。
      final reverified = await h.service.verifyDraft(draft.id);
      expect(reverified.status, DraftStatus.verified);
      final result = await h.service.confirm(draft.id, expectedRevision: 1);
      expect(result.applied, isTrue);
      expect(await h.repository.getBySourceKey(b.sourceKey), isNull);
      final all = await h.repository.getAll();
      expect(all.length, 2);
      expect(all.any((s) => s.bookSourceUrl == _draftUrl), isFalse);
      expect(
        await h.repository.getBySourceKey('https://other.test'),
        isNotNull,
      );
      expect(
        await h.repository.getBySourceKey('https://other2.test'),
        isNotNull,
      );
    });
  });

  group('SourceDraftService 取消与生命周期', () {
    test('cancel 删除草案并落盘；重复 cancel 与不存在 id 幂等', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);

      final draft = await h.service.createDraft(_source());
      await h.service.cancel(draft.id);
      expect(await h.service.get(draft.id), isNull);
      expect(await h.service.list(), isEmpty);
      expect((h.readDraftsEnvelope()['drafts'] as List), isEmpty);

      await h.service.cancel(draft.id);
      await h.service.cancel('never-existed');
      expect(await h.service.list(), isEmpty);
    });

    test('已应用草案不可取消：cancel 抛 StateError 且草案保留', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);

      final draft = await h.service.createDraft(_source());
      await h.service.verifyDraft(draft.id);
      await h.service.confirm(draft.id, expectedRevision: 1);

      await expectLater(h.service.cancel(draft.id), throwsA(isA<StateError>()));
      final kept = await h.service.get(draft.id);
      expect(kept, isNotNull);
      expect(kept!.applied, isTrue);
    });

    test('restart 后 verified → stale：验证快照保留但需重新验证', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);

      final draft = await h.service.createDraft(_source());
      final verified = await h.service.verifyDraft(draft.id);
      expect(verified.status, DraftStatus.verified);

      await h.restart();
      final restored = await h.service.get(draft.id);
      expect(restored, isNotNull);
      expect(restored!.status, DraftStatus.stale);
      expect(restored.applied, isFalse);
      expect(restored.verifiedAgainstRevision, 0);
      expect(restored.verification!.verified, isTrue);
      expect(restored.candidate!.bookSourceUrl, _draftUrl);
      expect(restored.verification!.stages.length, 4);

      await expectLater(
        h.service.confirm(draft.id, expectedRevision: 1),
        throwsA(isA<DraftNotVerifiedException>()),
      );
      expect(h.repository.revision, 0);
    });

    test('restart 后 applied 保留：confirm 幂等不再写库', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);

      final draft = await h.service.createDraft(_source());
      await h.service.verifyDraft(draft.id);
      final confirmed = await h.service.confirm(draft.id, expectedRevision: 1);
      expect(confirmed.alreadyApplied, isFalse);
      expect(h.repository.revision, 1);

      await h.restart();
      final restored = await h.service.get(draft.id);
      expect(restored!.applied, isTrue);
      expect(restored.status, DraftStatus.applied);

      final again = await h.service.confirm(draft.id, expectedRevision: 1);
      expect(again.alreadyApplied, isTrue);
      expect(again.repositoryRevision, 1);
      expect(h.repository.revision, 1);
      expect((await h.service.get(draft.id))!.status, DraftStatus.applied);
    });

    test('restart 保留未验证与失败草案（失败状态与原因不变）', () async {
      final h = await _Harness.open(
        handlerOverrides: <String, Object>{'#content@html': ''},
      );
      addTearDown(h.dispose);

      final pending = await h.service.createDraft(
        _source(url: 'https://pending.test', name: '待验证源'),
      );
      final failed = await h.service.createDraft(
        _source(url: 'https://failed.test', name: '失败源'),
      );
      await h.service.verifyDraft(failed.id);

      await h.restart();
      final pendingAfter = await h.service.get(pending.id);
      expect(pendingAfter!.status, DraftStatus.unverified);
      expect(pendingAfter.candidate!.bookSourceName, '待验证源');

      final failedAfter = await h.service.get(failed.id);
      expect(failedAfter!.status, DraftStatus.failed);
      expect(failedAfter.lastError, contains('content'));
      expect(failedAfter.verification!.verified, isFalse);
      expect((await h.service.list()).length, 2);
    });

    test('close 落盘后拒绝后续操作；flush 保留草案并递增 envelope revision', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);

      await h.service.createDraft(_source());
      final before = h.readDraftsEnvelope()['revision'] as int;
      await h.service.flush();
      final after = h.readDraftsEnvelope()['revision'] as int;
      expect(after, before + 1);
      expect((await h.service.list()).length, 1);

      await h.closeService();
      expect((h.readDraftsEnvelope()['revision'] as int) >= after, isTrue);
      expect((h.readDraftsEnvelope()['drafts'] as List).length, 1);
      await expectLater(h.service.list(), throwsA(isA<StateError>()));
    });

    test('close 在写盘失败时上抛错误并保持可继续操作', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);

      final draft = await h.service.createDraft(_source());
      h.flaky.failNext = true;
      await expectLater(h.service.close(), throwsA(isA<FileSystemException>()));
      // close 失败后服务仍打开，可继续查询与修订。
      expect((await h.service.get(draft.id))!.id, draft.id);
      await h.closeService();
    });

    test('坏 drafts envelope 拒绝打开且原文件字节不变', () async {
      await _expectOpenRejected(
        '{"schemaVersion":99,"revision":1,"drafts":[]}',
      );
      await _expectOpenRejected('{"schemaVersion":1,"revision":1,"drafts":{}}');
      await _expectOpenRejected(
        '{"schemaVersion":1,"revision":1,"drafts":[{"id":"x"}]}',
      );
      await _expectOpenRejected('{}');
      await _expectOpenRejected(
        '{"schemaVersion":"1","revision":1,"drafts":[]}',
      );
      await _expectOpenRejected('not json at all');
    });
  });

  group('SourceDraftService 并发与深拷贝', () {
    test('并发 createDraft 不同 URL：串行落盘、全部保留且 id 唯一', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);

      final drafts = await Future.wait(<Future<SourceDraft>>[
        for (var i = 0; i < 5; i++)
          h.service.createDraft(
            _source(url: 'https://example.test/s$i', name: '源$i'),
          ),
      ]);
      final ids = drafts.map((d) => d.id).toSet();
      expect(ids.length, 5);
      expect(drafts.every((d) => d.revision == 1), isTrue);

      final listed = await h.service.list();
      expect(listed.length, 5);
      expect(listed.map((d) => d.id).toSet(), ids);
      final envelope = h.readDraftsEnvelope();
      expect((envelope['drafts'] as List).length, 5);
      expect(envelope['revision'], 5);
    });

    test('并发 createDraft 同 URL：合并为同一草案并串行递增 revision', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);

      final results = await Future.wait(<Future<SourceDraft>>[
        h.service.createDraft(_source(name: '并发 A')),
        h.service.createDraft(_source(name: '并发 B')),
      ]);
      expect(results[0].id, results[1].id);
      final revisions = results.map((d) => d.revision).toList()..sort();
      expect(revisions, <int>[1, 2]);
      expect((await h.service.list()).length, 1);
      expect((h.readDraftsEnvelope()['drafts'] as List).length, 1);
    });

    test('深拷贝：修改传入书源的可变 extra 或返回的草案不影响已存草案', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);

      final mutableExtra = <String, dynamic>{'futureField': 'v1'};
      final source = BookSource(
        bookSourceUrl: _draftUrl,
        bookSourceName: '示例源',
        extra: mutableExtra,
      );
      final created = await h.service.createDraft(source);
      mutableExtra['injectedFromSource'] = 'bad';
      mutableExtra['futureField'] = 'mutated';

      final fetched = await h.service.get(created.id);
      expect(fetched, isNot(same(created)));
      expect(fetched!.candidate, isNot(same(created.candidate)));
      expect(fetched.candidate!.extra['futureField'], 'v1');
      expect(
        fetched.candidate!.extra.containsKey('injectedFromSource'),
        isFalse,
      );
      expect(fetched.candidate!.bookSourceName, '示例源');

      // 再次读取仍是新的独立实例，内容与首次读取一致。
      final again = await h.service.get(created.id);
      expect(again, isNot(same(fetched)));
      expect(again!.candidate, isNot(same(fetched.candidate)));
      expect(again.candidate!.extra['futureField'], 'v1');
      expect(
        (await h.service.list()).single.candidate!.extra['futureField'],
        'v1',
      );
    });
  });

  group('SourceDraftService 读路径不阻塞与验证取消', () {
    Future<_ReadPathHarness> openReadPath({
      bool gated = true,
      void Function(String url)? onRequest,
    }) async {
      final dir = await Directory.systemTemp.createTemp('legado_draft_read_');
      final sep = Platform.pathSeparator;
      final draftsPath = '${dir.path}${sep}drafts.v1.json';
      final draftsStore = AtomicJsonStore(draftsPath);
      final sourcesStore = AtomicJsonStore('${dir.path}${sep}sources.v1.json');
      final repository = await FileBookSourceRepository.open(sourcesStore);
      final http = _GatedDraftHttp(_routes(), gated: gated)
        ..onRequest = onRequest;
      final debugger = SourceDebugger(
        repository: repository,
        parser: SourceParser(
          ruleEngine: FakeRuleEngine(_handler()),
          httpClient: http,
        ),
        defaultTimeout: const Duration(seconds: 5),
      );
      final service = await SourceDraftService.open(
        store: draftsStore,
        repository: repository,
        debugger: debugger,
        searchKeyword: 'abc',
      );
      final harness = _ReadPathHarness._(
        dir,
        draftsPath,
        draftsStore,
        sourcesStore,
        service,
        http,
      );
      return harness;
    }

    test('验证进行中 list()/get() 立即返回快照，不等待长验证；验证仍可正常完成', () async {
      final h = await openReadPath();
      addTearDown(h.dispose);

      final draft = await h.service.createDraft(_source());
      final pending = h.service.verifyDraft(draft.id);
      await _waitUntil(() => h.http.requests.isNotEmpty);

      // 验证被闸门阻塞在搜索阶段；只读路径必须立即返回。
      final listed = await h.service.list().timeout(const Duration(seconds: 1));
      expect(listed.single.id, draft.id);
      expect(listed.single.status, DraftStatus.unverified);
      final fetched = await h.service
          .get(draft.id)
          .timeout(const Duration(seconds: 1));
      expect(fetched!.id, draft.id);
      expect(fetched.verification, isNull);
      expect(await h.service.get('missing'), isNull);

      h.http.gate.complete();
      final verified = await pending;
      expect(verified.status, DraftStatus.verified);
      expect((await h.service.get(draft.id))!.status, DraftStatus.verified);
    });

    test('isCancelled 在 search 完成后置 true：中止后续阶段、草案保持原状态并抛取消异常', () async {
      var cancelled = false;
      final h = await openReadPath(
        gated: false,
        onRequest: (url) {
          if (url.contains('/search')) cancelled = true;
        },
      );
      addTearDown(h.dispose);

      final draft = await h.service.createDraft(_source());
      final before = File(h.draftsPath).readAsStringSync();

      await expectLater(
        h.service.verifyDraft(draft.id, isCancelled: () => cancelled),
        throwsA(isA<DraftVerificationCancelledException>()),
      );
      // 只执行了搜索阶段，未继续详情/目录/正文。
      expect(h.http.requests, hasLength(1));
      expect(h.http.requests.single, contains('/search'));

      final after = await h.service.get(draft.id);
      expect(after!.status, DraftStatus.unverified);
      expect(after.verification, isNull);
      expect(after.verifiedAgainstRevision, isNull);
      expect(after.lastError, isNull);
      expect(File(h.draftsPath).readAsStringSync(), before);

      // 串行队列已释放：后续操作可立即执行。
      final other = await h.service
          .createDraft(_source(url: 'https://other.test', name: '其他源'))
          .timeout(const Duration(seconds: 1));
      expect(other.revision, 1);
    });

    test('applied 草案不允许重新验证：抛 StateError 且 revision/status 不变', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);

      final draft = await h.service.createDraft(_source());
      await h.service.verifyDraft(draft.id);
      await h.service.confirm(draft.id, expectedRevision: 1);
      final before = (await h.service.get(draft.id))!;

      await expectLater(
        h.service.verifyDraft(draft.id),
        throwsA(isA<StateError>()),
      );
      final after = (await h.service.get(draft.id))!;
      expect(after.status, DraftStatus.applied);
      expect(after.applied, isTrue);
      expect(after.revision, before.revision);
      expect(after.verification!.verified, isTrue);
      expect(after.verifiedAgainstRevision, before.verifiedAgainstRevision);
    });
  });

  group('SourceDraftService 目标锁定与修订冲突保护', () {
    test('reviseDraft 改变目标地址被拒绝：targetChanged，草案与正式库均不变', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);
      await h.seedFormal(_source(name: '正式源'));

      final draft = await h.service.createDraft(_source(name: '初始候选'));
      final verified = await h.service.verifyDraft(draft.id);
      expect(verified.status, DraftStatus.verified);

      await expectLater(
        h.service.reviseDraft(
          draft.id,
          _source(url: 'https://other.test', name: '改址候选'),
        ),
        throwsA(
          isA<DraftConflictException>()
              .having((e) => e.kind, 'kind', DraftConflictKind.targetChanged)
              .having((e) => e.message, 'message', contains('不得改变目标书源地址')),
        ),
      );

      final after = await h.service.get(draft.id);
      expect(after!.revision, 1);
      expect(after.status, DraftStatus.verified);
      expect(after.bookSourceUrl, _draftUrl);
      expect(after.candidate!.bookSourceUrl, _draftUrl);
      expect(after.candidate!.bookSourceName, '初始候选');

      expect(h.repository.revision, 1);
      expect((await h.repository.getByUrl(_draftUrl))!.bookSourceName, '正式源');
      expect(await h.repository.getByUrl('https://other.test'), isNull);
    });

    test('其他未完成草案占用同一目标：createDraft / createDeleteDraft / createRepairDraft 均被拒绝', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);
      await h.seedFormal(_source(name: '正式源'));

      final first = await h.service.createDraft(_source(name: '草案 A'));
      final duplicate = first.toJson()
        ..['id'] = 'legacy-dup'
        ..['operation'] = 'delete'
        ..['name'] = '重复草案'
        ..['candidate'] = null;
      await h.draftsStore.write(<String, Object?>{
        'schemaVersion': 1,
        'revision': 2,
        'drafts': <Map<String, dynamic>>[first.toJson(), duplicate],
      });
      final fresh = await SourceDraftService.open(
        store: h.draftsStore,
        repository: h.repository,
        debugger: h.debugger,
        searchKeyword: 'abc',
      );
      expect((await fresh.list()).length, 2);

      Matcher pendingConflict() => throwsA(
        isA<DraftConflictException>()
            .having(
              (e) => e.kind,
              'kind',
              DraftConflictKind.pendingDraftConflict,
            )
            .having((e) => e.conflictingDraftId, 'other', 'legacy-dup')
            .having((e) => e.message, 'message', contains('其他未完成草案')),
      );

      await expectLater(
        fresh.createDraft(_source(name: '新草案')),
        pendingConflict(),
      );
      await expectLater(fresh.createDeleteDraft(_draftUrl), pendingConflict());
      await expectLater(
        fresh.createRepairDraft(
          diagnosticId: 'diag-1',
          bookSourceUrl: _draftUrl,
          targetSourceKey: _draftUrl,
          expectedRevision: 1,
          rulePatch: <String, dynamic>{'ruleSearch.name': 'h4@text'},
        ),
        pendingConflict(),
      );

      expect((await fresh.list()).length, 2);
      expect(
        (jsonDecode(File(h.draftsPath).readAsStringSync())
            as Map<String, dynamic>)['revision'],
        2,
      );
      expect(h.repository.revision, 1);
      expect((await h.repository.getAll()).length, 1);
    });
  });

  group('SourceDraftService 定向规则修复（createRepairDraft）', () {
    BookSource sameUrlB({String name = '同址源 B'}) {
      return _source(name: name).copyWith(
        sourceKey: BookSource.allocateSourceKey(_draftUrl, name, <String>[
          _draftUrl,
        ]),
      );
    }

    test('基于原源合并白名单规则补丁：身份与未列字段保持原样，正式库零写入', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);
      final original = _source(name: '原源');
      await h.seedFormal(original);
      final before = jsonEncode((await h.repository.getByUrl(_draftUrl))!.toJson());

      final draft = await h.service.createRepairDraft(
        diagnosticId: 'diag-001',
        bookSourceUrl: _draftUrl,
        targetSourceKey: _draftUrl,
        expectedRevision: 1,
        rulePatch: <String, dynamic>{
          'ruleSearch': <String, dynamic>{
            'name': 'h4@text',
            'author': '.writer@text',
          },
          'ruleContent.content': '#article@html',
          'searchUrl': 'https://example.test/s?q={{key}}&page={{page}}',
        },
      );

      expect(draft.operation, DraftOperation.upsert);
      expect(draft.revision, 1);
      expect(draft.status, DraftStatus.unverified);
      expect(draft.applied, isFalse);
      expect(draft.verification, isNull);
      expect(draft.verifiedAgainstRevision, isNull);
      expect(draft.bookSourceUrl, _draftUrl);
      expect(draft.name, '原源');

      final candidate = draft.candidate!;
      // 身份字段来自原源。
      expect(candidate.bookSourceUrl, _draftUrl);
      expect(candidate.bookSourceName, '原源');
      expect(candidate.sourceKey, _draftUrl);
      // 补丁字段生效。
      expect(candidate.searchUrl, 'https://example.test/s?q={{key}}&page={{page}}');
      expect(candidate.ruleSearch.name, 'h4@text');
      expect(candidate.ruleSearch.author, '.writer@text');
      expect(candidate.ruleContent.content, '#article@html');
      // 未列字段沿用原源（规则对象内与规则对象外都保留）。
      expect(candidate.ruleSearch.bookList, '.result');
      expect(candidate.ruleSearch.bookUrl, 'h3@href');
      expect(candidate.ruleSearch.coverUrl, 'img@src');
      expect(candidate.ruleSearch.intro, '.intro@text');
      expect(candidate.ruleContent.title, 'h1@text');
      expect(candidate.ruleToc.chapterList, 'li.chapter');
      expect(candidate.ruleToc.chapterName, 'a@text');
      expect(candidate.ruleBookInfo.name, 'h1@text');
      expect(candidate.ruleExplore.bookList, '.item');
      expect(candidate.exploreUrl, contains('玄幻'));

      // 正式库零写入。
      expect(h.repository.revision, 1);
      expect(
        jsonEncode((await h.repository.getByUrl(_draftUrl))!.toJson()),
        before,
      );
      expect((await h.service.list()).length, 1);
    });

    test('按内部 sourceKey 精确定位：展示用脱敏 URL 不参与身份判定', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);
      const realUrl = 'https://example.test/api';
      await h.seedFormal(_source(url: realUrl, name: '路径源'));

      final draft = await h.service.createRepairDraft(
        diagnosticId: 'diag-path',
        bookSourceUrl: 'https://example.test/…',
        targetSourceKey: realUrl,
        expectedRevision: 1,
        rulePatch: <String, dynamic>{'ruleSearch.name': 'h4@text'},
      );
      expect(draft.bookSourceUrl, realUrl);
      expect(draft.candidate!.bookSourceUrl, realUrl);
      expect(draft.candidate!.sourceKey, realUrl);
      expect(draft.candidate!.ruleSearch.name, 'h4@text');
      expect(h.repository.revision, 1);
    });

    test('同址多源拒绝创建修复草案：ambiguousSource，无草案落盘', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);
      await h.seedFormal(_source(name: '主源 A'));
      await h.seedFormal(sameUrlB());
      final before = jsonEncode((await h.repository.getAll()).map((s) => s.toJson()).toList());

      await expectLater(
        h.service.createRepairDraft(
          diagnosticId: 'diag-1',
          bookSourceUrl: _draftUrl,
          expectedRevision: 2,
          rulePatch: <String, dynamic>{'ruleSearch.name': 'h4@text'},
        ),
        throwsA(
          isA<DraftConflictException>()
              .having(
                (e) => e.kind,
                'kind',
                DraftConflictKind.ambiguousSource,
              )
              .having((e) => e.message, 'message', contains('该地址对应多个书源')),
        ),
      );
      expect(await h.service.list(), isEmpty);
      expect(File(h.draftsPath).existsSync(), isFalse);
      expect(h.repository.revision, 2);
      expect(
        jsonEncode((await h.repository.getAll()).map((s) => s.toJson()).toList()),
        before,
      );
    });

    test('目标书源不存在：targetMissing，无草案落盘', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);

      await expectLater(
        h.service.createRepairDraft(
          diagnosticId: 'diag-1',
          bookSourceUrl: _draftUrl,
          expectedRevision: 0,
          rulePatch: <String, dynamic>{'ruleSearch.name': 'h4@text'},
        ),
        throwsA(
          isA<DraftConflictException>()
              .having((e) => e.kind, 'kind', DraftConflictKind.targetMissing)
              .having((e) => e.message, 'message', contains('目标书源不存在')),
        ),
      );
      expect(await h.service.list(), isEmpty);
      expect(File(h.draftsPath).existsSync(), isFalse);
      expect(await h.repository.getAll(), isEmpty);
    });

    test('目标身份键不符：targetChanged；身份键一致时锁定该内部键且不写其他书源', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);
      final b = sameUrlB();
      await h.seedFormal(b);
      expect(b.sourceKey, isNot(_draftUrl));

      // sourceKey 给成了 URL 主键，而该地址唯一书源的内部键是 B 键：身份不符。
      await expectLater(
        h.service.createRepairDraft(
          diagnosticId: 'diag-1',
          bookSourceUrl: _draftUrl,
          targetSourceKey: _draftUrl,
          expectedRevision: 1,
          rulePatch: <String, dynamic>{'header': '{"X-Repair":"1"}'},
        ),
        throwsA(
          isA<DraftConflictException>()
              .having((e) => e.kind, 'kind', DraftConflictKind.targetChanged)
              .having((e) => e.message, 'message', contains('sourceKey')),
        ),
      );
      expect(await h.service.list(), isEmpty);
      expect(h.repository.revision, 1);

      // 身份键一致：基于 B 原源合并，名称沿用原源，验证后确认写回 B 原键。
      final draft = await h.service.createRepairDraft(
        diagnosticId: 'diag-1',
        bookSourceUrl: _draftUrl,
        targetSourceKey: b.sourceKey,
        expectedRevision: 1,
        rulePatch: <String, dynamic>{'header': '{"X-Repair":"1"}'},
      );
      expect(draft.candidate!.bookSourceName, '同址源 B');
      expect(draft.candidate!.header, '{"X-Repair":"1"}');
      expect(draft.candidate!.ruleSearch.name, 'h3@text');

      final verified = await h.service.verifyDraft(draft.id);
      expect(verified.status, DraftStatus.verified);
      expect(verified.verifiedAgainstRevision, 1);
      final result = await h.service.confirm(draft.id, expectedRevision: 1);
      expect(result.applied, isTrue);
      expect(result.repositoryRevision, 2);

      final all = await h.repository.getAll();
      expect(all.length, 1);
      expect(all.single.sourceKey, b.sourceKey);
      expect(all.single.bookSourceName, '同址源 B');
      expect(all.single.header, '{"X-Repair":"1"}');
      expect(await h.repository.getBySourceKey(_draftUrl), isNull);
    });

    test('仓库版本不符：targetChanged（期望 revision 与实际不符），无草案落盘', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);
      await h.seedFormal(_source(name: '正式源'));
      final before = jsonEncode((await h.repository.getByUrl(_draftUrl))!.toJson());

      await expectLater(
        h.service.createRepairDraft(
          diagnosticId: 'diag-1',
          bookSourceUrl: _draftUrl,
          expectedRevision: 0,
          rulePatch: <String, dynamic>{'ruleSearch.name': 'h4@text'},
        ),
        throwsA(
          isA<DraftConflictException>()
              .having((e) => e.kind, 'kind', DraftConflictKind.targetChanged)
              .having((e) => e.message, 'message', contains('revision=0'))
              .having((e) => e.message, 'message', contains('revision=1')),
        ),
      );
      expect(await h.service.list(), isEmpty);
      expect(File(h.draftsPath).existsSync(), isFalse);
      expect(h.repository.revision, 1);
      expect(
        jsonEncode((await h.repository.getByUrl(_draftUrl))!.toJson()),
        before,
      );

      // 其他书源变化也会推进仓库 revision：同样视为版本不符，要求重新诊断。
      await h.seedFormal(_source(url: 'https://other.test', name: '外部源'));
      await expectLater(
        h.service.createRepairDraft(
          diagnosticId: 'diag-1',
          bookSourceUrl: _draftUrl,
          expectedRevision: 1,
          rulePatch: <String, dynamic>{'ruleSearch.name': 'h4@text'},
        ),
        throwsA(
          isA<DraftConflictException>().having(
            (e) => e.kind,
            'kind',
            DraftConflictKind.targetChanged,
          ),
        ),
      );
      expect(await h.service.list(), isEmpty);
      expect(h.repository.revision, 2);
    });

    test('规则补丁字段白名单与类型校验：非白名单字段一律拒绝且不落盘', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);
      final original = _source(name: '正式源');
      await h.seedFormal(original);
      final before = jsonEncode((await h.repository.getByUrl(_draftUrl))!.toJson());

      final badPatches = <Map<String, dynamic>>[
        <String, dynamic>{'bookSourceUrl': 'https://evil.test'},
        <String, dynamic>{'bookSourceName': '改名'},
        <String, dynamic>{'sourceKey': 'https://evil.test'},
        <String, dynamic>{'enabled': false},
        <String, dynamic>{'customOrder': 99},
        <String, dynamic>{'ruleSearch.bookSourceUrl': 'x'},
        <String, dynamic>{'ruleSearch.name': 123},
        <String, dynamic>{'ruleSearch': 'not-a-map'},
        <String, dynamic>{'searchUrl': 1},
        <String, dynamic>{'searchUrl.sub': 'x'},
        <String, dynamic>{'ruleReview.enabled': 'yes'},
        <String, dynamic>{},
        <String, dynamic>{'ruleSearch': <String, dynamic>{}},
      ];
      for (final patch in badPatches) {
        await expectLater(
          h.service.createRepairDraft(
            diagnosticId: 'diag-1',
            bookSourceUrl: _draftUrl,
            expectedRevision: 1,
            rulePatch: patch,
          ),
          throwsA(isA<SourceRulePatchException>()),
          reason: '补丁应被拒绝: $patch',
        );
      }
      expect(await h.service.list(), isEmpty);
      expect(File(h.draftsPath).existsSync(), isFalse);
      expect(h.repository.revision, 1);
      expect(
        jsonEncode((await h.repository.getByUrl(_draftUrl))!.toJson()),
        before,
      );

      // diagnosticId 为空同样拒绝。
      await expectLater(
        h.service.createRepairDraft(
          diagnosticId: '   ',
          bookSourceUrl: _draftUrl,
          expectedRevision: 1,
          rulePatch: <String, dynamic>{'header': '{"X":"1"}'},
        ),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('同一修复草案按 URL 修订：revision 递增、清空旧验证结果，正式源保持原状', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);
      await h.seedFormal(_source(name: '原源'));

      final first = await h.service.createRepairDraft(
        diagnosticId: 'diag-1',
        bookSourceUrl: _draftUrl,
        targetSourceKey: _draftUrl,
        expectedRevision: 1,
        rulePatch: <String, dynamic>{'header': '{"X":"1"}'},
      );
      final verified = await h.service.verifyDraft(first.id);
      expect(verified.status, DraftStatus.verified);
      expect(verified.verifiedAgainstRevision, 1);

      final second = await h.service.createRepairDraft(
        diagnosticId: 'diag-1',
        bookSourceUrl: _draftUrl,
        targetSourceKey: _draftUrl,
        expectedRevision: 1,
        rulePatch: <String, dynamic>{
          'header': '{"X":"2"}',
          'ruleSearch.author': '.writer@text',
        },
        expectedDraftRevision: 1,
      );
      expect(second.id, first.id);
      expect(second.revision, 2);
      expect(second.status, DraftStatus.unverified);
      expect(second.verification, isNull);
      expect(second.verifiedAgainstRevision, isNull);
      expect(second.applied, isFalse);
      expect(second.bookSourceUrl, _draftUrl);
      expect(second.name, '原源');
      expect(second.candidate!.header, '{"X":"2"}');
      expect(second.candidate!.ruleSearch.author, '.writer@text');
      // 第二次修复仍以正式库原源为基线：第一次补丁的 name 修改不残留。
      expect(second.candidate!.ruleSearch.name, 'h3@text');
      expect(second.candidate!.bookSourceName, '原源');
      expect((await h.service.list()).length, 1);
      expect((await h.service.list()).single.revision, 2);

      // 正式库零写入：原源 header 仍为空，author 仍是原值。
      expect(h.repository.revision, 1);
      final formal = await h.repository.getByUrl(_draftUrl);
      expect(formal!.header, isNull);
      expect(formal.ruleSearch.author, '.author@text');
      expect(formal.ruleSearch.name, 'h3@text');
    });

    test('expectedDraftRevision 不符：DraftRevisionConflictException，草案与正式库不变', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);
      await h.seedFormal(_source(name: '原源'));

      final first = await h.service.createRepairDraft(
        diagnosticId: 'diag-1',
        bookSourceUrl: _draftUrl,
        expectedRevision: 1,
        rulePatch: <String, dynamic>{'header': '{"X":"1"}'},
      );
      await expectLater(
        h.service.createRepairDraft(
          diagnosticId: 'diag-2',
          bookSourceUrl: _draftUrl,
          expectedRevision: 1,
          rulePatch: <String, dynamic>{'header': '{"X":"2"}'},
          expectedDraftRevision: 99,
        ),
        throwsA(
          isA<DraftRevisionConflictException>()
              .having((e) => e.expectedRevision, 'expected', 99)
              .having((e) => e.actualRevision, 'actual', 1),
        ),
      );
      final kept = await h.service.get(first.id);
      expect(kept!.revision, 1);
      expect(kept.candidate!.header, '{"X":"1"}');
      expect(h.repository.revision, 1);
      expect((await h.repository.getByUrl(_draftUrl))!.header, isNull);
    });

    test('同址已有未完成删除草案：修复草案创建被拒绝（pendingDraftConflict）', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);
      await h.seedFormal(_source(name: '正式源'));

      final del = await h.service.createDeleteDraft(_draftUrl);
      await expectLater(
        h.service.createRepairDraft(
          diagnosticId: 'diag-1',
          bookSourceUrl: _draftUrl,
          targetSourceKey: _draftUrl,
          expectedRevision: 1,
          rulePatch: <String, dynamic>{'header': '{"X":"1"}'},
        ),
        throwsA(
          isA<DraftConflictException>()
              .having(
                (e) => e.kind,
                'kind',
                DraftConflictKind.pendingDraftConflict,
              )
              .having((e) => e.conflictingDraftId, 'other', del.id)
              .having((e) => e.message, 'message', contains('删除草案')),
        ),
      );
      final kept = await h.service.get(del.id);
      expect(kept!.operation, DraftOperation.delete);
      expect(kept.revision, 1);
      expect((await h.service.list()).length, 1);
      expect(h.repository.revision, 1);
      expect((await h.repository.getByUrl(_draftUrl))!.bookSourceName, '正式源');
    });

    test('修复草案沿用仓库 revision + CAS 保护：外部变化置 stale，重新验证后可确认，其他书源保留', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);
      await h.seedFormal(_source(name: '原源'));

      final draft = await h.service.createRepairDraft(
        diagnosticId: 'diag-1',
        bookSourceUrl: _draftUrl,
        targetSourceKey: _draftUrl,
        expectedRevision: 1,
        rulePatch: <String, dynamic>{
          'header': '{"X-Repair":"1"}',
          'ruleContent.content': '#content@html',
        },
      );
      final verified = await h.service.verifyDraft(draft.id);
      expect(verified.status, DraftStatus.verified);
      expect(verified.verifiedAgainstRevision, 1);
      expect(h.repository.revision, 1);

      // 验证后正式库被外部修改 → stale，修复候选不写入正式库。
      await h.seedFormal(_source(url: 'https://other.test', name: '外部源'));
      expect(h.repository.revision, 2);
      await expectLater(
        h.service.confirm(draft.id, expectedRevision: 1),
        throwsA(isA<DraftStaleException>()),
      );
      final stale = await h.service.get(draft.id);
      expect(stale!.status, DraftStatus.stale);
      expect(stale.applied, isFalse);
      expect((await h.repository.getByUrl(_draftUrl))!.header, isNull);
      expect(await h.repository.getByUrl('https://other.test'), isNotNull);
      expect(h.repository.revision, 2);

      // 重新验证后确认：补齐提交，其他书源不被改动。
      final reverified = await h.service.verifyDraft(draft.id);
      expect(reverified.status, DraftStatus.verified);
      expect(reverified.verifiedAgainstRevision, 2);
      final result = await h.service.confirm(draft.id, expectedRevision: 1);
      expect(result.applied, isTrue);
      expect(result.alreadyApplied, isFalse);
      expect(result.repositoryRevision, 3);
      final repaired = await h.repository.getByUrl(_draftUrl);
      expect(repaired!.header, '{"X-Repair":"1"}');
      expect(repaired.ruleSearch.name, 'h3@text');
      expect(repaired.bookSourceName, '原源');
      expect((await h.repository.getByUrl('https://other.test'))!.bookSourceName, '外部源');
      expect((await h.repository.getAll()).length, 2);
    });

    test('修复草案重启降级 stale：确认被拒绝，正式源不被写入', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);
      await h.seedFormal(_source(name: '原源'));

      final draft = await h.service.createRepairDraft(
        diagnosticId: 'diag-1',
        bookSourceUrl: _draftUrl,
        targetSourceKey: _draftUrl,
        expectedRevision: 1,
        rulePatch: <String, dynamic>{'header': '{"X":"1"}'},
      );
      final verified = await h.service.verifyDraft(draft.id);
      expect(verified.status, DraftStatus.verified);

      await h.restart();
      final restored = await h.service.get(draft.id);
      expect(restored!.status, DraftStatus.stale);
      expect(restored.verifiedAgainstRevision, 1);
      expect(restored.candidate!.header, '{"X":"1"}');
      await expectLater(
        h.service.confirm(draft.id, expectedRevision: 1),
        throwsA(isA<DraftNotVerifiedException>()),
      );
      expect((await h.repository.getByUrl(_draftUrl))!.header, isNull);
      expect(h.repository.revision, 1);
    });
  });

  group('SourceDraftService 确认阶段目标锁定', () {
    test('候选地址与草案目标地址不一致（旧数据/被篡改）：验证与确认均被拒绝并置 failed', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);
      final draft = await h.service.createDraft(_source(name: '示例源'));
      final verified = await h.service.verifyDraft(draft.id);
      expect(verified.status, DraftStatus.verified);
      expect(h.repository.revision, 0);

      // 篡改草案存储：候选地址被改成了另一个地址，模拟旧版本遗留的地址漂移草案。
      final envelope = h.readDraftsEnvelope();
      final draftJson = Map<String, dynamic>.from(
        (envelope['drafts'] as List).single as Map,
      );
      final candidateJson = Map<String, dynamic>.from(
        draftJson['candidate'] as Map,
      );
      candidateJson['bookSourceUrl'] = 'https://other.test';
      candidateJson['bookSourceName'] = '被改址的源';
      draftJson['candidate'] = candidateJson;
      await h.draftsStore.write(<String, Object?>{
        'schemaVersion': 1,
        'revision': (envelope['revision'] as int) + 1,
        'drafts': <Map<String, dynamic>>[draftJson],
      });
      final fresh = await SourceDraftService.open(
        store: h.draftsStore,
        repository: h.repository,
        debugger: h.debugger,
        searchKeyword: 'abc',
      );

      await expectLater(
        fresh.verifyDraft(draft.id),
        throwsA(
          isA<DraftConflictException>()
              .having((e) => e.kind, 'kind', DraftConflictKind.targetChanged)
              .having((e) => e.message, 'message', contains('不一致')),
        ),
      );
      expect(h.repository.revision, 0);
      expect(await h.repository.getAll(), isEmpty);
      expect(await h.repository.getByUrl('https://other.test'), isNull);
      final stored = await fresh.get(draft.id);
      expect(stored!.status, DraftStatus.failed);
      expect(stored.applied, isFalse);
      expect(stored.verification, isNull);
      expect(stored.verifiedAgainstRevision, isNull);
      expect(stored.lastError, contains('不一致'));
      // 已判失败的草案不能再确认写入正式库。
      await expectLater(
        fresh.confirm(draft.id, expectedRevision: 1),
        throwsA(isA<DraftNotVerifiedException>()),
      );
      expect(h.repository.revision, 0);
      expect(await h.repository.getAll(), isEmpty);
    });

    test('新建书源时候选内部键占用其他书源键：拒绝写入，不覆盖其他书源', () async {
      final h = await _Harness.open();
      addTearDown(h.dispose);
      // 其他地址书源占用了内部键 _draftUrl（与本书源地址同值），新建同址书源会撞键。
      await h.seedFormal(
        BookSource(
          bookSourceUrl: 'https://other.test',
          sourceKey: _draftUrl,
          bookSourceName: '其他源',
        ),
      );
      expect(h.repository.revision, 1);

      final draft = await h.service.createDraft(
        _source(url: _draftUrl, name: '新源'),
      );
      final verified = await h.service.verifyDraft(draft.id);
      expect(verified.status, DraftStatus.verified);
      expect(verified.verifiedAgainstRevision, 1);

      await expectLater(
        h.service.confirm(draft.id, expectedRevision: 1),
        throwsA(
          isA<DraftConflictException>()
              .having(
                (e) => e.kind,
                'kind',
                DraftConflictKind.sourceKeyCollision,
              )
              .having((e) => e.message, 'message', contains('已被其他书源')),
        ),
      );
      expect(h.repository.revision, 1);
      final all = await h.repository.getAll();
      expect(all.length, 1);
      expect(all.single.bookSourceUrl, 'https://other.test');
      final other = await h.repository.getBySourceKey(_draftUrl);
      expect(other!.bookSourceUrl, 'https://other.test');
      expect(other.bookSourceName, '其他源');
      final failed = await h.service.get(draft.id);
      expect(failed!.status, DraftStatus.failed);
      expect(failed.applied, isFalse);
      expect(failed.lastError, contains('已被其他书源'));
    });
  });
}

class _ReadPathHarness {
  _ReadPathHarness._(
    this.dir,
    this.draftsPath,
    this.draftsStore,
    this.sourcesStore,
    this.service,
    this.http,
  );

  final Directory dir;
  final String draftsPath;
  final AtomicJsonStore draftsStore;
  final AtomicJsonStore sourcesStore;
  final SourceDraftService service;
  final _GatedDraftHttp http;

  Future<void> dispose() async {
    try {
      await service.flush();
    } catch (_) {}
    try {
      await draftsStore.close();
    } catch (_) {}
    try {
      await sourcesStore.close();
    } catch (_) {}
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  }
}

/// 可放行闸门 + 请求回调的 HTTP 客户端（用于制造验证进行中与阶段间取消）。
class _GatedDraftHttp implements SourceHttpClient {
  _GatedDraftHttp(this.routes, {this.gated = true});

  final Map<String, Object> routes;
  final bool gated;
  final Completer<void> gate = Completer<void>();
  final List<String> requests = <String>[];
  void Function(String url)? onRequest;

  @override
  Future<SourceResponse> send(SourceRequest request) async {
    requests.add(request.url);
    if (gated) await gate.future;
    onRequest?.call(request.url);
    final body = routes[request.url];
    if (body == null) {
      return SourceResponse(
        url: request.url,
        statusCode: 404,
        body: 'not found',
      );
    }
    return SourceResponse(
      url: request.url,
      statusCode: 200,
      body: body as String,
    );
  }

  @override
  void close() {}
}

Future<void> _waitUntil(bool Function() predicate) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('等待条件超时');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}
