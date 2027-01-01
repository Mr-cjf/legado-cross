/// JS 宿主 `source` 只读快照桥（[buildJsSourceBridge]）测试。
///
/// 覆盖：
/// - `getKey()` / `bookSourceUrl` 返回真实书源 URL；页面 `baseUrl` 与内部
///   `sourceKey` 是独立字段，不互相替代；
/// - Legado 属性别名 `key`（同 `getKey()`）、`loginUrl`、`enabledCookieJar`
///   可读，缺省时键仍存在（`loginUrl` 为 null、`enabledCookieJar` 为 false）；
/// - `getVariable()` 返回真实可空变量：null 保持 null、空串保持空串、不 trim；
/// - 敏感头（Cookie / Authorization / Proxy-Authorization / API key 等）被过滤，
///   公开头保留，头名大小写与 `-`/`_` 差异等价；
/// - 只读：键集合精确，无 `setVariable` / `putVariable` / `set` / `put` /
///   `write` 等写入成员；
/// - 不保留输入 headers 的可变引用，构造后修改入参不影响桥；
/// - 缺省/空 `sourceKey` 回退真实书源 URL、`baseUrl` 默认空串、空头为 `{}`；
/// - 经 js_interpreter 注入为 `source` 全局后的 JS 往返读取。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:js_interpreter/js_interpreter.dart';
import 'package:legado_cross/core/engine/js_source_bridge.dart';

/// 桥的只读成员全集（新增成员必须同步此断言，避免写入成员混入）。
const Set<String> _expectedMembers = <String>{
  'getKey',
  'key',
  'bookSourceUrl',
  'loginUrl',
  'enabledCookieJar',
  'getVariable',
  'variable',
  'baseUrl',
  'sourceKey',
  'header',
};

void main() {
  group('buildJsSourceBridge', () {
    test('getKey()/bookSourceUrl 返回真实书源 URL，baseUrl 与 sourceKey 独立', () {
      final source = buildJsSourceBridge(
        bookSourceUrl: 'https://example.com/source.json',
        sourceKey: 'internal-key-7',
        baseUrl: 'https://example.com/page/chapter-1',
        variable: '{"k":1}',
      );

      expect(source['getKey'](), 'https://example.com/source.json');
      expect(source['bookSourceUrl'], 'https://example.com/source.json');
      // 内部键与页面地址各自独立，不顶替真实书源 URL。
      expect(source['sourceKey'], 'internal-key-7');
      expect(source['baseUrl'], 'https://example.com/page/chapter-1');
      expect(source['sourceKey'], isNot(source['bookSourceUrl']));
      expect(source['baseUrl'], isNot(source['bookSourceUrl']));
      // 多余实参被忽略，仍返回真实书源 URL。
      expect(source['getKey']('ignored'), 'https://example.com/source.json');
    });

    test('getVariable() 返回真实可空变量：null/空串/原样文本', () {
      final missing = buildJsSourceBridge(
        bookSourceUrl: 'https://example.com/a',
      );
      expect(missing['getVariable'](), isNull);
      expect(missing['variable'], isNull);

      final empty = buildJsSourceBridge(
        bookSourceUrl: 'https://example.com/a',
        variable: '',
      );
      expect(empty['getVariable'](), '');
      expect(empty['variable'], '');

      const raw = ' {"k": 1} ';
      final verbatim = buildJsSourceBridge(
        bookSourceUrl: 'https://example.com/a',
        variable: raw,
      );
      expect(verbatim['getVariable'](), raw);
      expect(verbatim['variable'], raw);
      expect(verbatim['getVariable']('ignored'), raw);
    });

    test('过滤 Cookie/Authorization/Proxy-Authorization/API key 等敏感头', () {
      final source = buildJsSourceBridge(
        bookSourceUrl: 'https://example.com/a',
        headers: <String, String>{
          'User-Agent': 'Legado/1.0',
          'Accept': 'application/json',
          'Accept-Language': 'zh-CN',
          'Content-Type': 'application/json',
          'Referer': 'https://example.com/',
          'Cookie': 'sid=secret-cookie',
          'set-cookie': 'sid=secret-set-cookie',
          'Authorization': 'Bearer secret-bearer',
          'Proxy-Authorization': 'Basic secret-proxy',
          'X-Api-Key': 'secret-api-key',
          'api_key': 'secret-api-key-2',
          'X-Auth-Token': 'secret-auth-token',
          'X-Client-Secret': 'secret-client',
          'X-Session-Id': 'secret-session',
          'X-Password': 'secret-password',
        },
      );

      final parsed = jsonDecode(source['header'] as String) as Map<String, dynamic>;
      expect(parsed.keys, <String>[
        'User-Agent',
        'Accept',
        'Accept-Language',
        'Content-Type',
        'Referer',
      ]);
      expect(parsed['User-Agent'], 'Legado/1.0');
      // 任何敏感值都不得出现在快照文本中。
      final text = source['header'] as String;
      expect(text.contains('secret'), isFalse);
      expect(text.toLowerCase().contains('cookie'), isFalse);
      expect(text.toLowerCase().contains('authorization'), isFalse);
      expect(text.toLowerCase().contains('api'), isFalse);
    });

    test('无 set/write 成员：键集合精确只读', () {
      final source = buildJsSourceBridge(
        bookSourceUrl: 'https://example.com/a',
      );

      expect(source.keys.toSet(), _expectedMembers);
      for (final name in <String>[
        'setVariable',
        'putVariable',
        'set',
        'put',
        'write',
        'remove',
        'delete',
        'clear',
        'update',
      ]) {
        expect(source.containsKey(name), isFalse, reason: '不应存在写入成员 $name');
      }
      // 返回的字符串成员不可变：同一取值重复读取稳定。
      expect(source['header'], source['header']);
    });

    test('不保留输入 headers Map 的可变引用', () {
      final headers = <String, String>{
        'User-Agent': 'A',
        'Cookie': 'sid=1',
      };
      final source = buildJsSourceBridge(
        bookSourceUrl: 'https://example.com/a',
        headers: headers,
      );

      // 构造后修改入参：改值、加公开头、加敏感头。
      headers['User-Agent'] = 'B';
      headers['X-New'] = 'C';
      headers['Authorization'] = 'Bearer leaked';

      final parsed = jsonDecode(source['header'] as String) as Map<String, dynamic>;
      expect(parsed, <String, dynamic>{'User-Agent': 'A'});
    });

    test('缺省/空 sourceKey 回退真实 URL，baseUrl 默认空串，空头为 {}', () {
      final source = buildJsSourceBridge(
        bookSourceUrl: 'https://example.com/a',
      );

      expect(source['sourceKey'], 'https://example.com/a');
      expect(source['baseUrl'], '');
      expect(source['header'], '{}');
      expect(source['getVariable'](), isNull);

      final emptyKey = buildJsSourceBridge(
        bookSourceUrl: 'https://example.com/a',
        sourceKey: '',
        headers: const <String, String>{'Cookie': 'sid=1'},
      );
      expect(emptyKey['sourceKey'], 'https://example.com/a');
      expect(emptyKey['header'], '{}');
    });

    test('Legado 属性别名 key/loginUrl/enabledCookieJar 可读且缺省键仍存在', () {
      final defaults = buildJsSourceBridge(
        bookSourceUrl: 'https://example.com/source.json',
        sourceKey: 'internal-key-7',
      );
      // `key` 与 `getKey()` / `bookSourceUrl` 同值（Legado getKey() 别名），
      // 与内部 `sourceKey` 互不替代。
      expect(defaults['key'], 'https://example.com/source.json');
      expect(defaults['key'], defaults['getKey']());
      expect(defaults['key'], defaults['bookSourceUrl']);
      expect(defaults['key'], isNot(defaults['sourceKey']));
      // 缺省时键存在、值为 null / false：脚本读取不抛 ReferenceError。
      expect(defaults.containsKey('loginUrl'), isTrue);
      expect(defaults['loginUrl'], isNull);
      expect(defaults['enabledCookieJar'], isFalse);

      final configured = buildJsSourceBridge(
        bookSourceUrl: 'https://example.com/source.json',
        loginUrl: 'https://example.com/login.js',
        enabledCookieJar: true,
      );
      expect(configured['loginUrl'], 'https://example.com/login.js');
      expect(configured['enabledCookieJar'], isTrue);
    });

    test('JS 往返：source 全局读取真实 URL/变量/页面地址/内部键/过滤后头', () {
      final interpreter = JSInterpreter();
      final source = buildJsSourceBridge(
        bookSourceUrl: 'https://example.com/source.json',
        sourceKey: 'internal-1',
        baseUrl: 'https://example.com/page',
        variable: '{"k":1}',
        loginUrl: 'https://example.com/login.js',
        enabledCookieJar: true,
        headers: <String, String>{
          'User-Agent': 'UA',
          'Authorization': 'Bearer leaked',
        },
      );
      interpreter.setGlobal('source', source);

      expect(
        interpreter.evalToDart('source.getKey()'),
        'https://example.com/source.json',
      );
      expect(
        interpreter.evalToDart('source.bookSourceUrl'),
        'https://example.com/source.json',
      );
      expect(interpreter.evalToDart('source.getVariable()'), '{"k":1}');
      expect(interpreter.evalToDart('source.variable'), '{"k":1}');
      expect(interpreter.evalToDart('source.baseUrl'), 'https://example.com/page');
      expect(interpreter.evalToDart('source.sourceKey'), 'internal-1');
      expect(
        interpreter.evalToDart('source.key'),
        'https://example.com/source.json',
      );
      expect(
        interpreter.evalToDart('source.loginUrl'),
        'https://example.com/login.js',
      );
      expect(interpreter.evalToDart('source.enabledCookieJar'), isTrue);
      expect(
        interpreter.evalToDart('source.header'),
        '{"User-Agent":"UA"}',
      );
    });
  });
}
