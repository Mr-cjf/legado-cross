/// JS worker 协议编解码（[js_worker_protocol.dart]）测试。
///
/// 覆盖：
/// - 归一化：原始类型、List/Iterable、Map（含非 String 键）、不可发送对象
///   转文本、严格模式报错、循环引用与共享引用；
/// - `JsDiagnostic` / `SourceRequest` / `SourceResponse` / `StoredCookie`
///   往返与字段类型校验；
/// - `JsEvalRequest` / `JsEvalResult` 往返、默认值、协议版本、缺失/非法类型
///   脱敏报错、options / capabilities / snapshots / context 子集；
/// - `writes` 与 `toasts` 编解码；
/// - 分区差量（`JsPartitionDelta`）与磁盘缓存条目（`JsDiskCacheEntry`）
///   编解码：只承载本次求值真正改写的键，磁盘条目带剩余 TTL。
library;

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/contracts/source_http_client.dart';
import 'package:legado_cross/core/engine/in_memory_cookie_store.dart';
import 'package:legado_cross/core/engine/js_worker_protocol.dart';

void main() {
  group('normalizeJsWorkerData', () {
    test('null/bool/num/String 原样保留', () {
      expect(normalizeJsWorkerData(null), isNull);
      expect(normalizeJsWorkerData(true), isTrue);
      expect(normalizeJsWorkerData(false), isFalse);
      expect(normalizeJsWorkerData(42), 42);
      expect(normalizeJsWorkerData(1.5), 1.5);
      expect(normalizeJsWorkerData('文本'), '文本');
    });

    test('List 与 Iterable 递归归一化为 List', () {
      final result = normalizeJsWorkerData(<Object?>[
        1,
        'a',
        <String, Object?>{'k': true},
        <int>{2, 3},
      ]);
      expect(result, isA<List<Object?>>());
      final list = result! as List<Object?>;
      expect(list[0], 1);
      expect(list[1], 'a');
      expect(list[2], <String, Object?>{'k': true});
      expect(list[3], isA<List<Object?>>());
      expect((list[3]! as List<Object?>).toSet(), <Object?>{2, 3});
    });

    test('Map 递归归一化并把非 String 键转成文本', () {
      final result = normalizeJsWorkerData(<Object?, Object?>{
        1: '一',
        'nested': <Object?, Object?>{
          true: <Object?>[1, 2],
        },
      });
      expect(result, isA<Map<String, Object?>>());
      final map = result! as Map<String, Object?>;
      expect(map['1'], '一');
      expect(map['nested'], <String, Object?>{
        'true': <Object?>[1, 2],
      });
    });

    test('不可发送对象默认转成 toString 文本', () {
      String getVariable() => 'v';
      final when = DateTime.utc(2024, 1, 2);
      final result = normalizeJsWorkerData(<String, Object?>{
        'getVariable': getVariable,
        'when': when,
        'secret': const _SecretValue(),
      });
      final map = result! as Map<String, Object?>;
      expect(map['getVariable'], getVariable.toString());
      expect(map['when'], when.toString());
      expect(map['secret'], 'secret-token');
    });

    test('strict 模式下不可发送对象抛协议异常且不回显值原文', () {
      expect(
        () => normalizeJsWorkerData(const _SecretValue(), strict: true),
        throwsA(
          isA<JsWorkerProtocolException>().having(
            (error) => error.message,
            'message',
            allOf(contains('值类型不可发送'), isNot(contains('secret-token'))),
          ),
        ),
      );
      expect(
        () => normalizeJsWorkerData(<String, Object?>{
          'fn': () => null,
        }, strict: true),
        throwsA(isA<JsWorkerProtocolException>()),
      );
    });

    test('循环引用在非严格模式转成 [Circular]，共享引用不误判', () {
      final list = <Object?>[];
      list.add(list);
      expect(normalizeJsWorkerData(list), <Object?>['[Circular]']);

      final map = <String, Object?>{};
      map['self'] = map;
      expect(normalizeJsWorkerData(map), <String, Object?>{
        'self': '[Circular]',
      });

      final shared = <String, Object?>{'a': 1};
      expect(normalizeJsWorkerData(<Object?>[shared, shared]), <Object?>[
        <String, Object?>{'a': 1},
        <String, Object?>{'a': 1},
      ]);
    });

    test('strict 模式下循环引用抛协议异常', () {
      final list = <Object?>[];
      list.add(list);
      expect(
        () => normalizeJsWorkerData(list, strict: true),
        throwsA(isA<JsWorkerProtocolException>()),
      );
    });
  });

  group('JsDiagnostic 编解码', () {
    test('全字段往返', () {
      const diagnostic = JsDiagnostic(
        code: RuleDiagnosticCode.jsException,
        message: '脚本失败',
        capability: 'js',
        className: 'Packages.java.Time',
        member: 'now',
        ruleField: 'ruleSearch.name',
        scriptLine: 3,
        scriptCol: 5,
        elapsedMs: 12,
        jsStack: <String>['at <anonymous>:1', 'at run'],
        errorType: 'TypeError',
        reasonCode: 'unsupportedOverload',
      );
      final encoded = encodeJsDiagnostic(diagnostic);
      final decoded = decodeJsDiagnostic(encoded);
      expect(decoded.code, diagnostic.code);
      expect(decoded.message, diagnostic.message);
      expect(decoded.capability, diagnostic.capability);
      expect(decoded.className, diagnostic.className);
      expect(decoded.member, diagnostic.member);
      expect(decoded.ruleField, diagnostic.ruleField);
      expect(decoded.scriptLine, diagnostic.scriptLine);
      expect(decoded.scriptCol, diagnostic.scriptCol);
      expect(decoded.elapsedMs, diagnostic.elapsedMs);
      expect(decoded.jsStack, diagnostic.jsStack);
      expect(decoded.errorType, diagnostic.errorType);
      expect(decoded.reasonCode, diagnostic.reasonCode);
    });

    test('仅必填字段时省略可选键，解码为 null', () {
      const diagnostic = JsDiagnostic(
        code: RuleDiagnosticCode.noMatch,
        message: '无匹配',
      );
      final encoded = encodeJsDiagnostic(diagnostic);
      expect(encoded.keys.toSet(), <String>{'code', 'message'});
      final decoded = decodeJsDiagnostic(encoded);
      expect(decoded.capability, isNull);
      expect(decoded.jsStack, isNull);
      expect(decoded.isError, isFalse);
    });

    test('必填字段缺失或类型非法时抛协议异常', () {
      expect(
        () => decodeJsDiagnostic(<String, Object?>{
          'code': RuleDiagnosticCode.jsException,
        }),
        throwsA(isA<JsWorkerProtocolException>()),
      );
      expect(
        () => decodeJsDiagnostic(<String, Object?>{'code': 1, 'message': 'x'}),
        throwsA(isA<JsWorkerProtocolException>()),
      );
      expect(
        () => decodeJsDiagnostic(<String, Object?>{
          'code': RuleDiagnosticCode.jsException,
          'message': 'x',
          'jsStack': <Object?>[1],
        }),
        throwsA(isA<JsWorkerProtocolException>()),
      );
    });
  });

  group('SourceRequest 编解码', () {
    test('关键字段往返', () {
      const request = SourceRequest(
        url: 'https://example.test/search?q=1',
        method: 'POST',
        headers: <String, String>{'Accept': 'text/html', 'X-Api': 'v1'},
        body: 'q=1',
        bodyBytes: <int>[1, 2, 255],
        charset: 'gbk',
        timeout: Duration(milliseconds: 1500),
        followRedirects: false,
        proxy: 'socks5://127.0.0.1:1080',
        enabledCookieJar: false,
        maxResponseBytes: 1048576,
      );
      final decoded = decodeSourceRequest(encodeSourceRequest(request));
      expect(decoded.url, request.url);
      expect(decoded.method, request.method);
      expect(decoded.headers, request.headers);
      expect(decoded.body, request.body);
      expect(decoded.bodyBytes, <int>[1, 2, 255]);
      expect(decoded.charset, request.charset);
      expect(decoded.timeout, request.timeout);
      expect(decoded.followRedirects, isFalse);
      expect(decoded.proxy, request.proxy);
      expect(decoded.enabledCookieJar, isFalse);
      expect(decoded.maxResponseBytes, request.maxResponseBytes);
    });

    test('dnsIp / dnsIps 往返', () {
      const request = SourceRequest(
        url: 'https://example.test/',
        dnsIp: '203.0.113.5',
        dnsIps: <String>['203.0.113.5', '203.0.113.6'],
      );
      final decoded = decodeSourceRequest(encodeSourceRequest(request));
      expect(decoded.dnsIp, '203.0.113.5');
      expect(decoded.dnsIps, <String>['203.0.113.5', '203.0.113.6']);
      expect(decoded.proxy, isNull);
    });

    test('缺失可选字段时使用 SourceRequest 默认值', () {
      const request = SourceRequest(url: 'https://example.test/');
      final encoded = encodeSourceRequest(request);
      expect(encoded.containsKey('body'), isFalse);
      expect(encoded.containsKey('bodyBytes'), isFalse);
      expect(encoded.containsKey('charset'), isFalse);
      expect(encoded.containsKey('proxy'), isFalse);
      expect(encoded.containsKey('dnsIp'), isFalse);
      expect(encoded.containsKey('dnsIps'), isFalse);
      expect(encoded.containsKey('maxResponseBytes'), isFalse);

      final decoded = decodeSourceRequest(<String, Object?>{
        'url': 'https://example.test/',
      });
      expect(decoded.method, SourceRequest.defaultMethod);
      expect(decoded.headers, isEmpty);
      expect(decoded.timeout, SourceRequest.defaultTimeout);
      expect(decoded.followRedirects, SourceRequest.defaultFollowRedirects);
      expect(decoded.enabledCookieJar, SourceRequest.defaultEnabledCookieJar);
      expect(decoded.body, isNull);
      expect(decoded.bodyBytes, isNull);
      expect(decoded.maxResponseBytes, isNull);
    });

    test('必填字段缺失或取值范围非法时抛协议异常', () {
      expect(
        () => decodeSourceRequest(<String, Object?>{'url': 1}),
        throwsA(isA<JsWorkerProtocolException>()),
      );
      expect(
        () =>
            decodeSourceRequest(<String, Object?>{'url': 'u', 'timeoutMs': -1}),
        throwsA(isA<JsWorkerProtocolException>()),
      );
      expect(
        () => decodeSourceRequest(<String, Object?>{
          'url': 'u',
          'maxResponseBytes': 0,
        }),
        throwsA(isA<JsWorkerProtocolException>()),
      );
      expect(
        () => decodeSourceRequest(<String, Object?>{
          'url': 'u',
          'headers': <String, Object?>{'a': 1},
        }),
        throwsA(isA<JsWorkerProtocolException>()),
      );
    });
  });

  group('SourceResponse 编解码', () {
    test('关键字段往返，bodyBytes 还原为 Uint8List', () {
      final response = SourceResponse(
        url: 'https://example.test/page',
        statusCode: 200,
        body: '正文',
        headers: <String, String>{'content-type': 'text/html'},
        setCookieHeaders: <String>['sid=abc; Path=/'],
        contentType: 'text/html; charset=utf-8',
        charset: 'utf-8',
        bodyBytes: Uint8List.fromList(<int>[1, 2, 3]),
        duration: const Duration(milliseconds: 150),
      );
      final decoded = decodeSourceResponse(encodeSourceResponse(response));
      expect(decoded.url, response.url);
      expect(decoded.statusCode, 200);
      expect(decoded.body, '正文');
      expect(decoded.headers, <String, String>{'content-type': 'text/html'});
      expect(decoded.setCookieHeaders, <String>['sid=abc; Path=/']);
      expect(decoded.contentType, response.contentType);
      expect(decoded.charset, response.charset);
      expect(decoded.bodyBytes, isA<Uint8List>());
      expect(decoded.bodyBytes, <int>[1, 2, 3]);
      expect(decoded.duration, const Duration(milliseconds: 150));
      expect(decoded.isSuccess, isTrue);
    });

    test('缺失可选字段时使用默认值', () {
      final encoded = encodeSourceResponse(
        const SourceResponse(url: 'u', statusCode: 404, body: 'b'),
      );
      expect(encoded.containsKey('contentType'), isFalse);
      expect(encoded.containsKey('charset'), isFalse);
      expect(encoded.containsKey('bodyBytes'), isFalse);
      final decoded = decodeSourceResponse(encoded);
      expect(decoded.headers, isEmpty);
      expect(decoded.setCookieHeaders, isEmpty);
      expect(decoded.contentType, isNull);
      expect(decoded.charset, isNull);
      expect(decoded.bodyBytes, isNull);
      expect(decoded.duration, Duration.zero);
      expect(decoded.isSuccess, isFalse);
    });

    test('必填字段缺失或类型非法时抛协议异常', () {
      expect(
        () => decodeSourceResponse(<String, Object?>{'url': 'u', 'body': 'b'}),
        throwsA(isA<JsWorkerProtocolException>()),
      );
      expect(
        () => decodeSourceResponse(<String, Object?>{
          'url': 'u',
          'statusCode': 200,
          'body': 1,
        }),
        throwsA(isA<JsWorkerProtocolException>()),
      );
      expect(
        () => decodeSourceResponse(<String, Object?>{
          'url': 'u',
          'statusCode': 200,
          'body': 'b',
          'durationMs': -1,
        }),
        throwsA(isA<JsWorkerProtocolException>()),
      );
    });
  });

  group('StoredCookie 编解码', () {
    test('持久 Cookie 往返保留属性与 UTC 过期时间', () {
      final cookie = StoredCookie(
        name: 'sid',
        value: 'abc',
        domain: 'example.com',
        path: '/app',
        secure: true,
        expires: DateTime.utc(2030, 1, 2, 3, 4, 5),
        expired: false,
      );
      final encoded = encodeStoredCookie(cookie);
      expect(encoded['expiresAt'], cookie.expires!.millisecondsSinceEpoch);
      final decoded = decodeStoredCookie(encoded);
      expect(decoded.name, 'sid');
      expect(decoded.value, 'abc');
      expect(decoded.domain, 'example.com');
      expect(decoded.path, '/app');
      expect(decoded.secure, isTrue);
      expect(decoded.expires, cookie.expires);
      expect(decoded.expires!.isUtc, isTrue);
      expect(decoded.expired, isFalse);
    });

    test('会话 Cookie（无 expires）往返保持 null 并保留 expired 标记', () {
      final cookie = StoredCookie(
        name: 'sid',
        value: '',
        domain: 'example.com',
        path: '/',
        secure: false,
        expires: null,
        expired: true,
      );
      final encoded = encodeStoredCookie(cookie);
      expect(encoded.containsKey('expiresAt'), isFalse);
      final decoded = decodeStoredCookie(encoded);
      expect(decoded.expires, isNull);
      expect(decoded.expired, isTrue);
      expect(decoded.value, '');
    });

    test('必填字段缺失或 expiresAt 越界时抛协议异常', () {
      expect(
        () => decodeStoredCookie(<String, Object?>{
          'name': 'n',
          'value': 'v',
          'domain': 'd',
        }),
        throwsA(isA<JsWorkerProtocolException>()),
      );
      final tooOld = DateTime.utc(1500).millisecondsSinceEpoch;
      final tooNew = DateTime.utc(10000).millisecondsSinceEpoch;
      for (final expiresAt in <int>[tooOld, tooNew]) {
        expect(
          () => decodeStoredCookie(<String, Object?>{
            'name': 'n',
            'value': 'v',
            'domain': 'd',
            'path': '/',
            'expiresAt': expiresAt,
          }),
          throwsA(isA<JsWorkerProtocolException>()),
        );
      }
    });
  });

  group('JsEvalRequest 编解码', () {
    test('全字段往返', () {
      final request = JsEvalRequest(
        evalId: 'eval-1',
        script: 'result + suffix',
        asTemplate: true,
        contentText: '<html></html>',
        context: const JsWorkerContext(
          baseUrl: 'https://example.test/search',
          sourceKey: 'internal-source-key',
          sourceUrl: 'https://source.test',
          sourceVariable: '{"token":"x"}',
          jsLib: 'function towan(e) { return e + "字"; }',
          sourceHeaders: <String, String>{'User-Agent': 'ua'},
          sourceEnabledCookieJar: true,
          book: <String, Object?>{'name': '示例书籍'},
          chapter: <String, Object?>{'index': 3},
        ),
        budgetMs: 4500,
        options: const JsWorkerOptions(enableToast: true, enableJsoup: true),
        snapshots: JsWorkerSnapshots(
          ruleVariables: const <String, String>{'k': 'v'},
          hostCache: const <String, Object?>{
            'count': 3,
            'flag': true,
            'label': 'x',
          },
          cookies: <StoredCookie>[
            StoredCookie(
              name: 'sid',
              value: 'abc',
              domain: 'example.com',
              path: '/',
              secure: true,
              expires: null,
              expired: false,
            ),
          ],
        ),
        capabilities: const JsHostCapabilities(
          cookieStore: true,
          hostCache: true,
          ruleVariables: true,
          variableStore: true,
          httpClient: true,
        ),
      );
      final encoded = request.encode();
      expect(encoded['protocolVersion'], jsWorkerProtocolVersion);
      final decoded = JsEvalRequest.fromMap(encoded);
      expect(decoded.evalId, 'eval-1');
      expect(decoded.script, 'result + suffix');
      expect(decoded.asTemplate, isTrue);
      expect(decoded.contentText, '<html></html>');
      expect(decoded.contentData, isNull);
      expect(decoded.content, '<html></html>');
      expect(decoded.context.baseUrl, 'https://example.test/search');
      expect(decoded.context.sourceKey, 'internal-source-key');
      expect(decoded.context.sourceUrl, 'https://source.test');
      expect(decoded.context.sourceVariable, '{"token":"x"}');
      expect(decoded.context.jsLib, 'function towan(e) { return e + "字"; }');
      expect(decoded.context.sourceHeaders, <String, String>{
        'User-Agent': 'ua',
      });
      expect(decoded.context.sourceEnabledCookieJar, isTrue);
      expect(decoded.context.book, <String, Object?>{'name': '示例书籍'});
      expect(decoded.context.chapter, <String, Object?>{'index': 3});
      expect(decoded.budgetMs, 4500);
      expect(decoded.options.enableToast, isTrue);
      expect(decoded.options.enableJsoup, isTrue);
      expect(decoded.snapshots.ruleVariables, <String, String>{'k': 'v'});
      expect(decoded.snapshots.hostCache, <String, Object?>{
        'count': 3,
        'flag': true,
        'label': 'x',
      });
      expect(decoded.snapshots.cookies!.single.name, 'sid');
      expect(decoded.snapshots.cookies!.single.secure, isTrue);
      expect(decoded.capabilities.cookieStore, isTrue);
      expect(decoded.capabilities.hostCache, isTrue);
      expect(decoded.capabilities.ruleVariables, isTrue);
      expect(decoded.capabilities.variableStore, isTrue);
      expect(decoded.capabilities.httpClient, isTrue);
      expect(decoded.capabilities.diskCache, isFalse);
      expect(decoded.capabilities.webView, isFalse);
      expect(decoded.capabilities.sourceFormToast, isFalse);
    });

    test('非字符串内容归一化到 contentData 且 content getter 可读', () {
      final request = JsEvalRequest(
        evalId: 'e2',
        script: 'result.items[0]',
        contentData: <String, Object?>{
          'items': <Object?>[1, 'a'],
        },
      );
      final encoded = request.encode();
      expect(encoded.containsKey('contentText'), isFalse);
      expect(encoded['contentData'], <String, Object?>{
        'items': <Object?>[1, 'a'],
      });
      final decoded = JsEvalRequest.fromMap(encoded);
      expect(decoded.contentText, isNull);
      expect(decoded.content, <String, Object?>{
        'items': <Object?>[1, 'a'],
      });
    });

    test('缺省字段解码为默认值', () {
      final decoded = JsEvalRequest.fromMap(<String, Object?>{
        'evalId': 'e1',
        'script': 'result',
      });
      expect(decoded.asTemplate, isFalse);
      expect(decoded.content, isNull);
      expect(decoded.context.baseUrl, '');
      expect(decoded.context.sourceKey, isNull);
      expect(decoded.context.jsLib, isNull);
      expect(decoded.context.sourceHeaders, isEmpty);
      expect(decoded.context.sourceEnabledCookieJar, isFalse);
      expect(decoded.context.book, isNull);
      expect(decoded.context.chapter, isNull);
      expect(decoded.budgetMs, JsEvalRequest.defaultBudgetMs);
      expect(decoded.options.enableToast, isFalse);
      expect(decoded.options.enableJsoup, isFalse);
      expect(decoded.snapshots.ruleVariables, isNull);
      expect(decoded.snapshots.hostCache, isNull);
      expect(decoded.snapshots.cookies, isNull);
      expect(decoded.capabilities.ruleVariables, isFalse);
      expect(decoded.capabilities.cookieStore, isFalse);
    });

    test('book/chapter 的可发送性由归一化兜底', () {
      String getVariable() => 'v';
      final context = JsWorkerContext(
        book: <String, Object?>{'name': '书', 'getVariable': getVariable},
      );
      final encoded = context.encode();
      final book = encoded['book']! as Map<String, Object?>;
      expect(book['name'], '书');
      expect(book['getVariable'], getVariable.toString());
      final decoded = JsWorkerContext.fromMap(encoded);
      expect(decoded.book!['getVariable'], book['getVariable']);
    });

    test('jsLib 未配置时编码省略、旧 payload 解码为 null、非法类型抛协议异常', () {
      const context = JsWorkerContext();
      expect(context.encode().containsKey('jsLib'), isFalse);
      expect(JsWorkerContext.fromMap(const <String, Object?>{}).jsLib, isNull);
      expect(
        JsWorkerContext.fromMap(const <String, Object?>{
          'jsLib': 'function towan(e) { return e; }',
        }).jsLib,
        'function towan(e) { return e; }',
      );
      expect(
        () => JsWorkerContext.fromMap(const <String, Object?>{'jsLib': 1}),
        throwsA(isA<JsWorkerProtocolException>()),
      );
    });

    test('协议版本不匹配、必填字段缺失或非法类型抛协议异常', () {
      expect(
        () => JsEvalRequest.fromMap(<String, Object?>{
          'protocolVersion': jsWorkerProtocolVersion + 1,
          'evalId': 'e',
          'script': 's',
        }),
        throwsA(isA<JsWorkerProtocolException>()),
      );
      expect(
        () => JsEvalRequest.fromMap(<String, Object?>{'script': 's'}),
        throwsA(isA<JsWorkerProtocolException>()),
      );
      expect(
        () => JsEvalRequest.fromMap(<String, Object?>{
          'evalId': '   ',
          'script': 's',
        }),
        throwsA(isA<JsWorkerProtocolException>()),
      );
      expect(
        () => JsEvalRequest.fromMap(<String, Object?>{
          'evalId': 'e',
          'script': 1,
        }),
        throwsA(isA<JsWorkerProtocolException>()),
      );
      expect(
        () => JsEvalRequest.fromMap(<String, Object?>{
          'evalId': 'e',
          'script': 's',
          'budgetMs': -1,
        }),
        throwsA(isA<JsWorkerProtocolException>()),
      );
      expect(
        () => JsEvalRequest.fromMap(<String, Object?>{
          'evalId': 'e',
          'script': 's',
          'context': 'x',
        }),
        throwsA(isA<JsWorkerProtocolException>()),
      );
      expect(
        () => JsEvalRequest.fromMap(<String, Object?>{
          'evalId': 'e',
          'script': 's',
          'snapshots': <String, Object?>{
            'hostCache': <String, Object?>{
              'bad': <Object?>[1],
            },
          },
        }),
        throwsA(isA<JsWorkerProtocolException>()),
      );
    });
  });

  group('JsEvalResult 编解码', () {
    test('values/logs/diagnostics/writes/toasts 往返', () {
      final result = JsEvalResult(
        values: const <String>['a', 'b'],
        logs: const <String>['log-1'],
        diagnostics: const <JsDiagnostic>[
          JsDiagnostic(
            code: RuleDiagnosticCode.jsException,
            message: '失败',
            member: 'ajax',
          ),
        ],
        writes: const <JsWriteOperation>[
          JsWriteOperation(
            kind: JsWriteOperationKind.ruleVariablePut,
            payload: <String, Object?>{'key': 'k', 'value': 'v'},
          ),
          JsWriteOperation(
            kind: JsWriteOperationKind.cookieRemove,
            payload: <String, Object?>{'url': 'https://example.test/'},
          ),
        ],
        toasts: const <JsToastMessage>[
          JsToastMessage(message: '提示'),
          JsToastMessage(message: '长提示', long: true),
        ],
      );
      final encoded = result.encode();
      expect(encoded['protocolVersion'], jsWorkerProtocolVersion);
      expect(encoded['diagnostics'], isA<List<Object?>>());
      expect(encoded['writes'], isA<List<Object?>>());
      final decoded = JsEvalResult.fromMap(encoded);
      expect(decoded.values, <String>['a', 'b']);
      expect(decoded.logs, <String>['log-1']);
      expect(decoded.diagnostics.single.code, RuleDiagnosticCode.jsException);
      expect(decoded.diagnostics.single.member, 'ajax');
      expect(decoded.writes.length, 2);
      expect(decoded.writes.first.kind, JsWriteOperationKind.ruleVariablePut);
      expect(decoded.writes.first.payload['key'], 'k');
      expect(decoded.writes.last.kind, JsWriteOperationKind.cookieRemove);
      expect(decoded.writes.last.payload['url'], 'https://example.test/');
      expect(decoded.toasts.length, 2);
      expect(decoded.toasts.first.message, '提示');
      expect(decoded.toasts.first.long, isFalse);
      expect(decoded.toasts.last.message, '长提示');
      expect(decoded.toasts.last.long, isTrue);
    });

    test('空结果与缺失字段解码为空集合', () {
      final decoded = JsEvalResult.fromMap(const <String, Object?>{});
      expect(decoded.values, isEmpty);
      expect(decoded.logs, isEmpty);
      expect(decoded.diagnostics, isEmpty);
      expect(decoded.writes, isEmpty);
      expect(decoded.toasts, isEmpty);
    });

    test('未知写操作种类与非法字段类型抛协议异常', () {
      expect(
        () => JsEvalResult.fromMap(<String, Object?>{
          'writes': <Object?>[
            <String, Object?>{
              'kind': 'unknown',
              'payload': <String, Object?>{},
            },
          ],
        }),
        throwsA(isA<JsWorkerProtocolException>()),
      );
      expect(
        () => JsEvalResult.fromMap(<String, Object?>{
          'values': <Object?>[1],
        }),
        throwsA(isA<JsWorkerProtocolException>()),
      );
      expect(
        () => JsEvalResult.fromMap(<String, Object?>{'toasts': 'x'}),
        throwsA(isA<JsWorkerProtocolException>()),
      );
      expect(
        () => JsEvalResult.fromMap(<String, Object?>{
          'diagnostics': <Object?>['not-map'],
        }),
        throwsA(isA<JsWorkerProtocolException>()),
      );
      expect(
        () => JsEvalResult.fromMap(<String, Object?>{
          'protocolVersion': jsWorkerProtocolVersion + 1,
        }),
        throwsA(isA<JsWorkerProtocolException>()),
      );
    });

    test('写操作种类名字稳定且解析大小写敏感', () {
      expect(
        const <JsWriteOperationKind>[
          JsWriteOperationKind.ruleVariablePut,
          JsWriteOperationKind.hostCachePut,
          JsWriteOperationKind.hostCacheDelete,
          JsWriteOperationKind.sourceVariableWrite,
          JsWriteOperationKind.cookieSet,
          JsWriteOperationKind.cookieRemove,
        ].map((kind) => kind.wireName),
        <String>[
          'ruleVariable.put',
          'hostCache.put',
          'hostCache.delete',
          'sourceVariable.write',
          'cookie.set',
          'cookie.remove',
        ],
      );
      expect(JsWriteOperationKind.fromWireName('cookie.set'), isNotNull);
      expect(JsWriteOperationKind.fromWireName('COOKIE.SET'), isNull);
      expect(JsWriteOperationKind.fromWireName(1), isNull);
    });
  });

  group('JsPartitionDelta 编解码', () {
    test('set / delete 往返，空差量判定为 empty', () {
      const delta = JsPartitionDelta(
        set: <String, Object?>{'k': 'v', 'n': 1, 'b': true},
        deleted: <String>['gone'],
      );
      final decoded = JsPartitionDelta.fromMap(delta.encode());
      expect(decoded.set, <String, Object?>{'k': 'v', 'n': 1, 'b': true});
      expect(decoded.deleted, <String>['gone']);
      expect(decoded.isEmpty, isFalse);

      expect(const JsPartitionDelta().isEmpty, isTrue);
      expect(
        JsPartitionDelta.fromMap(const <String, Object?>{}).isEmpty,
        isTrue,
      );
    });

    test('字段类型非法时抛协议异常', () {
      expect(
        () => JsPartitionDelta.fromMap(<String, Object?>{'set': 'x'}),
        throwsA(isA<JsWorkerProtocolException>()),
      );
      expect(
        () => JsPartitionDelta.fromMap(<String, Object?>{
          'delete': <Object?>[1],
        }),
        throwsA(isA<JsWorkerProtocolException>()),
      );
    });

    test('磁盘缓存条目往返保留剩余 TTL（null 表示不过期）', () {
      final entries = <String, JsDiskCacheEntry>{
        'withTtl': const JsDiskCacheEntry(value: 'v', ttlMs: 30000),
        'noTtl': const JsDiskCacheEntry(value: 2),
      };
      final decoded = decodeJsDiskCacheEntries(
        encodeJsDiskCacheEntries(entries),
      );
      expect(decoded['withTtl']?.value, 'v');
      expect(decoded['withTtl']?.ttlMs, 30000);
      expect(decoded['noTtl']?.value, 2);
      expect(decoded['noTtl']?.ttlMs, isNull);
      expect(decodeJsDiskCacheEntries(null), isEmpty);
    });

    test('磁盘缓存条目值类型或 ttlMs 非法时抛协议异常', () {
      expect(
        () => JsDiskCacheEntry.fromMap(<String, Object?>{'value': null}),
        throwsA(isA<JsWorkerProtocolException>()),
      );
      expect(
        () => JsDiskCacheEntry.fromMap(<String, Object?>{
          'value': 'v',
          'ttlMs': 'x',
        }),
        throwsA(isA<JsWorkerProtocolException>()),
      );
      expect(
        () => decodeJsDiskCacheEntries(<String, Object?>{'k': 'not-map'}),
        throwsA(isA<JsWorkerProtocolException>()),
      );
    });
  });
}

/// 带敏感文本 `toString()` 的对象：验证编解码不回显值原文。
class _SecretValue {
  const _SecretValue();

  @override
  String toString() => 'secret-token';
}
