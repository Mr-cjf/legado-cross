import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/services/app_services.dart';
import 'package:legado_cross/core/services/source_diagnostic_models.dart';
import 'package:legado_cross/services/mcp/mcp.dart';

import '../../core/parser/parser_test_support.dart';
import 'mcp_test_support.dart';

const String _sourceA = 'https://a.example.test';
const String _sourceB = 'https://b.example.test';

/// 构造一条使用期诊断记录（默认 2026-01-02T03:04:05Z）。
SourceDiagnosticRecord _diag(
  String id, {
  String traceId = 'trace-default',
  String? sourceRef,
  String? sourceKey,
  String? bookSourceUrl,
  int? sourceRevision = 1,
  String stage = SourceDiagnosticStages.search,
  SourceDiagnosticStatus status = SourceDiagnosticStatus.success,
  DateTime? at,
  String? reasonCode,
}) => SourceDiagnosticRecord(
  id: id,
  traceId: traceId,
  sourceRef: sourceRef,
  sourceKey: sourceKey,
  bookSourceUrl: bookSourceUrl,
  sourceRevision: sourceRevision,
  stage: stage,
  origin: SourceDiagnosticOrigins.user,
  at: at ?? DateTime.utc(2026, 1, 2, 3, 4, 5),
  durationMs: 8,
  parse: SourceDiagnosticParse(reasonCode: reasonCode),
  status: status,
);

Map<String, dynamic> _decode(String text) =>
    jsonDecode(text) as Map<String, dynamic>;

List<String> _recordIds(Map<String, dynamic> json) => (json['records'] as List)
    .cast<Map<String, dynamic>>()
    .map((record) => record['id'] as String)
    .toList();

List<Map<String, dynamic>> _buckets(Map<String, dynamic> json) =>
    ((json['aggregation'] as Map<String, dynamic>)['buckets'] as List)
        .cast<Map<String, dynamic>>();

void main() {
  group('get_source_diagnostics', () {
    late AppServices services;
    late McpTools tools;

    setUp(() {
      services = buildMcpTestServices();
      final store = services.diagnosticStore;
      store.record(
        _diag(
          'd1',
          sourceRef: 's1',
          bookSourceUrl: _sourceA,
          at: DateTime.utc(2026, 1, 1),
        ),
      );
      store.record(
        _diag(
          'd2',
          sourceRef: 's1',
          bookSourceUrl: _sourceA,
          stage: SourceDiagnosticStages.toc,
          status: SourceDiagnosticStatus.failure,
          reasonCode: 'no_match',
          at: DateTime.utc(2026, 1, 2),
        ),
      );
      store.record(
        _diag(
          'd3',
          sourceRef: 's2',
          bookSourceUrl: _sourceB,
          stage: SourceDiagnosticStages.content,
          at: DateTime.utc(2026, 1, 3),
        ),
      );
      store.record(
        _diag(
          'd4',
          sourceRef: 's2',
          bookSourceUrl: _sourceB,
          stage: SourceDiagnosticStages.search,
          status: SourceDiagnosticStatus.empty,
          at: DateTime.utc(2026, 1, 4),
        ),
      );
      tools = McpTools(services: services);
    });

    tearDown(() => services.close());

    test('只读注解且访问本地诊断存储', () {
      final tool = tools.toolNamed('get_source_diagnostics');
      expect(tool, isNotNull);
      expect(tool!.annotations, equals(mcpReadOnlyAnnotations));
    });

    test('无过滤返回全部记录（新 → 旧）与聚合 buckets', () async {
      final result = await tools.call(
        'get_source_diagnostics',
        <String, dynamic>{},
      );
      expect(result.isError, isFalse);
      final json = _decode(result.text);
      expect(json['ok'], true);
      expect(_recordIds(json), <String>['d4', 'd3', 'd2', 'd1']);
      expect(json['nextCursor'], isNull);
      final records = (json['records'] as List).cast<Map<String, dynamic>>();
      // toJson 字段完整。
      expect(records.first['status'], 'empty');
      expect(records.first['at'], '2026-01-04T00:00:00.000Z');
      expect(records.first['stage'], 'search');
      expect(records.first['parse'], isA<Map<String, dynamic>>());

      final buckets = _buckets(json);
      expect(buckets, hasLength(4));
      final searchBucket = buckets.firstWhere(
        (bucket) => bucket['key'] == 's1' && bucket['stage'] == 'search',
      );
      expect(searchBucket['total'], 1);
      expect(searchBucket['successes'], 1);
      expect(searchBucket['failures'], 0);
      final tocBucket = buckets.firstWhere(
        (bucket) => bucket['key'] == 's1' && bucket['stage'] == 'toc',
      );
      expect(tocBucket['total'], 1);
      expect(tocBucket['failures'], 1);
      expect(tocBucket['lastFailureReasonCode'], 'no_match');
      expect(tocBucket['lastFailureAt'], '2026-01-02T00:00:00.000Z');
    });

    test('sourceRef / url / stage / outcome / since 过滤', () async {
      final bySource = _decode(
        (await tools.call('get_source_diagnostics', <String, dynamic>{
          'sourceRef': 's1',
        })).text,
      );
      expect(_recordIds(bySource), <String>['d2', 'd1']);
      final sourceBuckets = _buckets(bySource);
      expect(sourceBuckets, hasLength(2));
      expect(sourceBuckets.every((bucket) => bucket['key'] == 's1'), isTrue);

      final byUrl = _decode(
        (await tools.call('get_source_diagnostics', <String, dynamic>{
          'url': _sourceA,
        })).text,
      );
      expect(_recordIds(byUrl), <String>['d2', 'd1']);

      final byStage = _decode(
        (await tools.call('get_source_diagnostics', <String, dynamic>{
          'stage': 'toc',
        })).text,
      );
      expect(_recordIds(byStage), <String>['d2']);

      final byOutcome = _decode(
        (await tools.call('get_source_diagnostics', <String, dynamic>{
          'outcome': 'failure',
        })).text,
      );
      expect(_recordIds(byOutcome), <String>['d2']);

      final bySince = _decode(
        (await tools.call('get_source_diagnostics', <String, dynamic>{
          'since': '2026-01-03T00:00:00Z',
        })).text,
      );
      expect(_recordIds(bySince), <String>['d4', 'd3']);

      // 组合过滤。
      final combined = _decode(
        (await tools.call('get_source_diagnostics', <String, dynamic>{
          'sourceRef': 's1',
          'stage': 'search',
          'outcome': 'success',
        })).text,
      );
      expect(_recordIds(combined), <String>['d1']);
      // aggregation 仍按 sourceRef 聚合（不过滤 stage/outcome）。
      expect(_buckets(combined), hasLength(2));
    });

    test('limit / cursor 分页（含过滤后分页）', () async {
      final page1 = _decode(
        (await tools.call('get_source_diagnostics', <String, dynamic>{
          'limit': 2,
        })).text,
      );
      expect(_recordIds(page1), <String>['d4', 'd3']);
      expect(page1['nextCursor'], '2');

      final page2 = _decode(
        (await tools.call('get_source_diagnostics', <String, dynamic>{
          'limit': 2,
          'cursor': '2',
        })).text,
      );
      expect(_recordIds(page2), <String>['d2', 'd1']);
      expect(page2['nextCursor'], isNull);

      final filtered1 = _decode(
        (await tools.call('get_source_diagnostics', <String, dynamic>{
          'sourceRef': 's1',
          'limit': 1,
        })).text,
      );
      expect(_recordIds(filtered1), <String>['d2']);
      expect(filtered1['nextCursor'], '1');

      final filtered2 = _decode(
        (await tools.call('get_source_diagnostics', <String, dynamic>{
          'sourceRef': 's1',
          'limit': 1,
          'cursor': '1',
        })).text,
      );
      expect(_recordIds(filtered2), <String>['d1']);
      expect(filtered2['nextCursor'], isNull);
    });

    test('空结果：ok 仍为 true，records / buckets 为空', () async {
      final none = _decode(
        (await tools.call('get_source_diagnostics', <String, dynamic>{
          'sourceRef': 'not-exist',
        })).text,
      );
      expect(none['ok'], true);
      expect(_recordIds(none), isEmpty);
      expect(none['nextCursor'], isNull);
      expect(_buckets(none), isEmpty);
    });

    test('参数校验：limit / stage / outcome / since / cursor / 类型', () async {
      final zero = await tools.call('get_source_diagnostics', <String, dynamic>{
        'limit': 0,
      });
      expect(zero.isError, isTrue);
      expect(zero.text, '参数 limit 必须在 1..50 之间');

      final tooLarge = await tools.call(
        'get_source_diagnostics',
        <String, dynamic>{'limit': 51},
      );
      expect(tooLarge.isError, isTrue);
      expect(tooLarge.text, '参数 limit 必须在 1..50 之间');

      final badLimit = await tools.call(
        'get_source_diagnostics',
        <String, dynamic>{'limit': 'x'},
      );
      expect(badLimit.isError, isTrue);
      expect(badLimit.text, '参数 limit 必须为整数');

      final badStage = await tools.call(
        'get_source_diagnostics',
        <String, dynamic>{'stage': 'bogus'},
      );
      expect(badStage.isError, isTrue);
      expect(
        badStage.text,
        '参数 stage 必须为 search/explore/bookInfo/toc/content 之一',
      );

      final badOutcome = await tools.call(
        'get_source_diagnostics',
        <String, dynamic>{'outcome': 'bogus'},
      );
      expect(badOutcome.isError, isTrue);
      expect(
        badOutcome.text,
        '参数 outcome 必须为 success/empty/partial/failure/cancelled 之一',
      );

      final badSince = await tools.call(
        'get_source_diagnostics',
        <String, dynamic>{'since': 'not-a-time'},
      );
      expect(badSince.isError, isTrue);
      expect(badSince.text, contains('参数 since 必须为 ISO8601 时间'));

      final badCursor = await tools.call(
        'get_source_diagnostics',
        <String, dynamic>{'cursor': 'abc'},
      );
      expect(badCursor.isError, isTrue);
      expect(badCursor.text, '参数 cursor 必须为非负整数字符串');

      final negativeCursor = await tools.call(
        'get_source_diagnostics',
        <String, dynamic>{'cursor': '-1'},
      );
      expect(negativeCursor.isError, isTrue);
      expect(negativeCursor.text, '参数 cursor 必须为非负整数字符串');

      final badSourceRef = await tools.call(
        'get_source_diagnostics',
        <String, dynamic>{'sourceRef': 5},
      );
      expect(badSourceRef.isError, isTrue);
      expect(badSourceRef.text, '参数 sourceRef 必须为字符串');
    });
  });

  group('get_source_failure', () {
    late AppServices services;
    late McpTools tools;

    setUp(() {
      services = buildMcpTestServices();
      final store = services.diagnosticStore;
      store.record(
        _diag(
          'a1',
          traceId: 'trace-a',
          sourceRef: 's1',
          bookSourceUrl: _sourceA,
          at: DateTime.utc(2026, 1, 1),
        ),
      );
      store.record(
        _diag(
          'a2',
          traceId: 'trace-a',
          sourceRef: 's1',
          bookSourceUrl: _sourceA,
          stage: SourceDiagnosticStages.toc,
          status: SourceDiagnosticStatus.failure,
          reasonCode: 'no_match',
          at: DateTime.utc(2026, 1, 2),
        ),
      );
      store.record(
        _diag(
          'b1',
          traceId: 'trace-b',
          sourceRef: 's1',
          bookSourceUrl: _sourceB,
          at: DateTime.utc(2026, 1, 3),
        ),
      );
      tools = McpTools(services: services);
    });

    tearDown(() => services.close());

    test('只读注解且按 id 读取', () {
      final tool = tools.toolNamed('get_source_failure');
      expect(tool, isNotNull);
      expect(tool!.annotations, equals(mcpReadOnlyAnnotations));
    });

    test('存在：返回 record 与同 traceId 的其他记录（旧 → 新）', () async {
      final result = await tools.call('get_source_failure', <String, dynamic>{
        'id': 'a2',
      });
      expect(result.isError, isFalse);
      final json = _decode(result.text);
      expect(json['ok'], true);
      final record = json['record'] as Map<String, dynamic>;
      expect(record['id'], 'a2');
      expect(record['traceId'], 'trace-a');
      expect(record['sourceRef'], 's1');
      expect(record['bookSourceUrl'], _sourceA);
      // 内部 sourceKey 不进入对外 JSON。
      expect(record.containsKey('sourceKey'), isFalse);
      expect(record['stage'], 'toc');
      expect(record['status'], 'failure');
      expect(
        (record['parse'] as Map<String, dynamic>)['reasonCode'],
        'no_match',
      );
      final related = (json['related'] as List).cast<Map<String, dynamic>>();
      expect(related.map((item) => item['id']).toList(), <String>['a1']);

      // 另一 trace：related 为空（不同 traceId 不混入）。
      final other = _decode(
        (await tools.call('get_source_failure', <String, dynamic>{
          'id': 'b1',
        })).text,
      );
      expect((other['related'] as List), isEmpty);
      // 首条记录：同 trace 的后续记录也在 related 中。
      final first = _decode(
        (await tools.call('get_source_failure', <String, dynamic>{
          'id': 'a1',
        })).text,
      );
      expect(
        (first['related'] as List)
            .cast<Map<String, dynamic>>()
            .map((item) => item['id'])
            .toList(),
        <String>['a2'],
      );
    });

    test('不存在：结构化错误 E_DIAGNOSTIC_NOT_FOUND', () async {
      final result = await tools.call('get_source_failure', <String, dynamic>{
        'id': 'missing',
      });
      expect(result.isError, isTrue);
      final json = _decode(result.text);
      expect(json['ok'], false);
      expect(json['errorCode'], 'E_DIAGNOSTIC_NOT_FOUND');
      expect(json['message'], '未找到诊断记录：missing');
    });

    test('缺 id 返回参数错误', () async {
      final missing = await tools.call(
        'get_source_failure',
        <String, dynamic>{},
      );
      expect(missing.isError, isTrue);
      expect(missing.text, '参数 id 不能为空');

      final wrongType = await tools.call(
        'get_source_failure',
        <String, dynamic>{'id': 5},
      );
      expect(wrongType.isError, isTrue);
      expect(wrongType.text, '参数 id 必须为字符串');
    });
  });

  group('save_source 修复模式（diagnosticId + expectedRevision + rulePatch）', () {
    test('成组校验：三个参数必须同时提供，且 rulePatch 必须为对象', () async {
      final harness = await buildMcpDraftTestServices(
        initialSources: <BookSource>[searchSource()],
      );
      addTearDown(harness.dispose);
      final tools = McpTools(services: harness.services);
      const groupMessage = '参数 diagnosticId、expectedRevision、rulePatch 必须同时提供';

      final onlyPatch = await tools.call('save_source', <String, dynamic>{
        'rulePatch': <String, dynamic>{'ruleSearch.name': 'h4@text'},
      });
      expect(onlyPatch.isError, isTrue);
      expect(onlyPatch.text, groupMessage);

      final onlyTwo = await tools.call('save_source', <String, dynamic>{
        'diagnosticId': 'diag-1',
        'expectedRevision': 1,
      });
      expect(onlyTwo.isError, isTrue);
      expect(onlyTwo.text, groupMessage);

      final onlyDiagnostic = await tools.call('save_source', <String, dynamic>{
        'diagnosticId': 'diag-1',
      });
      expect(onlyDiagnostic.isError, isTrue);
      expect(onlyDiagnostic.text, groupMessage);

      final onlyRevision = await tools.call('save_source', <String, dynamic>{
        'expectedRevision': 1,
      });
      expect(onlyRevision.isError, isTrue);
      expect(onlyRevision.text, groupMessage);

      final badPatchType = await tools.call('save_source', <String, dynamic>{
        'diagnosticId': 'diag-1',
        'expectedRevision': 1,
        'rulePatch': 'not-object',
      });
      expect(badPatchType.isError, isTrue);
      expect(badPatchType.text, '参数 rulePatch 必须为对象');

      final blankDiagnostic = await tools.call('save_source', <String, dynamic>{
        'diagnosticId': '   ',
        'expectedRevision': 1,
        'rulePatch': <String, dynamic>{'ruleSearch.name': 'h4@text'},
      });
      expect(blankDiagnostic.isError, isTrue);
      expect(blankDiagnostic.text, '参数 diagnosticId 不能为空');

      final badRevision = await tools.call('save_source', <String, dynamic>{
        'diagnosticId': 'diag-1',
        'expectedRevision': 'x',
        'rulePatch': <String, dynamic>{'ruleSearch.name': 'h4@text'},
      });
      expect(badRevision.isError, isTrue);
      expect(badRevision.text, '参数 expectedRevision 必须为整数');

      // 参数错误不创建草案、不改正式库。
      expect(await harness.draftService.list(), isEmpty);
      expect(harness.repository.revision, 1);
    });

    test('诊断记录不存在：结构化错误 E_DIAGNOSTIC_NOT_FOUND', () async {
      final harness = await buildMcpDraftTestServices(
        initialSources: <BookSource>[searchSource()],
      );
      addTearDown(harness.dispose);
      final tools = McpTools(services: harness.services);

      final result = await tools.call('save_source', <String, dynamic>{
        'diagnosticId': 'diag-missing',
        'expectedRevision': 1,
        'rulePatch': <String, dynamic>{'ruleSearch.name': 'h4@text'},
      });
      expect(result.isError, isTrue);
      final json = _decode(result.text);
      expect(json['ok'], false);
      expect(json['errorCode'], 'E_DIAGNOSTIC_NOT_FOUND');
      expect(json['message'], '未找到诊断记录：diag-missing');
      expect(json['diagnosticId'], 'diag-missing');
      expect(await harness.draftService.list(), isEmpty);
    });

    test('修复模式：白名单补丁以正式库原源为基线合并进草案，正式库不变', () async {
      final harness = await buildMcpDraftTestServices(
        initialSources: <BookSource>[searchSource()],
      );
      addTearDown(harness.dispose);
      final tools = McpTools(services: harness.services);
      final before = jsonEncode(
        (await harness.repository.getByUrl(testSourceUrl))!.toJson(),
      );
      harness.services.diagnosticStore.record(
        _diag(
          'diag-1',
          sourceRef: testSourceUrl,
          bookSourceUrl: testSourceUrl,
          status: SourceDiagnosticStatus.failure,
          reasonCode: 'no_match',
        ),
      );

      final result = await tools.call('save_source', <String, dynamic>{
        'diagnosticId': 'diag-1',
        'expectedRevision': 1,
        'rulePatch': <String, dynamic>{
          'ruleSearch.name': 'h4@text',
          'ruleContent.content': '#article@html',
        },
      });
      expect(result.isError, isFalse);
      final json = _decode(result.text);
      expect(json['ok'], true);
      expect(json['draftId'], isA<String>());
      expect(json['revision'], 1);
      expect(json['status'], 'unverified');
      expect(json['operation'], 'upsert');
      expect(json['bookSourceUrl'], testSourceUrl);
      expect(json['name'], '测试源');
      expect(json['diagnosticId'], 'diag-1');
      expect(json['saved'], false);
      expect(json['message'], contains('修复草案'));

      final draft = await harness.draftService.get(json['draftId'] as String);
      expect(draft, isNotNull);
      final candidate = draft!.candidate!;
      expect(candidate.bookSourceUrl, testSourceUrl);
      expect(candidate.bookSourceName, '测试源');
      expect(candidate.ruleSearch.name, 'h4@text');
      // 未在补丁内的规则子字段沿用原源。
      expect(candidate.ruleSearch.bookList, '.result');
      expect(candidate.ruleContent.content, '#article@html');

      // 正式库零写入。
      expect(harness.repository.revision, 1);
      expect(
        jsonEncode(
          (await harness.repository.getByUrl(testSourceUrl))!.toJson(),
        ),
        before,
      );

      // 同 URL 再次修复：同一草案 revision+1，仍以正式库原源为基线合并。
      final second = await tools.call('save_source', <String, dynamic>{
        'diagnosticId': 'diag-1',
        'expectedRevision': 1,
        'rulePatch': <String, dynamic>{'ruleSearch.author': '.writer@text'},
      });
      expect(second.isError, isFalse);
      final secondJson = _decode(second.text);
      expect(secondJson['draftId'], json['draftId']);
      expect(secondJson['revision'], 2);
      final secondDraft = await harness.draftService.get(
        json['draftId'] as String,
      );
      expect(secondDraft!.candidate!.ruleSearch.author, '.writer@text');
      expect(secondDraft.candidate!.ruleSearch.name, 'h3@text');
      expect(harness.repository.revision, 1);
    });

    test('E_TARGET_MISSING：目标书源不存在', () async {
      final harness = await buildMcpDraftTestServices(
        initialSources: <BookSource>[searchSource()],
      );
      addTearDown(harness.dispose);
      final tools = McpTools(services: harness.services);
      harness.services.diagnosticStore.record(
        _diag(
          'diag-target-missing',
          bookSourceUrl: 'https://missing.example.test',
          status: SourceDiagnosticStatus.failure,
        ),
      );

      final result = await tools.call('save_source', <String, dynamic>{
        'diagnosticId': 'diag-target-missing',
        'expectedRevision': 1,
        'rulePatch': <String, dynamic>{'ruleSearch.name': 'h4@text'},
      });
      expect(result.isError, isTrue);
      final json = _decode(result.text);
      expect(json['ok'], false);
      expect(json['errorCode'], 'E_TARGET_MISSING');
      expect(json['message'], contains('目标书源不存在'));
      expect(await harness.draftService.list(), isEmpty);
    });

    test('E_TARGET_CHANGED：仓库 revision 已变化 / sourceKey 身份不一致', () async {
      final harness = await buildMcpDraftTestServices(
        initialSources: <BookSource>[searchSource()],
      );
      addTearDown(harness.dispose);
      final tools = McpTools(services: harness.services);
      final store = harness.services.diagnosticStore;
      store.record(
        _diag(
          'diag-stale',
          sourceRef: testSourceUrl,
          sourceKey: testSourceUrl,
          bookSourceUrl: testSourceUrl,
        ),
      );
      store.record(
        _diag(
          'diag-key',
          sourceRef: 'other-source-key',
          sourceKey: 'other-source-key',
          bookSourceUrl: testSourceUrl,
        ),
      );

      final stale = await tools.call('save_source', <String, dynamic>{
        'diagnosticId': 'diag-stale',
        'expectedRevision': 2,
        'rulePatch': <String, dynamic>{'ruleSearch.name': 'h4@text'},
      });
      expect(stale.isError, isTrue);
      final staleJson = _decode(stale.text);
      expect(staleJson['ok'], false);
      expect(staleJson['errorCode'], 'E_TARGET_CHANGED');
      expect(staleJson['message'], contains('书源仓库版本已变化'));
      expect(staleJson['bookSourceUrl'], testSourceUrl);

      final keyChanged = await tools.call('save_source', <String, dynamic>{
        'diagnosticId': 'diag-key',
        'expectedRevision': 1,
        'rulePatch': <String, dynamic>{'ruleSearch.name': 'h4@text'},
      });
      expect(keyChanged.isError, isTrue);
      final keyJson = _decode(keyChanged.text);
      expect(keyJson['errorCode'], 'E_TARGET_CHANGED');
      expect(keyJson['message'], contains('目标书源身份已变化'));
      expect(await harness.draftService.list(), isEmpty);
      expect(harness.repository.revision, 1);
    });

    test('版本绑定诊断：记录缺 sourceRevision 返回 E_DIAGNOSTIC_STALE，不创建草案', () async {
      final harness = await buildMcpDraftTestServices(
        initialSources: <BookSource>[searchSource()],
      );
      addTearDown(harness.dispose);
      final tools = McpTools(services: harness.services);
      harness.services.diagnosticStore.record(
        _diag(
          'diag-no-revision',
          sourceKey: testSourceUrl,
          bookSourceUrl: testSourceUrl,
          sourceRevision: null,
        ),
      );

      final result = await tools.call('save_source', <String, dynamic>{
        'diagnosticId': 'diag-no-revision',
        'expectedRevision': 1,
        'rulePatch': <String, dynamic>{'ruleSearch.name': 'h4@text'},
      });
      expect(result.isError, isTrue);
      final json = _decode(result.text);
      expect(json['ok'], false);
      expect(json['errorCode'], 'E_DIAGNOSTIC_STALE');
      expect(json['message'], contains('sourceRevision'));
      expect(await harness.draftService.list(), isEmpty);
      expect(harness.repository.revision, 1);
    });

    test('内部 sourceKey 定位 + 脱敏 URL 展示：含路径书源可修复，草案地址取原源真实地址', () async {
      const realUrl = 'https://example.test/api';
      final realSource = searchSource().copyWith(
        bookSourceUrl: realUrl,
        sourceKey: realUrl,
      );
      final harness = await buildMcpDraftTestServices(
        initialSources: <BookSource>[realSource],
      );
      addTearDown(harness.dispose);
      final tools = McpTools(services: harness.services);
      // 记录里的 bookSourceUrl 是脱敏值（路径变 …），sourceRef 也是安全值。
      harness.services.diagnosticStore.record(
        _diag(
          'diag-path',
          sourceRef: SourceDiagnosticSanitizer.safeSourceRef(realUrl),
          sourceKey: realUrl,
          bookSourceUrl: 'https://example.test/…',
        ),
      );
      expect(harness.repository.revision, 1);

      final result = await tools.call('save_source', <String, dynamic>{
        'diagnosticId': 'diag-path',
        'expectedRevision': 1,
        'rulePatch': <String, dynamic>{'ruleSearch.name': 'h4@text'},
      });
      expect(result.isError, isFalse, reason: result.text);
      final json = _decode(result.text);
      expect(json['ok'], true);
      expect(json['bookSourceUrl'], realUrl);
      final draft = await harness.draftService.get(json['draftId'] as String);
      expect(draft!.bookSourceUrl, realUrl);
      expect(draft.candidate!.bookSourceUrl, realUrl);
      expect(draft.candidate!.sourceKey, realUrl);
      expect(harness.repository.revision, 1);
    });

    test('诊断 JSON 不含内部 sourceKey / 原始 key', () async {
      final harness = await buildMcpDraftTestServices(
        initialSources: <BookSource>[searchSource()],
      );
      addTearDown(harness.dispose);
      final tools = McpTools(services: harness.services);
      final safeRef = SourceDiagnosticSanitizer.safeSourceRef(
        'https://example.test/path?token=secret',
      );
      harness.services.diagnosticStore.record(
        _diag(
          'diag-privacy',
          sourceRef: safeRef,
          sourceKey: 'https://example.test/path?token=secret',
          bookSourceUrl: 'https://example.test/…',
        ),
      );

      final list = await tools.call(
        'get_source_diagnostics',
        <String, dynamic>{},
      );
      expect(list.text, isNot(contains('token=secret')));
      expect(list.text, isNot(contains('"sourceKey"')));
      final detail = await tools.call('get_source_failure', <String, dynamic>{
        'id': 'diag-privacy',
      });
      expect(detail.text, isNot(contains('token=secret')));
      expect(detail.text, isNot(contains('"sourceKey"')));
      expect(_decode(detail.text)['currentRevision'], 1);
    });

    test('E_SOURCE_AMBIGUOUS：正式库同址多源', () async {
      final second = searchSource().copyWith(
        bookSourceName: '同址源 B',
        sourceKey: BookSource.allocateSourceKey(
          testSourceUrl,
          '同址源 B',
          <String>[testSourceUrl],
        ),
      );
      final harness = await buildMcpDraftTestServices(
        initialSources: <BookSource>[searchSource(), second],
      );
      addTearDown(harness.dispose);
      expect(harness.repository.revision, 2);
      final tools = McpTools(services: harness.services);
      harness.services.diagnosticStore.record(
        _diag(
          'diag-ambig',
          sourceRef: testSourceUrl,
          bookSourceUrl: testSourceUrl,
          sourceRevision: 2,
        ),
      );

      final result = await tools.call('save_source', <String, dynamic>{
        'diagnosticId': 'diag-ambig',
        'expectedRevision': 2,
        'rulePatch': <String, dynamic>{'ruleSearch.name': 'h4@text'},
      });
      expect(result.isError, isTrue);
      final json = _decode(result.text);
      expect(json['ok'], false);
      expect(json['errorCode'], 'E_SOURCE_AMBIGUOUS');
      expect(json['message'], contains('该地址对应多个书源'));
      expect(await harness.draftService.list(), isEmpty);
    });

    test('E_PENDING_DRAFT_CONFLICT：同址已有未完成的删除草案', () async {
      final harness = await buildMcpDraftTestServices(
        initialSources: <BookSource>[searchSource()],
      );
      addTearDown(harness.dispose);
      final tools = McpTools(services: harness.services);
      final deleteDraft = await harness.draftService.createDeleteDraft(
        testSourceUrl,
      );
      harness.services.diagnosticStore.record(
        _diag(
          'diag-pending',
          sourceRef: testSourceUrl,
          bookSourceUrl: testSourceUrl,
        ),
      );

      final result = await tools.call('save_source', <String, dynamic>{
        'diagnosticId': 'diag-pending',
        'expectedRevision': 1,
        'rulePatch': <String, dynamic>{'ruleSearch.name': 'h4@text'},
      });
      expect(result.isError, isTrue);
      final json = _decode(result.text);
      expect(json['ok'], false);
      expect(json['errorCode'], 'E_PENDING_DRAFT_CONFLICT');
      expect(json['conflictingDraftId'], deleteDraft.id);
      expect(json['message'], contains('未完成的删除草案'));
      // 仅保留原有删除草案，未新增修复草案。
      final drafts = await harness.draftService.list();
      expect(drafts, hasLength(1));
      expect(drafts.single.id, deleteDraft.id);
    });

    test('E_INVALID_RULE_PATCH：非白名单字段 / 空补丁', () async {
      final harness = await buildMcpDraftTestServices(
        initialSources: <BookSource>[searchSource()],
      );
      addTearDown(harness.dispose);
      final tools = McpTools(services: harness.services);
      harness.services.diagnosticStore.record(
        _diag(
          'diag-patch',
          sourceRef: testSourceUrl,
          bookSourceUrl: testSourceUrl,
        ),
      );

      final forbidden = await tools.call('save_source', <String, dynamic>{
        'diagnosticId': 'diag-patch',
        'expectedRevision': 1,
        'rulePatch': <String, dynamic>{'bookSourceName': '改名'},
      });
      expect(forbidden.isError, isTrue);
      final forbiddenJson = _decode(forbidden.text);
      expect(forbiddenJson['ok'], false);
      expect(forbiddenJson['errorCode'], 'E_INVALID_RULE_PATCH');
      expect(forbiddenJson['message'], contains('bookSourceName'));
      expect(forbiddenJson['message'], contains('不在修复白名单内'));

      final emptyPatch = await tools.call('save_source', <String, dynamic>{
        'diagnosticId': 'diag-patch',
        'expectedRevision': 1,
        'rulePatch': <String, dynamic>{},
      });
      expect(emptyPatch.isError, isTrue);
      final emptyJson = _decode(emptyPatch.text);
      expect(emptyJson['errorCode'], 'E_INVALID_RULE_PATCH');
      expect(emptyJson['message'], '规则补丁不能为空');
      expect(await harness.draftService.list(), isEmpty);
      expect(harness.repository.revision, 1);
    });

    test('未提供 rulePatch 时旧 save_source 行为不变', () async {
      final harness = await buildMcpDraftTestServices(
        initialSources: <BookSource>[searchSource()],
      );
      addTearDown(harness.dispose);
      final tools = McpTools(services: harness.services);

      final saved = await tools.call('save_source', <String, dynamic>{
        'source': <String, dynamic>{
          'bookSourceUrl': 'https://plain.example.test',
          'bookSourceName': '普通源',
          'searchUrl': 'https://plain.example.test/s?q={{key}}',
        },
        'format': 'json',
      });
      expect(saved.isError, isFalse);
      final json = _decode(saved.text);
      expect(json['saved'], false);
      expect(json['status'], 'unverified');
      expect(json['revision'], 1);
      expect(json['draftId'], isA<String>());
      expect(json['message'], '已创建书源草案，请在本机应用「Agent 接入」面板确认保存');
      expect(json.containsKey('ok'), isFalse);
      expect(json.containsKey('diagnosticId'), isFalse);

      final draft = await harness.draftService.get(json['draftId'] as String);
      expect(draft!.candidate!.bookSourceUrl, 'https://plain.example.test');

      // 旧路径仍要求 source；正式库不变。
      final missingSource = await tools.call(
        'save_source',
        <String, dynamic>{},
      );
      expect(missingSource.isError, isTrue);
      expect(missingSource.text, '参数 source 不能为空');
      expect(harness.repository.revision, 1);
    });
  });
}
