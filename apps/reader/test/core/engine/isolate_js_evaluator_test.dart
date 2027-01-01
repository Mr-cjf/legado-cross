/// `IsolateJsEvaluator`（worker isolate 求值，方案 C 的 M2–M4）测试。
///
/// 覆盖：
/// - 最小闭环：worker 内纯计算（数值 / 字符串 / `java.log`）经 `done` 回传；
/// - 宿主 RPC：`java.ajax` / `java.connect` 经主 isolate 的真实 httpClient；
/// - 宿主成员：`java.getString` 本地文档桥在 worker 内可用；
/// - 诊断：语法错误返回 `E_JS_EXCEPTION` 且不悬挂；
/// - 影子存储回放：`java.put` / `cache.putMemory` 写入回放主 isolate 存储，
///   `cookie.setCookie` 经 RPC 落到主 isolate 真实 Cookie 存储；
/// - 差分回放：只回写本次求值真正改动的键，不覆盖求值期间主 isolate 同分区
///   的并发写入；磁盘缓存回放保留剩余 TTL（不写成永不过期）；回放被拒绝
///   （容量/类型）不静默，转成 `E_RESOURCE_LIMIT` 等脱敏诊断；
/// - 取消/超时：预算到期与显式取消都返回对应诊断，worker 被 kill 并可在
///   重建后继续求值；
/// - WebView / 浏览器验证 RPC：主侧超时按 `kind: timeout` 回传后降级为
///   `E_TIMEOUT`（不落成普通脚本异常）；
/// - 主侧 HTTP RPC 二次校验：跨源 / 同源公网目标放行；私网 / 本机目标与
///   payload 内的 `proxy` / `dnsIp` / `dnsIps` 一律拒绝，且不发往真实 HTTP
///   客户端；
/// - RPC 归属：已取消求值的迟到结果不得回传给下一次求值；
/// - `close`：关闭后求值返回已取消诊断、幂等且不悬挂。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/contracts/source_http_client.dart';
import 'package:legado_cross/core/contracts/source_web_view.dart';
import 'package:legado_cross/core/engine/default_rule_engine.dart';
import 'package:legado_cross/core/engine/in_memory_cookie_store.dart';
import 'package:legado_cross/core/engine/in_memory_js_host_cache.dart';
import 'package:legado_cross/core/engine/isolate_js_evaluator.dart';
import 'package:legado_cross/core/engine/js_disk_cache.dart';
import 'package:legado_cross/core/engine/js_execution_context.dart';
import 'package:legado_cross/core/engine/js_rule_variables.dart';

import '../parser/parser_test_support.dart';

/// 公网 IP 字面量：HTTP 桥静态校验通过且不下发 DNS 解析。
const String _host = 'https://93.184.216.34';
const String _apiUrl = '$_host/api';

/// 得奇小说书源 `jsLib` 的 `towan` 字数格式化函数（与
/// `legado_js_library_rule_test.dart` 的同名用例保持一致）。
const String _jsLib = r'''function towan(e) {
    if(!e) return;
    if (e < 1e4) {
        return e + "字";
    } else {
        return (e / 1e4).toFixed(1) + "万字";
    }
}''';

/// 列表条目 HTML：与站点 bookbox 结构一致，`字数：<script>towan('…')</script>万字`。
const String _item548 = '''
<div class="bookbox"><div class="bookinfo">
  <h4 class="bookname"><a href="https://www.deqixss.com/books/8418/">书甲</a></h4>
  <div class="author">作者：甲</div>
  <div class="author">字数：<script>towan('5487533')</script>万字</div>
  <div class="update"><span>简介：</span>第一段
第二段</div>
</div></div>
''';

/// 列表条目字数规则（`ruleExplore.wordCount`）：对条目内 `//script/text()` 的结果做 `eval`。
const String _listWordCountRule =
    "//script/text()@js:\nif(result){\n\t eval(result)\n}";

void main() {
  group('worker 内纯计算', () {
    test('数值与字符串结果经 done 回传', () async {
      final evaluator = IsolateJsEvaluator();
      addTearDown(evaluator.close);

      final numberResult = await evaluator.evaluate(
        '1+1',
        context: const RuleContext(),
      );
      expect(numberResult.diagnostics, isEmpty);
      expect(numberResult.values, <String>['2']);

      final textResult = await evaluator.evaluate(
        '"a" + "b"',
        context: const RuleContext(),
      );
      expect(textResult.diagnostics, isEmpty);
      expect(textResult.values, <String>['ab']);
    });

    test('java.log 日志随结果回传', () async {
      final evaluator = IsolateJsEvaluator();
      addTearDown(evaluator.close);

      final result = await evaluator.evaluate(
        'java.log("hello", 1); "ok"',
        context: const RuleContext(),
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['ok']);
      expect(result.logs, contains('hello 1'));
    });

    test('模板模式 {{表达式}} 在 worker 内求值', () async {
      final evaluator = IsolateJsEvaluator();
      addTearDown(evaluator.close);

      final result = await evaluator.evaluate(
        'prefix-{{1+2}}-suffix',
        context: const RuleContext(),
        asTemplate: true,
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['prefix-3-suffix']);
    });
  });

  group('宿主 RPC', () {
    test('java.ajax 经 RPC 走主 isolate 的 httpClient', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        '$_host/ajax': 'ajax-ok',
      });
      final evaluator = IsolateJsEvaluator(httpClient: http);
      addTearDown(evaluator.close);

      final result = await evaluator.evaluate(
        'String(java.ajax("$_host/ajax"))',
        context: const RuleContext(baseUrl: _host, sourceUrl: _host),
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['ajax-ok']);
      expect(http.requests, hasLength(1));
      expect(http.requests.single.url, '$_host/ajax');
    });

    test('java.connect 响应对象经 RPC 还原', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        _apiUrl: const SourceResponse(
          url: _apiUrl,
          statusCode: 200,
          body: '{"ok":true}',
          contentType: 'application/json',
        ),
      });
      final evaluator = IsolateJsEvaluator(httpClient: http);
      addTearDown(evaluator.close);

      final result = await evaluator.evaluate(
        '(async () => {'
        '  const r = await java.connect("$_apiUrl");'
        '  return [r.getBody(), String(r.code())].join("|");'
        '})()',
        context: const RuleContext(baseUrl: _host, sourceUrl: _host),
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['{"ok":true}|200']);
    });

    test('无安全上下文时不注入 java.ajax（无 RPC 泄露）', () async {
      final http = FakeSourceHttpClient(<String, Object>{});
      final evaluator = IsolateJsEvaluator(httpClient: http);
      addTearDown(evaluator.close);

      final result = await evaluator.evaluate(
        'java.ajax("$_host/ajax")',
        context: const RuleContext(),
      );

      expect(result.values, isEmpty);
      expect(result.diagnostics, isNotEmpty);
      expect(http.requests, isEmpty);
    });
  });

  group('宿主成员', () {
    test('java.getString 本地文档桥在 worker 内可用', () async {
      final evaluator = IsolateJsEvaluator();
      addTearDown(evaluator.close);

      final result = await evaluator.evaluate(
        "java.getString('@css:p@text')",
        content: '<p>hi</p>',
        context: const RuleContext(),
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['hi']);
    });
  });

  group('jsLib 全局注入（worker isolate）', () {
    test('jsLib 随 JsWorkerContext 传入 worker：towan 可直接调用', () async {
      final evaluator = IsolateJsEvaluator();
      addTearDown(evaluator.close);

      final result = await evaluator.evaluate(
        "towan('5487533')",
        context: const RuleContext(jsLib: _jsLib),
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['548.8万字']);
    });

    test('未配置 jsLib 时 worker 不注入：towan 未定义', () async {
      final evaluator = IsolateJsEvaluator();
      addTearDown(evaluator.close);

      final result = await evaluator.evaluate(
        'typeof towan',
        context: const RuleContext(),
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['undefined']);
    });

    test('端到端 wordCount 规则经 worker 的 jsLib 解析出 548.8万字', () async {
      final evaluator = IsolateJsEvaluator();
      addTearDown(evaluator.close);
      final engine = DefaultRuleEngine(jsEvaluator: evaluator);

      final res = await engine.evaluate(
        RuleRequest(
          rule: _listWordCountRule,
          content: _item548,
          mode: RuleResultMode.first,
          context: const RuleContext(jsLib: _jsLib),
        ),
      );

      expect(res.diagnostics, isEmpty);
      expect(res.values, <String>['548.8万字']);
    });
  });

  group('诊断', () {
    test('语法错误返回 E_JS_EXCEPTION 诊断', () async {
      final evaluator = IsolateJsEvaluator();
      addTearDown(evaluator.close);

      final result = await evaluator.evaluate(
        'var x = ;',
        context: const RuleContext(),
      );

      expect(result.values, isEmpty);
      expect(
        result.diagnostics.map((d) => d.code),
        contains(RuleDiagnosticCode.jsException),
      );
      expect(result.outcome, RuleOutcome.executionError);
    });
  });

  group('影子存储与回放', () {
    test('java.put 与 cache.putMemory 写入回放主 isolate 存储', () async {
      final ruleVariables = JsRuleVariables();
      final hostCache = InMemoryJsHostCache();
      final evaluator = IsolateJsEvaluator(
        ruleVariables: ruleVariables,
        jsHostCache: hostCache,
      );
      addTearDown(evaluator.close);

      final result = await evaluator.evaluate(
        'java.put("k", "v"); cache.putMemory("mk", "mv"); "done"',
        context: const RuleContext(sourceKey: 'source-a'),
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['done']);
      expect(ruleVariables.snapshotFor('source-a'), <String, String>{
        'k': 'v',
      });
      expect(hostCache.snapshotFor('source-a'), <String, Object>{'mk': 'mv'});

      // 再次求值：快照播种进 worker，脚本可读回上次写入的值。
      final second = await evaluator.evaluate(
        'java.get("k") + "|" + String(cache.getFromMemory("mk"))',
        context: const RuleContext(sourceKey: 'source-a'),
      );
      expect(second.diagnostics, isEmpty);
      expect(second.values, <String>['v|mv']);
    });

    test('cookie.setCookie 经 RPC 落到主 isolate 真实 Cookie 存储', () async {
      final store = InMemoryCookieStore();
      final evaluator = IsolateJsEvaluator(cookieStore: store);
      addTearDown(evaluator.close);

      final result = await evaluator.evaluate(
        'cookie.setCookie("$_host/", "sid=1; Path=/"); "ok"',
        context: const RuleContext(baseUrl: _host, sourceUrl: _host),
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['ok']);
      expect(store.getCookieHeader('$_host/'), 'sid=1');
    });

    test('无可快照 Cookie 存储时，worker 镜像每次清空不残留', () async {
      // 该实现既不是 PersistableCookieStore 也不是 InMemoryCookieStore，
      // 主侧给不出快照（cookies 为 null）→ worker 镜像必须清空。
      final store = _OpaqueCookieStore();
      final evaluator = IsolateJsEvaluator(cookieStore: store);
      addTearDown(evaluator.close);

      final first = await evaluator.evaluate(
        'cookie.setCookie("$_host/", "sid=1; Path=/"); "set"',
        context: const RuleContext(baseUrl: _host, sourceUrl: _host),
      );
      expect(first.diagnostics, isEmpty);
      expect(first.values, <String>['set']);
      expect(store.savedHeaders, hasLength(1));

      // 第二次求值没有快照：上一次求值留在 worker 镜像里的 sid=1 不得可读。
      final second = await evaluator.evaluate(
        'String(cookie.getCookie("$_host/"))',
        context: const RuleContext(baseUrl: _host, sourceUrl: _host),
      );
      expect(second.diagnostics, isEmpty);
      expect(second.values, isEmpty);
    });

    test('分区播种失败时本次求值直接失败，不沿用旧分区', () async {
      // 主侧放宽总量上限以容纳超量快照；worker 影子沿用默认上限（65536），
      // 第二次求值播种该快照必然被 replaceSource 拒绝。
      final ruleVariables = JsRuleVariables(maxTotalLength: 200000);
      final evaluator = IsolateJsEvaluator(ruleVariables: ruleVariables);
      addTearDown(evaluator.close);

      final first = await evaluator.evaluate(
        'java.put("k", "v"); "first"',
        context: const RuleContext(sourceKey: 'source-a'),
      );
      expect(first.diagnostics, isEmpty);
      expect(first.values, <String>['first']);
      expect(ruleVariables.snapshotFor('source-a'), <String, String>{'k': 'v'});

      final oversized = <String, String>{
        for (var i = 0; i < 20; i++) 'key$i': 'x' * 4000,
      };
      expect(ruleVariables.replaceSource('source-a', oversized), isTrue);

      final second = await evaluator.evaluate(
        'java.get("k")',
        context: const RuleContext(sourceKey: 'source-a'),
      );
      // 播种失败：旧分区残留的 k=v 绝不能被读出，求值整体按失败回报。
      expect(second.values, isEmpty);
      expect(second.diagnostics, isNotEmpty);
      expect(second.outcome, RuleOutcome.executionError);
      expect(
        second.diagnostics.map((d) => d.errorType),
        contains('seed'),
      );
    });

    test('sourceKey 带空白时播种与回放共用 trim 后的分区', () async {
      final ruleVariables = JsRuleVariables();
      final evaluator = IsolateJsEvaluator(ruleVariables: ruleVariables);
      addTearDown(evaluator.close);

      final first = await evaluator.evaluate(
        'java.put("k", "v"); "w"',
        context: const RuleContext(sourceKey: '  source-a  '),
      );
      expect(first.diagnostics, isEmpty);
      expect(first.values, <String>['w']);
      expect(ruleVariables.snapshotFor('source-a'), <String, String>{'k': 'v'});

      final second = await evaluator.evaluate(
        'java.get("k")',
        context: const RuleContext(sourceKey: '  source-a  '),
      );
      expect(second.diagnostics, isEmpty);
      expect(second.values, <String>['v']);
    });

    test('差分回放不覆盖求值期间主 isolate 同分区的新写入', () async {
      final ruleVariables = JsRuleVariables();
      final hostCache = InMemoryJsHostCache();
      final evaluator = IsolateJsEvaluator(
        ruleVariables: ruleVariables,
        jsHostCache: hostCache,
      );
      addTearDown(evaluator.close);

      // 先热身：确保 worker 已就绪，下面的主侧写入才落在求值真正在途的窗口。
      final warmup = await evaluator.evaluate(
        '"warmup"',
        context: const RuleContext(sourceKey: 'source-a'),
      );
      expect(warmup.diagnostics, isEmpty);

      final pending = evaluator.evaluate(
        'java.put("k", "v"); cache.putMemory("mk", "mv"); "done"',
        context: const RuleContext(sourceKey: 'source-a'),
      );
      // 快照已在上面调用内同步建好、回放尚未发生：主 isolate 同分区写入并发键。
      expect(
        ruleVariables.bind('source-a').put('main', 'M'),
        JsRuleVariableWriteResult.written,
      );
      final dynamic putMemory = hostCache.bridgeFor(
        'source-a',
        onError: (code, member) {},
      )['putMemory'];
      putMemory('mainKey', 'MV');

      final result = await pending;
      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['done']);
      // 差量只回放 worker 真正改过的键：主侧并发写入不被旧快照抹掉。
      expect(ruleVariables.snapshotFor('source-a'), <String, String>{
        'main': 'M',
        'k': 'v',
      });
      expect(hostCache.snapshotFor('source-a'), <String, Object>{
        'mainKey': 'MV',
        'mk': 'mv',
      });
    });

    test('磁盘缓存回放保留剩余 TTL，种子分区的过期语义也不丢', () async {
      final directory = Directory.systemTemp.createTempSync('js_worker_ttl_');
      addTearDown(() => directory.deleteSync(recursive: true));
      final disk = JsDiskCache(directory: directory);
      final evaluator = IsolateJsEvaluator(diskCache: disk);
      addTearDown(evaluator.close);

      // 主侧先放一条带 30s 过期的条目（播种进 worker 影子）。
      final dynamic putSeed = disk.bridgeFor(
        'source-a',
        onError: (code, member) {},
      )['put'];
      putSeed('seeded', 'sv', 30);

      final result = await evaluator.evaluate(
        'cache.put("k", "v", 45); String(cache.get("seeded"))',
        context: const RuleContext(sourceKey: 'source-a'),
      );
      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['sv']);

      final snapshot = disk.ttlSnapshotFor('source-a');
      expect(snapshot['k']?.value, 'v');
      expect(snapshot['seeded']?.value, 'sv');
      // 两条都还带剩余 TTL：既没被写成永不过期，也没被整分区回放丢掉。
      expect(snapshot['k']!.remainingTtlMs, isNotNull);
      expect(snapshot['k']!.remainingTtlMs, greaterThan(0));
      expect(snapshot['k']!.remainingTtlMs, lessThanOrEqualTo(45000));
      expect(snapshot['seeded']!.remainingTtlMs, isNotNull);
      expect(snapshot['seeded']!.remainingTtlMs, lessThanOrEqualTo(30000));
    });

    test('回放被主侧容量限制拒绝时给出 E_RESOURCE_LIMIT 诊断', () async {
      final directory = Directory.systemTemp.createTempSync('js_worker_limit_');
      addTearDown(() => directory.deleteSync(recursive: true));
      // worker 影子沿用默认值上限（4096），主侧收紧到 4：worker 接受、主侧拒绝。
      final disk = JsDiskCache(directory: directory, maxValueLength: 4);
      final evaluator = IsolateJsEvaluator(diskCache: disk);
      addTearDown(evaluator.close);

      final result = await evaluator.evaluate(
        'cache.put("k", "too-long-value"); "ok"',
        context: const RuleContext(sourceKey: 'source-a'),
      );

      // 回放失败不回滚 worker 结果，但必须以脱敏诊断暴露（不静默）。
      expect(result.values, <String>['ok']);
      expect(
        result.diagnostics.map((d) => d.code),
        contains(RuleDiagnosticCode.resourceLimit),
      );
      expect(disk.snapshotFor('source-a'), isEmpty);
    });
  });

  group('取消与超时', () {
    test('预算到期返回 E_TIMEOUT，worker 被 kill 后可重建继续求值', () async {
      final evaluator = IsolateJsEvaluator();
      addTearDown(evaluator.close);

      final execution = evaluator.beginExecution(
        budget: const Duration(milliseconds: 200),
      );
      addTearDown(execution.dispose);

      final timedOut = await evaluator.evaluateWithExecution(
        'while (true) {}',
        context: const RuleContext(),
        execution: execution,
      );

      expect(
        timedOut.diagnostics.map((d) => d.code),
        contains(RuleDiagnosticCode.timeout),
      );
      expect(timedOut.values, isEmpty);

      // worker 已被 kill：重建后仍能求值，不受上一次死循环影响。
      final rebuilt = await evaluator.evaluate(
        '1+2',
        context: const RuleContext(),
      );
      expect(rebuilt.diagnostics, isEmpty);
      expect(rebuilt.values, <String>['3']);
    });

    test('显式取消返回 E_CANCELLED 并可继续求值', () async {
      final evaluator = IsolateJsEvaluator();
      addTearDown(evaluator.close);

      final execution = evaluator.beginExecution(
        budget: const Duration(seconds: 5),
      );
      addTearDown(execution.dispose);

      final pending = evaluator.evaluateWithExecution(
        'while (true) {}',
        context: const RuleContext(),
        execution: execution,
      );
      Timer(const Duration(milliseconds: 150), () {
        execution.cancel(JsStopReason.cancelled);
      });

      final cancelled = await pending;
      expect(
        cancelled.diagnostics.map((d) => d.code),
        contains(RuleDiagnosticCode.cancelled),
      );

      final next = await evaluator.evaluate(
        '"still-alive"',
        context: const RuleContext(),
      );
      expect(next.diagnostics, isEmpty);
      expect(next.values, <String>['still-alive']);
    });
  });

  group('close', () {
    test('关闭后求值返回已取消诊断且不悬挂，重复调用幂等', () async {
      final evaluator = IsolateJsEvaluator();
      final first = await evaluator.evaluate(
        '1',
        context: const RuleContext(),
      );
      expect(first.values, <String>['1']);

      evaluator.close();
      evaluator.close();

      final afterClose = await evaluator.evaluate(
        '1',
        context: const RuleContext(),
      );
      expect(
        afterClose.diagnostics.map((d) => d.code),
        contains(RuleDiagnosticCode.cancelled),
      );
      expect(afterClose.values, isEmpty);
    });
  });

  group('WebView / 浏览器验证 RPC', () {
    test('渲染超时经 RPC 降级为 E_TIMEOUT，不落成普通脚本异常', () async {
      final evaluator = IsolateJsEvaluator(webView: _TimeoutWebView());
      addTearDown(evaluator.close);

      final result = await evaluator.evaluate(
        'java.webView("<p>x</p>", "$_host/page", "1+1")',
        context: const RuleContext(baseUrl: _host, sourceUrl: _host),
      );

      expect(
        result.diagnostics.map((d) => d.code),
        contains(RuleDiagnosticCode.timeout),
      );
      expect(result.values, isEmpty);
    });

    test('startBrowserAwait 超时经 RPC 降级为 E_TIMEOUT', () async {
      final evaluator = IsolateJsEvaluator(webView: _TimeoutWebView());
      addTearDown(evaluator.close);

      final result = await evaluator.evaluate(
        'java.startBrowserAwait("$_host/verify", "人机验证")',
        context: const RuleContext(baseUrl: _host, sourceUrl: _host),
      );

      expect(
        result.diagnostics.map((d) => d.code),
        contains(RuleDiagnosticCode.timeout),
      );
    });
  });

  group('浏览器验证统一宿主（browserAwaitHost）', () {
    test('只注入 browserAwaitHost（无 webView）时走统一宿主', () async {
      final host = _CountingAwaitHost();
      final evaluator = IsolateJsEvaluator(browserAwaitHost: host);
      addTearDown(evaluator.close);

      final result = await evaluator.evaluate(
        '(async () => {'
        '  await java.startBrowserAwait("$_host/verify", "人机验证");'
        '  return "ok";'
        '})()',
        context: const RuleContext(baseUrl: _host, sourceUrl: _host),
      );

      expect(result.values, <String>['ok']);
      expect(host.openCalls, 1);
      expect(host.lastUrl, '$_host/verify');
    });

    test('browserAwaitHost 优先于 webView 自带的验证能力', () async {
      final host = _CountingAwaitHost();
      // webView 的验证调用会超时：调用成功即证明走的是统一宿主。
      final evaluator = IsolateJsEvaluator(
        webView: _TimeoutWebView(),
        browserAwaitHost: host,
      );
      addTearDown(evaluator.close);

      final result = await evaluator.evaluate(
        '(async () => {'
        '  await java.startBrowserAwait("$_host/verify", "人机验证");'
        '  return "ok";'
        '})()',
        context: const RuleContext(baseUrl: _host, sourceUrl: _host),
      );

      expect(result.values, <String>['ok']);
      expect(host.openCalls, 1);
    });

    test('宿主声明平台不支持时 JS 得到 E_CAPABILITY_UNSUPPORTED 且不发起 RPC', () async {
      final host = _CountingAwaitHost(supports: false);
      final evaluator = IsolateJsEvaluator(browserAwaitHost: host);
      addTearDown(evaluator.close);

      final result = await evaluator.evaluate(
        '(async () => {'
        '  try {'
        '    await java.startBrowserAwait("$_host/verify", "人机验证");'
        '    return "resolved";'
        '  } catch (e) {'
        '    return "err:" + e.code;'
        '  }'
        '})()',
        context: const RuleContext(baseUrl: _host, sourceUrl: _host),
      );

      expect(result.values, <String>[
        'err:${RuleDiagnosticCode.capabilityUnsupported}',
      ]);
      expect(host.openCalls, 0);
    });
  });

  group('主侧 HTTP RPC 二次校验', () {
    test('拒绝私网 / 本机目标与 proxy、dnsIp、dnsIps，跨源与同源公网目标放行', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        '$_host/api': 'ok',
        'https://93.184.216.35/api': 'cross-origin-ip-ok',
        'https://cdn.example.net/api': 'cross-origin-host-ok',
      });
      final evaluator = IsolateJsEvaluator(httpClient: http);
      addTearDown(evaluator.close);

      Future<void> expectRejected(
        Map<String, Object?> payload, {
        required String? origin,
      }) async {
        final before = http.requests.length;
        await expectLater(
          evaluator.debugHandleHttpRpc(payload, originSourceUrl: origin),
          throwsA(isA<Exception>()),
        );
        // 被拒绝的 RPC 绝不允许落到真实 HTTP 客户端。
        expect(http.requests, hasLength(before));
      }

      const Map<String, Object?> sameOrigin = <String, Object?>{
        'url': '$_host/api',
      };
      // 私网 / 本机目标：静态公网主机校验拒绝。
      await expectRejected(
        const <String, Object?>{'url': 'http://127.0.0.1/api'},
        origin: _host,
      );
      await expectRejected(
        const <String, Object?>{'url': 'https://10.0.0.1/api'},
        origin: _host,
      );
      await expectRejected(
        const <String, Object?>{'url': 'http://localhost/api'},
        origin: _host,
      );
      // 私网基址：基准本身不通过静态公网主机校验。
      await expectRejected(sameOrigin, origin: 'http://127.0.0.1');
      // 缺基准（无 sourceUrl）：无法解析相对地址 / 构造桥，一律拒绝。
      await expectRejected(sameOrigin, origin: null);
      await expectRejected(sameOrigin, origin: '');
      // 出口覆盖 / 指定解析目的地：payload 里出现即拒绝。
      await expectRejected(
        const <String, Object?>{
          'url': '$_host/api',
          'proxy': 'socks5://127.0.0.1:1080',
        },
        origin: _host,
      );
      await expectRejected(
        const <String, Object?>{'url': '$_host/api', 'dnsIp': '10.0.0.1'},
        origin: _host,
      );
      await expectRejected(
        const <String, Object?>{
          'url': '$_host/api',
          'dnsIps': <Object?>['10.0.0.1', '10.0.0.2'],
        },
        origin: _host,
      );

      // 跨源公网目标（公网 IP 字面量）：放行并真正发出请求。
      final crossOriginIp = await evaluator.debugHandleHttpRpc(
        const <String, Object?>{'url': 'https://93.184.216.35/api'},
        originSourceUrl: _host,
      );
      expect(crossOriginIp, isA<Map<String, Object?>>());
      expect(http.requests, hasLength(1));
      expect(http.requests.last.url, 'https://93.184.216.35/api');

      // 跨源公网域名：同样放行并真正发出请求。
      final crossOriginHost = await evaluator.debugHandleHttpRpc(
        const <String, Object?>{'url': 'https://cdn.example.net/api'},
        originSourceUrl: _host,
      );
      expect(crossOriginHost, isA<Map<String, Object?>>());
      expect(http.requests, hasLength(2));
      expect(http.requests.last.url, 'https://cdn.example.net/api');

      // 同源 + 公网主机：放行并真正发出请求。
      final ok = await evaluator.debugHandleHttpRpc(
        sameOrigin,
        originSourceUrl: _host,
      );
      expect(ok, isA<Map<String, Object?>>());
      expect(http.requests, hasLength(3));
      expect(http.requests.last.url, '$_host/api');
    });
  });

  group('RPC 归属', () {
    test('已取消求值的迟到 HTTP RPC 结果不会回传给下一次求值', () async {
      final gateA = Completer<SourceResponse>();
      final gateB = Completer<SourceResponse>();
      final http = _GateHttpClient(<String, Completer<SourceResponse>>{
        '$_host/slow-a': gateA,
        '$_host/slow-b': gateB,
      });
      final evaluator = IsolateJsEvaluator(httpClient: http);
      addTearDown(evaluator.close);

      // 先热身：worker 已就绪，保证 A 的 RPC 在取消之前就发到主侧。
      final warmup = await evaluator.evaluate(
        '1',
        context: const RuleContext(baseUrl: _host, sourceUrl: _host),
      );
      expect(warmup.diagnostics, isEmpty);

      final executionA = evaluator.beginExecution(
        budget: const Duration(seconds: 10),
      );
      addTearDown(executionA.dispose);
      final pendingA = evaluator.evaluateWithExecution(
        // ajax 的 RPC 先同步发出，随后死循环把 worker 事件循环堵死：主侧的
        // cancel 无法被 worker 处理，宽限期后直接 kill 并重建 worker。
        'java.ajax("$_host/slow-a"); while (true) {}',
        context: const RuleContext(baseUrl: _host, sourceUrl: _host),
        execution: executionA,
      );
      await _waitUntil(() => http.requests.isNotEmpty);
      executionA.cancel(JsStopReason.cancelled);
      final evalA = await pendingA;
      expect(
        evalA.diagnostics.map((d) => d.code),
        contains(RuleDiagnosticCode.cancelled),
      );

      // B 在新 worker 里发出自己的首个 RPC（rpcId 又从 1 起）。
      final pendingB = evaluator.evaluate(
        'String(java.ajax("$_host/slow-b"))',
        context: const RuleContext(baseUrl: _host, sourceUrl: _host),
      );
      await _waitUntil(() => http.requests.length >= 2);
      // A 的迟到结果此时才回来：绝不能被当作 B 的 RPC 结果回传。
      gateA.complete(
        const SourceResponse(
          url: '$_host/slow-a',
          statusCode: 200,
          body: 'stale-A',
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));
      gateB.complete(
        const SourceResponse(
          url: '$_host/slow-b',
          statusCode: 200,
          body: 'fresh-B',
        ),
      );

      final evalB = await pendingB;
      expect(evalB.diagnostics, isEmpty);
      expect(evalB.values, <String>['fresh-B']);
    }, timeout: const Timeout(Duration(seconds: 30)));
  });
}

/// 轮询等待 [condition] 成立；超时直接失败（避免测试悬挂）。
Future<void> _waitUntil(bool Function() condition) async {
  final stopwatch = Stopwatch()..start();
  while (!condition()) {
    if (stopwatch.elapsed > const Duration(seconds: 10)) {
      fail('等待条件超时');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

/// WebView 适配器 fake：渲染与浏览器验证都直接抛 [TimeoutException]。
///
/// 用于验证主 isolate 回传 `kind: timeout` 后，worker 侧 `_RpcSourceWebView`
/// 的 `on TimeoutException` 降级为 `SourceWebViewErrorCode.timeout`。
class _TimeoutWebView implements SourceWebView, SourceBrowserAwaitHost {
  @override
  bool get isSupported => true;

  @override
  bool get supportsBrowserAwait => true;

  @override
  Future<SourceWebViewResult> render(SourceWebViewRequest request) async {
    throw TimeoutException('webview timeout');
  }

  @override
  Future<SourceBrowserAwaitResult> openBrowserAwait(
    SourceBrowserAwaitRequest request,
  ) async {
    throw TimeoutException('browser await timeout');
  }

  @override
  void cancelBrowserAwait() {}

  @override
  void close() {}
}

/// 只实现浏览器验证契约的 fake 宿主（不实现 [SourceWebView]）。
class _CountingAwaitHost implements SourceBrowserAwaitHost {
  _CountingAwaitHost({this.supports = true});

  final bool supports;
  int openCalls = 0;
  String? lastUrl;

  @override
  bool get supportsBrowserAwait => supports;

  @override
  Future<SourceBrowserAwaitResult> openBrowserAwait(
    SourceBrowserAwaitRequest request,
  ) async {
    openCalls++;
    lastUrl = request.url;
    return const SourceBrowserAwaitResult();
  }

  @override
  void cancelBrowserAwait() {}
}

/// 可挂起的 HTTP 客户端：命中 [gates] 的 URL 一直等到对应 Completer 完成。
class _GateHttpClient implements SourceHttpClient {
  _GateHttpClient(this.gates);

  final Map<String, Completer<SourceResponse>> gates;
  final List<SourceRequest> requests = <SourceRequest>[];

  @override
  Future<SourceResponse> send(SourceRequest request) {
    requests.add(request);
    final gate = gates[request.url];
    if (gate == null) {
      return Future<SourceResponse>.value(
        SourceResponse(url: request.url, statusCode: 404, body: 'not found'),
      );
    }
    return gate.future;
  }

  @override
  void close() {}
}

/// 不支持快照的 Cookie 存储（既非 PersistableCookieStore 也非
/// InMemoryCookieStore）：主侧快照为 null，worker 镜像应每次清空。
class _OpaqueCookieStore implements CookieStore {
  final List<List<String>> savedHeaders = <List<String>>[];

  @override
  String? getCookieHeader(String url) => null;

  @override
  void saveFromResponse(String url, List<String> setCookieHeaders) {
    savedHeaders.add(List<String>.of(setCookieHeaders));
  }

  @override
  void clear(String url) {}
}
