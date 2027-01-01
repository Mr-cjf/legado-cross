import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/persistence/atomic_json_store.dart';
import 'package:legado_cross/core/persistence/file_book_source_repository.dart';
import 'package:legado_cross/core/services/app_services.dart';
import 'package:legado_cross/core/services/source_debugger.dart';
import 'package:legado_cross/services/agent/source_draft_service.dart';
import 'package:legado_cross/services/mcp/mcp.dart';

import '../../core/fixtures.dart';
import '../../core/parser/parser_test_support.dart';
import 'mcp_test_support.dart';

/// 24 个工具名称（顺序与兼容规范一致；Phase 0 的取证/浏览器与诊断工具追加在末尾）。
const List<String> expectedToolNames = <String>[
  'save_source',
  'debug_source',
  'list_sources',
  'get_source',
  'delete_sources',
  'get_http_logs',
  'get_http_log',
  'set_http_log_recording',
  'get_cookies',
  'set_cookie',
  'clear_cookies',
  'eval_js',
  'check_source',
  'list_drafts',
  'get_draft',
  'browser_open',
  'browser_snapshot',
  'browser_eval_js',
  'list_pending_browser_requests',
  'claim_browser_request',
  'fetch_page',
  'analyze_html',
  'get_source_diagnostics',
  'get_source_failure',
];

const String _jsSourceText = '''
var source = {
  bookSourceUrl: "https://js.example.test/source",
  bookSourceName: "JS 书源",
  bookSourceGroup: "JS",
  searchUrl: "https://js.example.test/search?q={{key}}",
  ruleSearch: { bookList: ".item", name: "a@text", bookUrl: "a@href" }
};
''';

void main() {
  group('McpTools 注册', () {
    test('注册 24 个工具且 schema/注解合法', () {
      final services = buildMcpTestServices();
      addTearDown(services.close);
      final tools = McpTools(services: services);
      expect(tools.tools.map((tool) => tool.name).toList(), expectedToolNames);
      expect(tools.descriptors, hasLength(24));
      for (final descriptor in tools.descriptors) {
        expect(descriptor['name'], isA<String>());
        expect(descriptor['description'], isA<String>());
        final schema = descriptor['inputSchema'] as Map<String, dynamic>;
        expect(schema['type'], 'object');
        expect(schema['properties'], isA<Map<String, dynamic>>());
        expect(descriptor['annotations'], isA<Map<String, dynamic>>());
      }
      expect(tools.hasTool('save_source'), isTrue);
      expect(tools.hasTool('list_drafts'), isTrue);
      expect(tools.hasTool('get_draft'), isTrue);
      for (final name in <String>[
        'browser_open',
        'browser_snapshot',
        'browser_eval_js',
        'list_pending_browser_requests',
        'claim_browser_request',
        'fetch_page',
        'analyze_html',
        'get_source_diagnostics',
        'get_source_failure',
      ]) {
        expect(tools.hasTool(name), isTrue);
      }
      expect(tools.hasTool('nope'), isFalse);
      final descriptions = <String, String>{
        for (final descriptor in tools.descriptors)
          descriptor['name'] as String: descriptor['description'] as String,
      };
      for (final name in <String>['save_source', 'debug_source']) {
        expect(descriptions[name], contains('草案'));
        expect(descriptions[name], contains('本机 App'));
        expect(descriptions[name], contains('不要向用户声称已保存'));
      }
      expect(descriptions['delete_sources'], contains('草案'));
      expect(descriptions['delete_sources'], contains('本机 App'));
      expect(descriptions['delete_sources'], contains('不要向用户声称已删除'));
      expect(descriptions['set_cookie'], contains('持久化'));
      expect(descriptions['clear_cookies'], contains('持久化'));
      // 远程工具不暴露确认/取消草案能力（App 本机确认是唯一提交入口）。
      expect(tools.hasTool('confirm_draft'), isFalse);
      expect(tools.hasTool('cancel_draft'), isFalse);
      expect(
        tools.tools.where(
          (tool) =>
              tool.name.contains('confirm') || tool.name.contains('cancel'),
        ),
        isEmpty,
      );
    });

    test('未知工具抛 McpUnknownToolException', () async {
      final services = buildMcpTestServices();
      addTearDown(services.close);
      final tools = McpTools(services: services);
      await expectLater(
        tools.call('nope', <String, dynamic>{}),
        throwsA(isA<McpUnknownToolException>()),
      );
    });
  });

  group('参数校验', () {
    late AppServices services;
    late McpTools tools;

    setUp(() {
      services = buildMcpTestServices(
        initialSources: <BookSource>[searchSource()],
      );
      tools = McpTools(services: services);
    });

    tearDown(() => services.close());

    test('字符串参数缺失/类型错误/空白', () async {
      final missing = await tools.call('get_source', <String, dynamic>{});
      expect(missing.isError, isTrue);
      expect(missing.text, '参数 url 不能为空');

      final wrongType = await tools.call('get_source', <String, dynamic>{
        'url': 123,
      });
      expect(wrongType.isError, isTrue);
      expect(wrongType.text, '参数 url 必须为字符串');

      final blank = await tools.call('get_source', <String, dynamic>{
        'url': '   ',
      });
      expect(blank.isError, isTrue);
      expect(blank.text, '参数 url 不能为空');
    });

    test('字符串数组参数校验', () async {
      final notList = await tools.call('delete_sources', <String, dynamic>{
        'urls': 'https://example.test',
      });
      expect(notList.isError, isTrue);
      expect(notList.text, '参数 urls 必须为字符串数组');

      final wrongItem = await tools.call('delete_sources', <String, dynamic>{
        'urls': <Object>[1],
      });
      expect(wrongItem.isError, isTrue);
      expect(wrongItem.text, '参数 urls 的元素必须为字符串');

      final allBlank = await tools.call('delete_sources', <String, dynamic>{
        'urls': <Object>['  ', ''],
      });
      expect(allBlank.isError, isTrue);
      expect(allBlank.text, '参数 urls 不能为空');
    });

    test('整数与布尔参数校验', () async {
      final badLimit = await tools.call('get_http_logs', <String, dynamic>{
        'limit': 'x',
      });
      expect(badLimit.isError, isTrue);
      expect(badLimit.text, '参数 limit 必须为整数');

      final badId = await tools.call('get_http_log', <String, dynamic>{
        'id': 1.5,
      });
      expect(badId.isError, isTrue);
      expect(badId.text, '参数 id 必须为整数');

      final missingId = await tools.call('get_http_log', <String, dynamic>{});
      expect(missingId.isError, isTrue);
      expect(missingId.text, '参数 id 不能为空');

      final badBool = await tools.call(
        'set_http_log_recording',
        <String, dynamic>{'enabled': 'yes'},
      );
      expect(badBool.isError, isTrue);
      expect(badBool.text, '参数 enabled 必须为布尔值');

      final missingBool = await tools.call(
        'set_http_log_recording',
        <String, dynamic>{},
      );
      expect(missingBool.isError, isTrue);
      expect(missingBool.text, '参数 enabled 必须为布尔值');
    });
  });

  group('save_source / get_source / list_sources / delete_sources（草案语义）', () {
    late McpDraftTestHarness harness;
    late AppServices services;
    late McpTools tools;

    setUp(() async {
      harness = await buildMcpDraftTestServices();
      services = harness.services;
      tools = McpTools(services: services);
    });

    tearDown(() => harness.dispose());

    test('save_source 仅创建草案、不改正式库；同 URL 二次保存 revision+1', () async {
      final fromString = await tools.call('save_source', <String, dynamic>{
        'source': '{"bookSourceUrl":"https://example.test/a","bookSourceName":"甲源","searchUrl":"https://example.test/s?q={{key}}"}',
      });
      expect(fromString.isError, isFalse);
      expect(fromString.text, contains('"saved": false'));
      expect(
        fromString.text,
        contains('已创建书源草案，请在本机应用「Agent 接入」面板确认保存'),
      );
      final first = jsonDecode(fromString.text) as Map<String, dynamic>;
      expect(first['draftId'], isA<String>());
      expect(first['revision'], 1);
      expect(first['status'], 'unverified');
      expect(await services.repository.getAll(), isEmpty);

      // 同 URL 再次保存：同一草案修订，revision+1，候选更新，正式库仍不变。
      final fromMap = await tools.call('save_source', <String, dynamic>{
        'source': <String, dynamic>{
          'bookSourceUrl': 'https://example.test/a',
          'bookSourceName': '甲源改',
          'searchUrl': 'https://example.test/s?q={{key}}',
        },
        'format': 'json',
      });
      expect(fromMap.isError, isFalse);
      final second = jsonDecode(fromMap.text) as Map<String, dynamic>;
      expect(second['draftId'], first['draftId']);
      expect(second['revision'], 2);
      expect(await services.repository.getAll(), isEmpty);

      final draft = await harness.draftService.get(first['draftId'] as String);
      expect(draft, isNotNull);
      expect(draft!.candidate!.bookSourceName, '甲源改');
      expect(await harness.draftService.list(), hasLength(1));

      final fetched = await tools.call('get_source', <String, dynamic>{
        'url': 'https://example.test/a',
      });
      expect(fetched.isError, isTrue);
      expect(fetched.text, '未找到书源，请检查书源地址');
    });

    test('save_source JS 书源创建草案（提取元信息并保存 mainJs）', () async {
      final result = await tools.call('save_source', <String, dynamic>{
        'source': _jsSourceText,
        'format': 'js',
      });
      expect(result.isError, isFalse);
      final json = jsonDecode(result.text) as Map<String, dynamic>;
      final draft = await harness.draftService.get(json['draftId'] as String);
      expect(draft, isNotNull);
      expect(draft!.candidate!.bookSourceName, 'JS 书源');
      expect(draft.candidate!.bookSourceGroup, 'JS');
      expect(draft.candidate!.mainJs, _jsSourceText);
      expect(await services.repository.getAll(), isEmpty);
    });

    test('save_source 错误：格式、解析失败、缺字段、校验失败', () async {
      final badFormat = await tools.call('save_source', <String, dynamic>{
        'source': _jsSourceText,
        'format': 'yaml',
      });
      expect(badFormat.isError, isTrue);
      expect(badFormat.text, '参数 format 必须为 js 或 json');

      final missingSource = await tools.call('save_source', <String, dynamic>{});
      expect(missingSource.isError, isTrue);
      expect(missingSource.text, '参数 source 不能为空');

      final wrongType = await tools.call('save_source', <String, dynamic>{
        'source': 42,
      });
      expect(wrongType.isError, isTrue);
      expect(wrongType.text, '参数 source 必须为字符串或对象');

      final brokenJson = await tools.call('save_source', <String, dynamic>{
        'source': '{"bookSourceUrl": ',
      });
      expect(brokenJson.isError, isTrue);
      expect(brokenJson.text, startsWith('书源解析失败：'));

      final multiJson = await tools.call('save_source', <String, dynamic>{
        'source': '[{"bookSourceUrl":"https://example.test/a","bookSourceName":"甲"},'
            '{"bookSourceUrl":"https://example.test/b","bookSourceName":"乙"}]',
      });
      expect(multiJson.isError, isTrue);
      expect(multiJson.text, '一次只能处理一个书源');

      final jsNoName = await tools.call('save_source', <String, dynamic>{
        'source': 'var s = { bookSourceUrl: "https://js.example.test/x" };',
        'format': 'js',
      });
      expect(jsNoName.isError, isTrue);
      expect(jsNoName.text, contains('bookSourceName'));

      final jsNoUrl = await tools.call('save_source', <String, dynamic>{
        'source': 'var s = { bookSourceName: "无地址" };',
        'format': 'js',
      });
      expect(jsNoUrl.isError, isTrue);
      expect(jsNoUrl.text, contains('bookSourceUrl'));

      // 地址格式非法/名称为空只是 warning：warning-only 源仍可创建草案。
      final warningOnly = await tools.call('save_source', <String, dynamic>{
        'source': '{"bookSourceUrl":"not-a-url","bookSourceName":"坏书源"}',
      });
      expect(warningOnly.isError, isFalse);
      final warningJson = jsonDecode(warningOnly.text) as Map<String, dynamic>;
      final warningDraft =
          await harness.draftService.get(warningJson['draftId'] as String);
      expect(warningDraft, isNotNull);
      expect(warningDraft!.candidate!.bookSourceUrl, 'not-a-url');
      expect(await services.repository.getAll(), isEmpty);

      // 真正 error 级别的问题（取值越界）仍拒绝保存且不创建草案。
      final invalidSource = await tools.call('save_source', <String, dynamic>{
        'source':
            '{"bookSourceUrl":"https://example.test/bad",'
            '"bookSourceName":"坏书源","bookSourceType":9}',
      });
      expect(invalidSource.isError, isTrue);
      expect(invalidSource.text, startsWith('书源校验失败：'));
      expect(await services.repository.getAll(), isEmpty);
      expect(await harness.draftService.list(), hasLength(1));
    });

    test('get_source 读取正式库书源；未找到返回错误', () async {
      await services.repository.save(searchSource());
      final fetched = await tools.call('get_source', <String, dynamic>{
        'url': testSourceUrl,
      });
      expect(fetched.isError, isFalse);
      expect(fetched.text, contains('"bookSourceName": "测试源"'));
      expect(fetched.text, contains('"bookSourceUrl": "$testSourceUrl"'));

      final missing = await tools.call('get_source', <String, dynamic>{
        'url': 'https://example.test/missing',
      });
      expect(missing.isError, isTrue);
      expect(missing.text, '未找到书源，请检查书源地址');
    });

    test('delete_sources 仅创建删除草案、不改正式库', () async {
      await services.repository.save(searchSource());
      await services.repository.save(
        BookSource.fromJson(minimalSampleJson()),
      );
      final before = await services.repository.getAll();
      expect(before, hasLength(2));

      final deleted = await tools.call('delete_sources', <String, dynamic>{
        'urls': <String>[testSourceUrl, ' $testSourceUrl ', sampleSourceUrlB, ''],
      });
      expect(deleted.isError, isFalse);
      final json = jsonDecode(deleted.text) as Map<String, dynamic>;
      expect(json['pending'], true);
      expect(json['partial'], false);
      expect(json['message'], '已创建删除草案，请在本机应用确认');
      final drafts = (json['drafts'] as List<dynamic>)
          .cast<Map<String, dynamic>>();
      expect(drafts, hasLength(2));
      expect(
        drafts.map((item) => item['url']).toSet(),
        <String>{testSourceUrl, sampleSourceUrlB},
      );
      for (final item in drafts) {
        expect(item['draftId'], isA<String>());
        expect(item['revision'], 1);
      }

      // 正式库保持不变。
      final remaining = await services.repository.getAll();
      expect(remaining, hasLength(2));
      expect(
        remaining.map((source) => source.bookSourceUrl).toSet(),
        <String>{testSourceUrl, sampleSourceUrlB},
      );
      // 草案为删除操作。
      final storedDrafts = await harness.draftService.list();
      expect(storedDrafts, hasLength(2));
      expect(storedDrafts.every((draft) => draft.operation.name == 'delete'), isTrue);
    });

    test('delete_sources 逐 URL 隔离：第 2 个 URL 失败时第 1 个草案已创建并随消息返回', () async {
      final dir = await Directory.systemTemp.createTemp('legado_mcp_delete_');
      final sep = Platform.pathSeparator;
      var draftWrites = 0;
      final draftsStore = AtomicJsonStore(
        '${dir.path}${sep}drafts.v1.json',
        hooks: AtomicStoreHooks(
          writeFile: (file, contents) async {
            if (file.path.contains('drafts.v1.json')) {
              if (draftWrites >= 1) {
                throw FileSystemException('注入写盘失败', file.path);
              }
              draftWrites += 1;
            }
            await file.writeAsString(contents, flush: true);
          },
        ),
      );
      final sourcesStore = AtomicJsonStore('${dir.path}${sep}sources.v1.json');
      final repository = await FileBookSourceRepository.open(sourcesStore);
      final seeded = createDefaultAppServices(
        config: mcpTestServicesConfig,
        repository: repository,
        innerHttpClient: FakeSourceHttpClient(
          <String, Object>{mcpTestSearchUrl: '<html></html>'},
        ),
        ruleEngine: FakeRuleEngine(keyedRules(mcpSearchRules())),
      );
      final draftService = await SourceDraftService.open(
        store: draftsStore,
        repository: repository,
        debugger: seeded.debugger,
        searchKeyword: mcpTestServicesConfig.checkerSearchKeyword,
      );
      final services = AppServices(
        repository: seeded.repository,
        validator: seeded.validator,
        ruleEngine: seeded.ruleEngine,
        cookieStore: seeded.cookieStore,
        httpLogStore: seeded.httpLogStore,
        httpClient: seeded.httpClient,
        parser: seeded.parser,
        debugger: seeded.debugger,
        checker: seeded.checker,
        draftService: draftService,
      );
      addTearDown(() async {
        try {
          await draftService.flush();
        } catch (_) {}
        services.close();
        try {
          await draftsStore.close();
        } catch (_) {}
        try {
          await sourcesStore.close();
        } catch (_) {}
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      });
      final deleteTools = McpTools(services: services);

      final result = await deleteTools.call('delete_sources', <String, dynamic>{
        'urls': <String>[
          'https://example.test/one',
          'https://example.test/two',
        ],
      });

      expect(result.isError, isTrue);
      final payload = jsonDecode(result.text) as Map<String, dynamic>;
      expect(payload['pending'], true);
      expect(payload['partial'], true);
      final created = (payload['drafts'] as List<dynamic>)
          .cast<Map<String, dynamic>>();
      expect(created, hasLength(1));
      expect(created.single['url'], 'https://example.test/one');
      final draftId = created.single['draftId'] as String;
      expect(result.text, contains(draftId));
      final failures = (payload['failures'] as List<dynamic>)
          .cast<Map<String, dynamic>>();
      expect(failures, hasLength(1));
      expect(failures.single['url'], 'https://example.test/two');
      expect(failures.single['error'], isNotEmpty);

      final stored = await draftService.list();
      expect(stored, hasLength(1));
      expect(stored.single.id, draftId);
      expect(stored.single.bookSourceUrl, 'https://example.test/one');
    });

    test('delete_sources 取消：阶段边界停止，保留已创建草案并返回 partial', () async {
      final dir = await Directory.systemTemp.createTemp(
        'legado_mcp_delete_cancel_',
      );
      final sep = Platform.pathSeparator;
      final token = McpCancelToken();
      var cancelledAtFirstWrite = false;
      final draftsStore = AtomicJsonStore(
        '${dir.path}${sep}drafts.v1.json',
        hooks: AtomicStoreHooks(
          writeFile: (file, contents) async {
            await file.writeAsString(contents, flush: true);
            final path = file.path.replaceAll('\\', '/');
            if (!cancelledAtFirstWrite &&
                path.contains('drafts.v1.json') &&
                contents.contains('https://example.test/one')) {
              cancelledAtFirstWrite = true;
              token.cancel();
            }
          },
        ),
      );
      final sourcesStore = AtomicJsonStore('${dir.path}${sep}sources.v1.json');
      final repository = await FileBookSourceRepository.open(sourcesStore);
      final seeded = createDefaultAppServices(
        config: mcpTestServicesConfig,
        repository: repository,
        innerHttpClient: FakeSourceHttpClient(
          <String, Object>{mcpTestSearchUrl: '<html></html>'},
        ),
        ruleEngine: FakeRuleEngine(keyedRules(mcpSearchRules())),
      );
      final draftService = await SourceDraftService.open(
        store: draftsStore,
        repository: repository,
        debugger: seeded.debugger,
        searchKeyword: mcpTestServicesConfig.checkerSearchKeyword,
      );
      final services = AppServices(
        repository: seeded.repository,
        validator: seeded.validator,
        ruleEngine: seeded.ruleEngine,
        cookieStore: seeded.cookieStore,
        httpLogStore: seeded.httpLogStore,
        httpClient: seeded.httpClient,
        parser: seeded.parser,
        debugger: seeded.debugger,
        checker: seeded.checker,
        draftService: draftService,
      );
      addTearDown(() async {
        try {
          await draftService.flush();
        } catch (_) {}
        services.close();
        try {
          await draftsStore.close();
        } catch (_) {}
        try {
          await sourcesStore.close();
        } catch (_) {}
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      });
      final deleteTools = McpTools(services: services);

      final result = await deleteTools.call(
        'delete_sources',
        <String, dynamic>{
          'urls': <String>[
            'https://example.test/one',
            'https://example.test/two',
          ],
        },
        McpCallContext(cancelToken: token),
      );

      expect(cancelledAtFirstWrite, isTrue);
      expect(result.isError, isTrue);
      expect(result.text, contains('已取消'));
      final payload = jsonDecode(result.text) as Map<String, dynamic>;
      expect(payload['cancelled'], true);
      expect(payload['pending'], true);
      expect(payload['partial'], true);
      expect(payload.containsKey('failures'), isFalse);
      final created = (payload['drafts'] as List<dynamic>)
          .cast<Map<String, dynamic>>();
      expect(created, hasLength(1));
      expect(created.single['url'], 'https://example.test/one');
      final stored = await draftService.list();
      expect(stored, hasLength(1));
      expect(stored.single.bookSourceUrl, 'https://example.test/one');
    });

    test('list_sources 摘要与关键词过滤（忽略大小写）', () async {
      await services.repository.save(searchSource());
      await services.repository.save(
        BookSource.fromJson(minimalSampleJson()),
      );

      final all = await tools.call('list_sources', <String, dynamic>{});
      expect(all.isError, isFalse);
      expect(all.text, startsWith('共 2 条'));
      expect(all.text, contains('测试源'));
      expect(all.text, contains('最小书源'));
      expect(all.text, contains('"isJsSource": false'));

      final byName = await tools.call('list_sources', <String, dynamic>{
        'search': '最小',
      });
      expect(byName.text, startsWith('共 1 条'));
      expect(byName.text, contains('最小书源'));
      expect(byName.text, isNot(contains('测试源')));

      final byUrl = await tools.call('list_sources', <String, dynamic>{
        'search': 'EXAMPLE.TEST/SOURCE/BETA',
      });
      expect(byUrl.text, startsWith('共 1 条'));
      expect(byUrl.text, contains('最小书源'));

      final none = await tools.call('list_sources', <String, dynamic>{
        'search': '不存在关键词',
      });
      expect(none.text, startsWith('共 0 条'));
    });
  });

  group('HTTP 日志工具', () {
    late AppServices services;
    late McpTools tools;

    setUp(() {
      services = buildMcpTestServices(
        initialSources: <BookSource>[searchSource()],
      );
      tools = McpTools(services: services);
    });

    tearDown(() => services.close());

    test('空日志、记录开关与详情查询', () async {
      final empty = await tools.call('get_http_logs', <String, dynamic>{});
      expect(empty.isError, isFalse);
      expect(empty.text, contains('最新 0 条'));
      expect(empty.text, contains('（空）'));

      final source = (await services.repository.getByUrl(testSourceUrl))!;
      await services.parser.search(source, 'abc');
      final entry = services.httpLogStore.list().first;

      final listed = await tools.call('get_http_logs', <String, dynamic>{
        'limit': 10,
      });
      expect(listed.isError, isFalse);
      expect(listed.text, contains('最新 1 条'));
      expect(listed.text, contains(mcpTestSearchUrl));
      expect(listed.text, contains('-> 200'));

      final detail = await tools.call('get_http_log', <String, dynamic>{
        'id': entry.id,
      });
      expect(detail.isError, isFalse);
      expect(detail.text, contains('url: $mcpTestSearchUrl'));
      expect(detail.text, contains('statusCode: 200'));

      final missing = await tools.call('get_http_log', <String, dynamic>{
        'id': 9999,
      });
      expect(missing.isError, isTrue);
      expect(missing.text, '未找到 HTTP 日志：9999');

      final off = await tools.call(
        'set_http_log_recording',
        <String, dynamic>{'enabled': false},
      );
      expect(off.isError, isFalse);
      expect(off.text, 'HTTP 日志记录已关闭');
      expect(services.httpLogStore.recording, isFalse);

      final whileOff = await tools.call('get_http_logs', <String, dynamic>{});
      expect(whileOff.text, contains('HTTP 日志记录未开启'));
      expect(whileOff.text, contains(mcpTestSearchUrl));

      final on = await tools.call(
        'set_http_log_recording',
        <String, dynamic>{'enabled': true},
      );
      expect(on.text, 'HTTP 日志记录已开启');
      expect(services.httpLogStore.recording, isTrue);
    });
  });

  group('Cookie 工具', () {
    late AppServices services;
    late McpTools tools;

    setUp(() {
      services = buildMcpTestServices();
      tools = McpTools(services: services);
    });

    tearDown(() => services.close());

    test('设置/合并/读取/清理', () async {
      final initial = await tools.call('get_cookies', <String, dynamic>{
        'url': 'https://example.test/book/1',
      });
      expect(initial.isError, isFalse);
      expect(initial.text, '（该域名没有 Cookie）');

      final set1 = await tools.call('set_cookie', <String, dynamic>{
        'url': 'https://example.test/book/1',
        'cookie': 'a=1; b=2',
      });
      expect(set1.isError, isFalse);
      expect(set1.text, 'Cookie 已写入');

      final read1 = await tools.call('get_cookies', <String, dynamic>{
        'url': 'https://example.test/other/path',
      });
      expect(read1.isError, isFalse);
      expect(read1.text, 'a=1; b=2');

      // 合并写入：同名覆盖，新名追加。
      final set2 = await tools.call('set_cookie', <String, dynamic>{
        'url': 'https://example.test/book/1',
        'cookie': 'b=3; c=4',
      });
      expect(set2.isError, isFalse);
      final read2 = await tools.call('get_cookies', <String, dynamic>{
        'url': 'https://example.test/',
      });
      expect(read2.text, 'a=1; b=3; c=4');

      final invalid = await tools.call('set_cookie', <String, dynamic>{
        'url': 'https://example.test/',
        'cookie': 'no-equals-sign',
      });
      expect(invalid.isError, isTrue);
      expect(invalid.text, '参数 cookie 必须包含有效的 name=value');

      final cleared = await tools.call('clear_cookies', <String, dynamic>{
        'url': 'https://example.test/',
      });
      expect(cleared.isError, isFalse);
      expect(cleared.text, 'Cookie 已清除');

      final afterClear = await tools.call('get_cookies', <String, dynamic>{
        'url': 'https://example.test/',
      });
      expect(afterClear.text, '（该域名没有 Cookie）');
    });

    test('缺失 url 返回参数错误', () async {
      final missing = await tools.call('get_cookies', <String, dynamic>{});
      expect(missing.isError, isTrue);
      expect(missing.text, '参数 url 不能为空');

      final missingCookie = await tools.call('set_cookie', <String, dynamic>{
        'url': 'https://example.test/',
      });
      expect(missingCookie.isError, isTrue);
      expect(missingCookie.text, '参数 cookie 不能为空');
    });
  });

  group('eval_js', () {
    late AppServices services;
    late McpTools tools;

    setUp(() {
      services = buildMcpTestServices(
        initialSources: <BookSource>[searchSource()],
      );
      tools = McpTools(services: services);
    });

    tearDown(() => services.close());

    test('当前未注入 JS 引擎，返回明确错误文本', () async {
      final result = await tools.call('eval_js', <String, dynamic>{
        'js': '1 + 1',
      });
      expect(result.isError, isTrue);
      expect(result.text, '当前未接入 JS 引擎，eval_js 暂不支持');
    });

    test('参数校验：缺 js / 超长 / url 不存在 / timeoutSec 类型', () async {
      final missing = await tools.call('eval_js', <String, dynamic>{});
      expect(missing.isError, isTrue);
      expect(missing.text, '参数 js 不能为空');

      final tooLong = await tools.call('eval_js', <String, dynamic>{
        'js': 'a' * (mcpEvalJsMaxBytes + 1),
      });
      expect(tooLong.isError, isTrue);
      expect(tooLong.text, '脚本不能超过 1 MiB');

      final missingSource = await tools.call('eval_js', <String, dynamic>{
        'js': '1',
        'url': 'https://example.test/missing',
      });
      expect(missingSource.isError, isTrue);
      expect(missingSource.text, '未找到书源，请检查书源地址');

      final badTimeout = await tools.call('eval_js', <String, dynamic>{
        'js': '1',
        'timeoutSec': 'x',
      });
      expect(badTimeout.isError, isTrue);
      expect(badTimeout.text, '参数 timeoutSec 必须为整数');
    });
  });

  group('check_source', () {
    test('四段汇总：通过 / 失败 / 无法校验', () async {
      final services = buildMcpTestServices(
        initialSources: <BookSource>[
          searchSource(),
          BookSource.fromJson(minimalSampleJson()),
          BookSource.fromJson(<String, dynamic>{
            'bookSourceUrl': 'https://js.example.test/source',
            'bookSourceName': 'JS 源',
            'mainJs': '// 纯 JS',
          }),
        ],
      );
      addTearDown(services.close);
      final tools = McpTools(services: services);

      final result = await tools.call('check_source', <String, dynamic>{
        'urls': <String>[
          testSourceUrl,
          sampleSourceUrlB,
          'https://js.example.test/source',
        ],
      });
      expect(result.isError, isFalse);
      expect(result.text, contains('失败（1）：'));
      expect(result.text, contains('通过（1）：'));
      expect(result.text, contains('无法校验（1）：'));
      expect(result.text, contains('未完成（0）：'));
      expect(
        result.text,
        contains('$sampleSourceUrlB：searchUrl 已配置但缺少 ruleSearch.bookList'),
      );
      expect(result.text, contains('https://js.example.test/source：纯 JS 书源暂不支持校验'));
      expect(result.text, contains('- $testSourceUrl'));
    });

    test('未找到书源与空/超限参数', () async {
      final services = buildMcpTestServices(
        initialSources: <BookSource>[searchSource()],
        config: const AppServicesConfig(
          checkerSearchKeyword: 'abc',
          checkerMaxUrls: 2,
          checkerPerSourceTimeout: Duration(seconds: 2),
        ),
      );
      addTearDown(services.close);
      final tools = McpTools(services: services);

      final missing = await tools.call('check_source', <String, dynamic>{
        'urls': <String>['https://example.test/missing'],
      });
      expect(missing.isError, isTrue);
      expect(missing.text, '未找到书源：https://example.test/missing');

      final empty = await tools.call('check_source', <String, dynamic>{
        'urls': <String>[],
      });
      expect(empty.isError, isTrue);
      expect(empty.text, '参数 urls 不能为空');

      final overLimit = await tools.call('check_source', <String, dynamic>{
        'urls': <String>['https://a.test', 'https://b.test', 'https://c.test'],
      });
      expect(overLimit.isError, isTrue);
      expect(overLimit.text, '单批最多校验 2 个书源');
    });
  });

  group('debug_source', () {
    test('搜索调试成功：返回日志汇总', () async {
      final services = buildMcpTestServices(
        initialSources: <BookSource>[searchSource()],
      );
      addTearDown(services.close);
      final tools = McpTools(services: services);

      final result = await tools.call('debug_source', <String, dynamic>{
        'url': testSourceUrl,
        'key': 'abc',
        'timeoutSec': 30,
      });
      expect(result.isError, isFalse);
      expect(result.text, contains('书源: 测试源（$testSourceUrl）'));
      expect(result.text, contains('开始搜索: abc'));
      expect(result.text, contains('结果数量: 2'));
      expect(
        result.text,
        contains('[1] 示例书籍 / 测试作者 / https://example.test/book/1'),
      );
      expect(services.debugger.isBusy, isFalse);
    });

    test('书源不存在与缺参数', () async {
      final services = buildMcpTestServices();
      addTearDown(services.close);
      final tools = McpTools(services: services);

      final missing = await tools.call('debug_source', <String, dynamic>{
        'url': 'https://example.test/missing',
        'key': 'abc',
      });
      expect(missing.isError, isTrue);
      expect(missing.text, '未找到书源，请检查书源地址');

      final missingKey = await tools.call('debug_source', <String, dynamic>{
        'url': testSourceUrl,
      });
      expect(missingKey.isError, isTrue);
      expect(missingKey.text, '参数 key 不能为空');
    });

    test('占用时返回占用提示，期间 check_source 同样被阻止，结束后释放', () async {
      final inner = GatedSourceHttpClient(<String, Object>{
        mcpTestSearchUrl: '<html></html>',
      });
      final services = buildMcpTestServices(
        initialSources: <BookSource>[searchSource()],
        innerHttpClient: inner,
      );
      addTearDown(services.close);
      final tools = McpTools(services: services);

      final first = tools.call('debug_source', <String, dynamic>{
        'url': testSourceUrl,
        'key': 'abc',
      });
      await _waitFor(() => inner.requests.isNotEmpty);

      final second = await tools.call('debug_source', <String, dynamic>{
        'url': testSourceUrl,
        'key': 'abc',
      });
      expect(second.isError, isTrue);
      expect(second.text, debugChannelBusyMessage);

      final check = await tools.call('check_source', <String, dynamic>{
        'urls': <String>[testSourceUrl],
      });
      expect(check.isError, isTrue);
      expect(check.text, debugChannelBusyMessage);

      inner.gate.complete();
      final firstResult = await first;
      expect(firstResult.isError, isFalse);
      expect(firstResult.text, contains('结果数量: 2'));
      expect(services.debugger.isBusy, isFalse);
    });

    test('取消令牌触发后返回已取消并释放通道', () async {
      final inner = GatedSourceHttpClient(<String, Object>{
        mcpTestSearchUrl: '<html></html>',
      });
      final services = buildMcpTestServices(
        initialSources: <BookSource>[searchSource()],
        innerHttpClient: inner,
      );
      addTearDown(services.close);
      final tools = McpTools(services: services);

      final token = McpCancelToken();
      final pending = tools.call(
        'debug_source',
        <String, dynamic>{'url': testSourceUrl, 'key': 'abc'},
        McpCallContext(cancelToken: token),
      );
      await _waitFor(() => inner.requests.isNotEmpty);
      expect(services.debugger.isBusy, isTrue);
      token.cancel();

      final result = await pending;
      expect(result.isError, isTrue);
      expect(result.text, '调试已取消');
      expect(services.debugger.isBusy, isFalse);
    });

    test('日志中的敏感 query 参数脱敏后返回', () async {
      final services = buildMcpTestServices(
        initialSources: <BookSource>[searchSource()],
      );
      addTearDown(services.close);
      final tools = McpTools(services: services);

      final result = await tools.call('debug_source', <String, dynamic>{
        'url': testSourceUrl,
        'key': 'http://x.test/y?token=abc',
      });
      expect(result.text, contains('token=***'));
      expect(result.text, isNot(contains('token=abc')));
    });
  });

  group('debug_source 草案与候选路径（草案语义）', () {
    late McpDraftTestHarness harness;
    late McpTools tools;

    setUp(() async {
      harness = await buildMcpDraftTestServices(
        rules: mcpVerifyRules(),
        routes: mcpVerifyRoutes(),
      );
      tools = McpTools(services: harness.services);
    });

    tearDown(() => harness.dispose());

    test('候选书源（source 对象/JSON）先创建草案再验证，返回 verified 与 stages', () async {
      final result = await tools.call('debug_source', <String, dynamic>{
        'source': mcpVerifyCandidate().toJson(),
      });
      expect(result.isError, isFalse);
      final json = jsonDecode(result.text) as Map<String, dynamic>;
      expect(json['verified'], true);
      expect(json['status'], 'verified');
      expect(json['state'], 1000);
      expect(json['draftId'], isA<String>());
      expect(json['revision'], 1);
      expect(json['durationMs'], isA<int>());
      final stages = (json['stages'] as List).cast<Map<String, dynamic>>();
      expect(
        stages.map((stage) => stage['stage']).toList(),
        <String>['search', 'bookInfo', 'toc', 'content'],
      );
      expect(stages.every((stage) => stage['ok'] == true), isTrue);
      expect((json['logs'] as List), hasLength(4));
      // 候选路径只建草案，不写正式库。
      expect(await harness.services.repository.getAll(), isEmpty);
      final draft = await harness.draftService.get(json['draftId'] as String);
      expect(draft!.status.name, 'verified');
      expect(draft.verifiedAgainstRevision, harness.repository.revision);
    });

    test('候选源验证失败返回 isError 且 verified=false，不写正式库', () async {
      final failing = await buildMcpDraftTestServices(
        rules: mcpVerifyRules(),
        routes: <String, Object>{},
      );
      addTearDown(failing.dispose);
      final failingTools = McpTools(services: failing.services);

      final result = await failingTools.call('debug_source', <String, dynamic>{
        'sourceJson': jsonEncode(mcpVerifyCandidate().toJson()),
        'format': 'json',
      });
      expect(result.isError, isTrue);
      expect(result.text, contains('候选验证未通过'));
      expect(result.text, contains('"verified": false'));
      expect(result.text, contains('"status": "failed"'));
      expect(result.text, contains('"state": -1'));
      final drafts = await failing.draftService.list();
      expect(drafts, hasLength(1));
      expect(drafts.single.status.name, 'failed');
      expect(await failing.services.repository.getAll(), isEmpty);
    });

    test('draftId 路径对已有草案执行验证并返回 verified/stages', () async {
      final draft = await harness.draftService.createDraft(
        mcpVerifyCandidate(),
      );
      final result = await tools.call('debug_source', <String, dynamic>{
        'draftId': draft.id,
      });
      expect(result.isError, isFalse);
      final json = jsonDecode(result.text) as Map<String, dynamic>;
      expect(json['draftId'], draft.id);
      expect(json['revision'], 1);
      expect(json['verified'], true);
      expect(json['stages'], hasLength(4));
      // 不新建草案。
      expect(await harness.draftService.list(), hasLength(1));
    });

    test('draftId 不存在与同时传 source 返回错误', () async {
      final missing = await tools.call('debug_source', <String, dynamic>{
        'draftId': 'draft-missing',
      });
      expect(missing.isError, isTrue);
      expect(missing.text, '草案不存在：draft-missing');

      final both = await tools.call('debug_source', <String, dynamic>{
        'draftId': 'draft-missing',
        'source': mcpVerifyCandidate().toJson(),
      });
      expect(both.isError, isTrue);
      expect(both.text, 'draftId 与 source 不能同时提供');
    });

    test('仅 url + key 路径保持既有调试行为且不创建草案', () async {
      await harness.services.repository.save(searchSource());
      final result = await tools.call('debug_source', <String, dynamic>{
        'url': testSourceUrl,
        'key': 'abc',
      });
      expect(result.isError, isFalse);
      expect(result.text, contains('结果数量: 2'));
      expect(await harness.draftService.list(), isEmpty);
    });

    test('debug_source 复用多源数组报文返回通用文案（不绑定工具名）', () async {
      final result = await tools.call('debug_source', <String, dynamic>{
        'source': '[{"bookSourceUrl":"https://example.test/a","bookSourceName":"甲"},'
            '{"bookSourceUrl":"https://example.test/b","bookSourceName":"乙"}]',
      });
      expect(result.isError, isTrue);
      expect(result.text, '一次只能处理一个书源');
    });

    test('applied 草案不可重新验证：debug_source(draftId) 返回 isError 且状态不变', () async {
      final created = await tools.call('debug_source', <String, dynamic>{
        'source': mcpVerifyCandidate().toJson(),
      });
      expect(created.isError, isFalse);
      final draftId =
          (jsonDecode(created.text) as Map<String, dynamic>)['draftId']
              as String;

      // 确认前：草案不进入正式库，MCP 读不到、列表也不含该源。
      final hiddenGet = await tools.call('get_source', <String, dynamic>{
        'url': mcpVerifyCandidateUrl,
      });
      expect(hiddenGet.isError, isTrue);
      expect(hiddenGet.text, '未找到书源，请检查书源地址');
      final hiddenList = await tools.call('list_sources', <String, dynamic>{});
      expect(hiddenList.isError, isFalse);
      expect(hiddenList.text, startsWith('共 0 条'));

      // 本机确认（MCP 不暴露 confirm 工具）。
      await harness.draftService.confirm(draftId, expectedRevision: 1);
      final before = (await harness.draftService.get(draftId))!;
      expect(before.status, DraftStatus.applied);

      // 确认后：MCP get_source 可读候选内容，list_sources 出现该源。
      final visibleGet = await tools.call('get_source', <String, dynamic>{
        'url': mcpVerifyCandidateUrl,
      });
      expect(visibleGet.isError, isFalse);
      expect(visibleGet.text, contains('"bookSourceName": "候选源"'));
      expect(visibleGet.text, contains('"bookSourceUrl": "$mcpVerifyCandidateUrl"'));
      final visibleList = await tools.call('list_sources', <String, dynamic>{});
      expect(visibleList.isError, isFalse);
      expect(visibleList.text, startsWith('共 1 条'));
      expect(visibleList.text, contains('候选源'));
      expect(tools.hasTool('confirm_draft'), isFalse);
      expect(tools.hasTool('cancel_draft'), isFalse);

      final rejected = await tools.call('debug_source', <String, dynamic>{
        'draftId': draftId,
      });
      expect(rejected.isError, isTrue);
      expect(rejected.text, '草案已确认保存，不能重新验证');

      final after = (await harness.draftService.get(draftId))!;
      expect(after.status, DraftStatus.applied);
      expect(after.revision, before.revision);
      expect(after.verification!.verified, isTrue);
    });

    test('debug_source(draftId) 取消：验证中止、草案保持验证前状态、返回 isError 已取消', () async {
      final gated = GatedSourceHttpClient(mcpVerifyRoutes());
      final cancelHarness = await buildMcpDraftTestServices(
        innerHttpClient: gated,
      );
      addTearDown(cancelHarness.dispose);
      final cancelTools = McpTools(services: cancelHarness.services);
      final created = await cancelHarness.draftService.createDraft(
        mcpVerifyCandidate(),
      );

      final token = McpCancelToken();
      final pending = cancelTools.call(
        'debug_source',
        <String, dynamic>{'draftId': created.id},
        McpCallContext(cancelToken: token),
      );
      await _waitFor(() => gated.requests.isNotEmpty);
      token.cancel();
      gated.gate.complete();
      final result = await pending;

      expect(result.isError, isTrue);
      expect(result.text, startsWith('已取消'));
      final after = (await cancelHarness.draftService.get(created.id))!;
      expect(after.status, DraftStatus.unverified);
      expect(after.verification, isNull);
      expect(after.verifiedAgainstRevision, isNull);
      expect(after.lastError, isNull);
    });

    test('debug_source(source) 候选路径取消：草案保持 unverified，不记为失败', () async {
      final gated = GatedSourceHttpClient(mcpVerifyRoutes());
      final cancelHarness = await buildMcpDraftTestServices(
        innerHttpClient: gated,
      );
      addTearDown(cancelHarness.dispose);
      final cancelTools = McpTools(services: cancelHarness.services);

      final token = McpCancelToken();
      final pending = cancelTools.call(
        'debug_source',
        <String, dynamic>{'source': mcpVerifyCandidate().toJson()},
        McpCallContext(cancelToken: token),
      );
      await _waitFor(() => gated.requests.isNotEmpty);
      token.cancel();
      gated.gate.complete();
      final result = await pending;

      expect(result.isError, isTrue);
      expect(result.text, startsWith('已取消'));
      final drafts = await cancelHarness.draftService.list();
      expect(drafts, hasLength(1));
      expect(drafts.single.status, DraftStatus.unverified);
      expect(drafts.single.verification, isNull);
    });
  });

  group('list_drafts / get_draft', () {
    late McpDraftTestHarness harness;
    late McpTools tools;

    setUp(() async {
      harness = await buildMcpDraftTestServices();
      tools = McpTools(services: harness.services);
    });

    tearDown(() => harness.dispose());

    test('list_drafts 返回摘要并按 updatedAt 倒序（忽略额外键）', () async {
      final first = await harness.draftService.createDraft(searchSource());
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final second = await harness.draftService.createDraft(
        BookSource.fromJson(<String, dynamic>{
          ...mcpVerifyCandidate().toJson(),
          'bookSourceUrl': 'https://example.test/candidate',
        }),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final third = await harness.draftService.createDeleteDraft(
        'https://example.test/source/beta',
      );

      final result = await tools.call('list_drafts', <String, dynamic>{
        'ignored': true,
      });
      expect(result.isError, isFalse);
      final json = jsonDecode(result.text) as Map<String, dynamic>;
      final drafts = (json['drafts'] as List).cast<Map<String, dynamic>>();
      expect(
        drafts.map((draft) => draft['id']).toList(),
        <String>[third.id, second.id, first.id],
      );
      expect(
        drafts.map((draft) => draft['operation']).toList(),
        <String>['delete', 'upsert', 'upsert'],
      );
      final newest = drafts.first;
      expect(newest['bookSourceUrl'], 'https://example.test/source/beta');
      expect(newest['name'], '');
      expect(newest['revision'], 1);
      expect(newest['status'], 'unverified');
      expect(newest['verified'], false);
      expect(DateTime.tryParse(newest['updatedAt'] as String), isNotNull);
      expect(drafts[2]['verified'], false);
    });

    test('get_draft 返回完整草案；验证失败后 errors 带原因', () async {
      final draft = await harness.draftService.createDraft(
        mcpVerifyCandidate(),
      );
      final before = await tools.call('get_draft', <String, dynamic>{
        'id': draft.id,
      });
      expect(before.isError, isFalse);
      final beforeJson = jsonDecode(before.text) as Map<String, dynamic>;
      expect(beforeJson['id'], draft.id);
      expect(beforeJson['operation'], 'upsert');
      expect(beforeJson['candidate'], isA<Map<String, dynamic>>());
      expect(
        (beforeJson['candidate'] as Map)['bookSourceUrl'],
        mcpVerifyCandidateUrl,
      );
      expect(beforeJson['verification'], isNull);
      expect(beforeJson['verifiedAgainstRevision'], isNull);
      expect(beforeJson['errors'], isEmpty);

      // 默认路由缺少详情/目录/正文地址 → 验证失败，errors 携带原因。
      final verified = await harness.draftService.verifyDraft(
        draft.id,
        timeout: const Duration(seconds: 2),
      );
      expect(verified.status.name, 'failed');
      final failed = await tools.call('get_draft', <String, dynamic>{
        'id': draft.id,
      });
      expect(failed.isError, isFalse);
      final failedJson = jsonDecode(failed.text) as Map<String, dynamic>;
      expect(failedJson['status'], 'failed');
      expect(failedJson['errors'] as List, isNotEmpty);
      final verification = failedJson['verification'] as Map<String, dynamic>;
      expect(verification['verified'], false);
      expect(verification['stages'] as List, isNotEmpty);
      expect(failedJson['verifiedAgainstRevision'], isNull);
    });

    test('get_draft 显示验证成功阶段与 verifiedAgainstRevision', () async {
      final ok = await buildMcpDraftTestServices(
        rules: mcpVerifyRules(),
        routes: mcpVerifyRoutes(),
      );
      addTearDown(ok.dispose);
      final okTools = McpTools(services: ok.services);
      final draft = await ok.draftService.createDraft(mcpVerifyCandidate());
      await ok.draftService.verifyDraft(
        draft.id,
        timeout: const Duration(seconds: 2),
      );

      final result = await okTools.call('get_draft', <String, dynamic>{
        'id': draft.id,
      });
      expect(result.isError, isFalse);
      final json = jsonDecode(result.text) as Map<String, dynamic>;
      expect(json['status'], 'verified');
      expect(
        json['verifiedAgainstRevision'],
        ok.repository.revision,
      );
      final verification = json['verification'] as Map<String, dynamic>;
      expect(verification['verified'], true);
      final stages = (verification['stages'] as List)
          .cast<Map<String, dynamic>>();
      expect(
        stages.map((stage) => stage['stage']).toList(),
        <String>['search', 'bookInfo', 'toc', 'content'],
      );
      expect(json['errors'], isEmpty);
    });

    test('get_draft 不存在 / 缺 id 返回错误', () async {
      final missing = await tools.call('get_draft', <String, dynamic>{
        'id': 'nope',
      });
      expect(missing.isError, isTrue);
      expect(missing.text, '草案不存在：nope');

      final noId = await tools.call('get_draft', <String, dynamic>{});
      expect(noId.isError, isTrue);
      expect(noId.text, '参数 id 不能为空');
    });
  });

  group('草案服务未启用', () {
    test('save_source / delete_sources / debug_source 草案路径与草案查询返回 isError', () async {
      final services = buildMcpTestServices(
        initialSources: <BookSource>[searchSource()],
      );
      addTearDown(services.close);
      final tools = McpTools(services: services);

      final saved = await tools.call('save_source', <String, dynamic>{
        'source':
            '{"bookSourceUrl":"https://example.test/new","bookSourceName":"新源"}',
      });
      expect(saved.isError, isTrue);
      expect(saved.text, contains('草案服务未启用'));
      expect(await services.repository.getAll(), hasLength(1));

      final deleted = await tools.call('delete_sources', <String, dynamic>{
        'urls': <String>[testSourceUrl],
      });
      expect(deleted.isError, isTrue);
      expect(deleted.text, contains('草案服务未启用'));
      expect(await services.repository.getAll(), hasLength(1));

      final debugCandidate = await tools.call(
        'debug_source',
        <String, dynamic>{
          'source':
              '{"bookSourceUrl":"https://example.test/new","bookSourceName":"新源"}',
        },
      );
      expect(debugCandidate.isError, isTrue);
      expect(debugCandidate.text, contains('草案服务未启用'));

      final debugDraft = await tools.call('debug_source', <String, dynamic>{
        'draftId': 'draft-1',
      });
      expect(debugDraft.isError, isTrue);
      expect(debugDraft.text, contains('草案服务未启用'));

      final list = await tools.call('list_drafts', <String, dynamic>{});
      expect(list.isError, isTrue);
      expect(list.text, contains('草案服务未启用'));

      final get = await tools.call('get_draft', <String, dynamic>{
        'id': 'draft-1',
      });
      expect(get.isError, isTrue);
      expect(get.text, contains('草案服务未启用'));
    });
  });

  group('Cookie 持久化（PersistableCookieStore）', () {
    test('set_cookie / clear_cookies 等待 flush；失败返回 isError 且不静默成功', () async {
      final store = FakePersistableCookieStore();
      final services = buildMcpTestServices(cookieStore: store);
      addTearDown(services.close);
      final tools = McpTools(services: services);

      final ok = await tools.call('set_cookie', <String, dynamic>{
        'url': 'https://example.test/',
        'cookie': 'a=1',
      });
      expect(ok.isError, isFalse);
      expect(ok.text, 'Cookie 已写入');
      expect(store.flushCount, 1);

      final clearOk = await tools.call('clear_cookies', <String, dynamic>{
        'url': 'https://example.test/',
      });
      expect(clearOk.isError, isFalse);
      expect(clearOk.text, 'Cookie 已清除');
      expect(store.flushCount, 2);

      store.failFlush = true;
      final failedSet = await tools.call('set_cookie', <String, dynamic>{
        'url': 'https://example.test/',
        'cookie': 'b=2',
      });
      expect(failedSet.isError, isTrue);
      expect(failedSet.text, 'Cookie 已写入内存但持久化失败，请重试');
      // 内存已写入且明确报错（不静默成功）。
      expect(
        services.cookieStore.getCookieHeader('https://example.test/'),
        contains('b=2'),
      );
      expect(store.flushCount, 3);

      final failedClear = await tools.call('clear_cookies', <String, dynamic>{
        'url': 'https://example.test/',
      });
      expect(failedClear.isError, isTrue);
      expect(failedClear.text, 'Cookie 已从内存清除但持久化失败，请重试');
      expect(store.flushCount, 4);
    });
  });

  group('McpAccessPolicy 与配置', () {
    test('token 校验', () {
      final noToken = McpAccessPolicy.fromConfig(
        const McpServerConfig(),
      );
      expect(noToken.tokenRequired, isFalse);
      expect(noToken.allowsToken(null), isTrue);

      final withToken = McpAccessPolicy.fromConfig(
        const McpServerConfig(token: 'secret'),
      );
      expect(withToken.tokenRequired, isTrue);
      expect(withToken.allowsToken('secret'), isTrue);
      expect(withToken.allowsToken(' secret '), isTrue);
      expect(withToken.allowsToken('\tsecret\n'), isTrue);
      expect(withToken.allowsToken('wrong'), isFalse);
      expect(withToken.allowsToken(' secret x '), isFalse);
      expect(withToken.allowsToken(null), isFalse);
      expect(withToken.allowsToken(''), isFalse);

      // 空白 token 视为未配置。
      final blankToken = McpAccessPolicy.fromConfig(
        const McpServerConfig(token: '   '),
      );
      expect(blankToken.tokenRequired, isFalse);
      expect(blankToken.allowsToken(null), isTrue);
      expect(const McpServerConfig(token: '   ').tokenRequired, isFalse);
    });

    test('Host 与 Origin 白名单', () {
      final policy = McpAccessPolicy.fromConfig(
        const McpServerConfig(extraAllowedHosts: <String>['dev.lan']),
      );
      expect(policy.allowsHost('127.0.0.1:1236'), isTrue);
      expect(policy.allowsHost('localhost:1236'), isTrue);
      expect(policy.allowsHost('[::1]:1236'), isTrue);
      expect(policy.allowsHost('dev.lan:1236'), isTrue);
      expect(policy.allowsHost('evil.test'), isFalse);
      expect(policy.allowsHost(null), isFalse);

      // 严格回环：前缀伪造必须拒绝。
      expect(policy.allowsHost('127.0.0.1.evil.com:1236'), isFalse);
      expect(policy.allowsHost('localhost.evil.com:1236'), isFalse);
      expect(policy.allowsHost('127.0.0.1.attacker.test'), isFalse);

      expect(policy.allowsOrigin(null), isTrue);
      expect(policy.allowsOrigin('http://localhost:3000'), isTrue);
      expect(policy.allowsOrigin('https://127.0.0.1:8080'), isTrue);
      expect(policy.allowsOrigin('http://dev.lan:8080'), isTrue);
      expect(policy.allowsOrigin('http://evil.test'), isFalse);
      expect(policy.allowsOrigin('http://127.0.0.1.evil.com'), isFalse);
      expect(policy.allowsOrigin('http://localhost.evil.com'), isFalse);
      expect(policy.allowsOrigin('file://localhost'), isFalse);
      expect(policy.allowsOrigin('not a url'), isFalse);
      // 默认绑定回环地址：Origin 不放行局域网 IPv4。
      expect(policy.allowsOrigin('http://192.168.1.5:8080'), isFalse);

      expect(policy.allowsOriginValues(null), isTrue);
      expect(policy.allowsOriginValues(const <String>[]), isTrue);
      expect(
        policy.allowsOriginValues(const <String>['http://127.0.0.1:1236']),
        isTrue,
      );
      expect(
        policy.allowsOriginValues(const <String>[
          'http://127.0.0.1:1236',
          'http://evil.test',
        ]),
        isFalse,
      );
      expect(
        policy.allowsOriginValues(const <String>[
          'http://127.0.0.1:1236',
          'http://127.0.0.1:1236',
        ]),
        isFalse,
      );
    });
  });
}

/// 轮询等待条件成立（仅用于等待 fake 客户端收到请求，避免固定 sleep）。
Future<void> _waitFor(bool Function() condition) async {
  for (var i = 0; i < 400; i++) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  fail('等待条件超时');
}
