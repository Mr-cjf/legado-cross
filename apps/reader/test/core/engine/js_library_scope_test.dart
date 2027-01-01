import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/engine/default_rule_engine.dart';
import 'package:legado_cross/core/engine/js_interpreter_evaluator.dart';
import 'package:legado_cross/core/engine/js_library_scope.dart';

/// 日志 #210 的误杀形态：真实书源用 `function Map(e)` 做映射查表。
const String _mapLibrary = r'''
function Map(e) {
    return e === '0' ? '列表' : '详情';
}
''';

/// 日志 #125 的误杀形态：漫蛙书源顶层 `var defaultUrl = 'https://manwa.me';`。
const String _manwaLibrary = r'''
var defaultUrl = 'https://manwa.me';
function absoluteUrl(e) {
    return defaultUrl + e;
}
''';

void main() {
  group('保留名集合收缩（内建对象名不再误杀）', () {
    test('内建对象名函数声明不再被保留名拒绝', () {
      const source = '''
function Map(e) {}
function Object(e) {}
function Array(e) {}
function String(e) {}
function Number(e) {}
function Date(e) {}
function JSON(e) {}
function Math(e) {}
function Intl(e) {}
''';
      final result = JsLibraryScope.wrap(source);
      expect(result.ok, isTrue, reason: result.message);
      expect(result.identifiers, <String>[
        'Map',
        'Object',
        'Array',
        'String',
        'Number',
        'Date',
        'JSON',
        'Math',
        'Intl',
      ]);
      expect(JsLibraryScope.hasReservedIdentifiers(result), isFalse);
    });

    test('真实误杀样本 function Map(e) 通过预检', () {
      final result = JsLibraryScope.wrap(_mapLibrary);
      expect(result.ok, isTrue, reason: result.message);
      expect(result.identifiers, <String>['Map']);
      expect(JsLibraryScope.hasReservedIdentifiers(result), isFalse);
      expect(result.scopedCode, contains('function Map(e)'));
    });

    test('危险名函数声明仍被保留名拒绝', () {
      for (final name in <String>[
        'eval',
        'Function',
        'arguments',
        '__proto__',
        'prototype',
        'constructor',
      ]) {
        final result = JsLibraryScope.wrap('function $name(e) { return e; }');
        expect(result.ok, isTrue, reason: '$name 的写法本身仍可解析');
        expect(
          JsLibraryScope.hasReservedIdentifiers(result),
          isTrue,
          reason: '危险名 $name 仍必须按保留名拒绝',
        );
      }
    });

    test('宿主对象名函数声明仍被保留名拒绝', () {
      for (final name in <String>[
        'result',
        'baseUrl',
        'sourceKey',
        'book',
        'chapter',
        'java',
        'Packages',
        'cache',
        'source',
        'cookie',
        'console',
        'window',
        'document',
        'global',
        'globalThis',
        'self',
      ]) {
        final result = JsLibraryScope.wrap('function $name(e) { return e; }');
        expect(result.ok, isTrue, reason: '$name 的写法本身仍可解析');
        expect(
          JsLibraryScope.hasReservedIdentifiers(result),
          isTrue,
          reason: '宿主名 $name 仍必须按保留名拒绝',
        );
      }
    });

    test('危险名/宿主名的字符串常量绑定仍被拒绝', () {
      for (final name in <String>['eval', 'constructor', 'result', 'java']) {
        final result = JsLibraryScope.wrap("const $name = 'x';");
        expect(result.ok, isFalse, reason: name);
        expect(result.error, JsLibraryScopeError.unsupportedDeclaration);
      }
    });
  });

  group('顶层 var 字符串常量绑定', () {
    test('真实误杀样本 var defaultUrl 被接受', () {
      final result = JsLibraryScope.wrap(_manwaLibrary);
      expect(result.ok, isTrue, reason: result.message);
      expect(result.identifiers, <String>['absoluteUrl']);
      expect(JsLibraryScope.hasReservedIdentifiers(result), isFalse);
      expect(
        result.scopedCode,
        contains("var defaultUrl = 'https://manwa.me';"),
      );
    });

    test('var 与 let/const 同等受限：非字符串字面量与多声明仍被拒绝', () {
      final nonLiteral = JsLibraryScope.wrap('var a = compute();');
      expect(nonLiteral.ok, isFalse);
      expect(nonLiteral.error, JsLibraryScopeError.unsupportedDeclaration);

      final multi = JsLibraryScope.wrap("var a = 'x', b = 'y';");
      expect(multi.ok, isFalse);
      expect(multi.error, JsLibraryScopeError.unsupportedDeclaration);

      final destructuring = JsLibraryScope.wrap("var {a} = 'x';");
      expect(destructuring.ok, isFalse);
      expect(destructuring.error, JsLibraryScopeError.unsupportedDeclaration);
    });
  });

  group('顶层静态字面量（数组/对象）与赋值语句', () {
    test('顶层数组字面量（嵌套对象）通过', () {
      const source = '''
var WND_DEFAULT = 'https://www.wnadult.shop';
var WND_UA = 'Mozilla/5.0';
var WND_CATES = [
  { name: '全部', id: 0, subs: [] },
  { name: '同人誌', id: 5, subs: [{ name: '日語', id: 12 }] }
];
function wnd_cateLabel(id) {
  return WND_CATES[0].name + id;
}
''';
      final result = JsLibraryScope.wrap(source);
      expect(result.ok, isTrue, reason: result.message);
      expect(result.identifiers, <String>['wnd_cateLabel']);
      expect(result.scopedCode, contains('var WND_CATES ='));
    });

    test('顶层对象字面量通过', () {
      const source = '''
var config = { a: 1, b: 'x', c: [true, null] };
function f() { return config; }
''';
      final result = JsLibraryScope.wrap(source);
      expect(result.ok, isTrue, reason: result.message);
      expect(result.identifiers, <String>['f']);
    });

    test('顶层无声明字面量赋值语句通过（含数字键对象与无插值模板）', () {
      const source = r'''
function getUrl(_) { return api[0]; }
var api = ["https://www.wn02.uk/", "https://www.wn01.uk/"];
flfl = {
  1: ["同人/汉化", 1],
  12: ["同人/日语", 2]
};
tg = 'Y29uc3Q=';
s_c_ua = `'Microsoft Edge';v='131'`;
cfg = { a: 1 };
''';
      final result = JsLibraryScope.wrap(source);
      expect(result.ok, isTrue, reason: result.message);
      expect(result.identifiers, <String>['getUrl']);
    });

    test('顶层孤立分号（空语句）被忽略', () {
      const source = '''
function f() { return 1; };
;
var a = [1];
''';
      final result = JsLibraryScope.wrap(source);
      expect(result.ok, isTrue, reason: result.message);
      expect(result.identifiers, <String>['f']);
    });

    test('非法字面量与赋值形态仍被拒绝', () {
      for (final source in <String>[
        "var f = eval('1');",
        'var f = compute();',
        'var a = [compute()];',
        'var o = {a: getX()};',
        'var o = {a: this.x};',
        'var o = {a: function () { return 1; }};',
        'var o = {[k]: 1};',
        'var o = {...x};',
        'var a = [...x];',
        'var a = /x/;',
        'var f = 1, g = 2;',
        r'var x = `a${1}`;',
        'obj.prop = 1;',
        'foo();',
        'tg += 1;',
        'tg = [x];',
        "java = 'x';",
      ]) {
        final result = JsLibraryScope.wrap(source);
        expect(result.ok, isFalse, reason: source);
        expect(
          result.error,
          JsLibraryScopeError.unsupportedDeclaration,
          reason: source,
        );
      }
    });
  });

  group('外部 jsLib URL 专用诊断', () {
    test('JSON 映射 URL 报专用原因，不再报「未通过静态预检」', () {
      final result = JsLibraryScope.wrap(
        '{"古风漫画":"https://example.com/jsLib.js"}',
      );
      expect(result.ok, isFalse);
      expect(result.error, JsLibraryScopeError.scriptUrl);
      expect(JsLibraryScope.isExternalScriptUrl(result), isTrue);
      expect(result.message, startsWith('外部 jsLib URL 不支持：'));
      expect(result.message, contains('JSON 映射 URL'));
      expect(result.message, isNot(contains('未通过静态预检')));
      // 不回显 URL 原文。
      expect(result.message, isNot(contains('example.com')));
    });

    test('scheme:// 与协议相对 URL 报专用原因', () {
      for (final source in <String>[
        'https://example.com/jsLib.js',
        '//example.com/jsLib.js',
      ]) {
        final result = JsLibraryScope.wrap(source);
        expect(result.ok, isFalse, reason: source);
        expect(result.error, JsLibraryScopeError.scriptUrl);
        expect(JsLibraryScope.isExternalScriptUrl(result), isTrue);
        expect(result.message, startsWith('外部 jsLib URL 不支持：'));
        expect(result.message, isNot(contains('未通过静态预检')));
        expect(result.message, isNot(contains('example.com')));
      }
    });

    test('data: URL 报专用原因', () {
      final result = JsLibraryScope.wrap(
        'data:text/javascript,function%20f(){}',
      );
      expect(result.ok, isFalse);
      expect(result.error, JsLibraryScopeError.scriptUrl);
      expect(JsLibraryScope.isExternalScriptUrl(result), isTrue);
      expect(result.message, contains('data: URL'));
      expect(result.message, isNot(contains('未通过静态预检')));
    });

    test('不含 URL 的 JSON 与内联源码不误判为外部 URL', () {
      final json = JsLibraryScope.wrap('{"a":"b"}');
      expect(JsLibraryScope.isExternalScriptUrl(json), isFalse);
      final inline = JsLibraryScope.wrap(_mapLibrary);
      expect(JsLibraryScope.isExternalScriptUrl(inline), isFalse);
    });
  });

  group('externalJsLibUrls 解析 JSON 映射 URL', () {
    test('对象映射与数组中的 http(s) URL 按出现顺序去重返回', () {
      final map = JsLibraryScope.externalJsLibUrls(
        '{"a":"https://a.example.com/lib.js",'
        '"b":"https://b.example.com/lib.js"}',
      );
      expect(map, isNotNull);
      expect(map!.unsupported, isFalse);
      expect(map.urls, <String>[
        'https://a.example.com/lib.js',
        'https://b.example.com/lib.js',
      ]);

      final list = JsLibraryScope.externalJsLibUrls(
        '["http://a.example.com/lib.js",'
        '"https://a.example.com/lib.js",'
        '"http://a.example.com/lib.js"]',
      );
      expect(list, isNotNull);
      expect(list!.unsupported, isFalse);
      expect(list.urls, <String>[
        'http://a.example.com/lib.js',
        'https://a.example.com/lib.js',
      ]);
    });

    test('含非 http(s) 外部 URL 时标记 unsupported', () {
      for (final source in <String>[
        '{"a":"https://a.example.com/lib.js","b":"file:///etc/passwd"}',
        '{"a":"data:text/javascript,function%20f(){}"}',
        '{"a":"//cdn.example.com/lib.js"}',
      ]) {
        final parsed = JsLibraryScope.externalJsLibUrls(source);
        expect(parsed, isNotNull, reason: source);
        expect(parsed!.unsupported, isTrue, reason: source);
      }
    });

    test('非外部 URL 的 JSON 映射、内联源码、纯 URL 与 data: 返回 null', () {
      for (final source in <String>[
        'function f(){return 1;}',
        'https://example.com/lib.js',
        'data:text/javascript,function f(){}',
        '{"a":"b"}',
      ]) {
        expect(
          JsLibraryScope.externalJsLibUrls(source),
          isNull,
          reason: source,
        );
      }
    });
  });

  group('其他拒绝条件保持不变', () {
    test('空、语法错误、异步/类声明、超限与非法绑定仍被拒绝', () {
      expect(JsLibraryScope.wrap('   ').error, JsLibraryScopeError.empty);
      expect(
        JsLibraryScope.wrap('function f( {').error,
        JsLibraryScopeError.syntaxError,
      );
      expect(
        JsLibraryScope.wrap('async function f(e) { return e; }').error,
        JsLibraryScopeError.unsupportedDeclaration,
      );
      expect(
        JsLibraryScope.wrap('class A {}').error,
        JsLibraryScopeError.unsupportedDeclaration,
      );
      expect(JsLibraryScope.wrap("let a = 'x';").ok, isTrue);
      final tooMany = StringBuffer();
      for (var i = 0; i < JsLibraryScope.maxFunctions + 1; i++) {
        tooMany.writeln('function f$i(e) { return e; }');
      }
      expect(
        JsLibraryScope.wrap(tooMany.toString()).error,
        JsLibraryScopeError.tooLarge,
      );
      final tooLong = 'function f() {}${'x' * JsLibraryScope.maxLibraryLength}';
      expect(JsLibraryScope.wrap(tooLong).error, JsLibraryScopeError.tooLarge);
      final tooManyBindings = StringBuffer();
      for (var i = 0; i < JsLibraryScope.maxStringBindings + 1; i++) {
        tooManyBindings.writeln("var v$i = 'x';");
      }
      expect(
        JsLibraryScope.wrap(tooManyBindings.toString()).error,
        JsLibraryScopeError.tooLarge,
      );
    });
  });

  group('预检上限放宽（第三方 jsLib 规模）', () {
    test('新上限内的 512 个函数与 64 个字符串绑定通过', () {
      final buffer = StringBuffer();
      for (var i = 0; i < JsLibraryScope.maxFunctions; i++) {
        buffer.writeln('function f$i() { return 1; }');
      }
      for (var i = 0; i < JsLibraryScope.maxStringBindings; i++) {
        buffer.writeln("var v$i = '${'x' * 200}';");
      }
      final source = buffer.toString();
      expect(source.length, lessThan(JsLibraryScope.maxLibraryLength));
      final result = JsLibraryScope.wrap(source);
      expect(result.ok, isTrue, reason: result.message);
      expect(result.identifiers, hasLength(JsLibraryScope.maxFunctions));
    });

    test('约 200KB 的库在新上限内通过（旧 65536 上限会拒）', () {
      final source = "function big() { return '${'x' * 200000}'; }\n";
      expect(source.length, greaterThan(65536));
      expect(source.length, lessThan(JsLibraryScope.maxLibraryLength));
      final result = JsLibraryScope.wrap(source);
      expect(result.ok, isTrue, reason: result.message);
      expect(result.identifiers, <String>['big']);
    });

    test('单值 2048 与绑定总值 16384 边界通过', () {
      final single = JsLibraryScope.wrap("var big = '${'x' * 2048}';");
      expect(single.ok, isTrue, reason: single.message);
      final total = StringBuffer();
      for (var i = 0; i < 64; i++) {
        total.writeln("var v$i = '${'x' * 256}';");
      }
      final atLimit = JsLibraryScope.wrap(total.toString());
      expect(atLimit.ok, isTrue, reason: atLimit.message);
    });

    test('超出新上限（600 函数 / >256KB / 65 绑定 / 单值 2049 / 总值 16385）被拒', () {
      final tooManyFunctions = StringBuffer();
      for (var i = 0; i < 600; i++) {
        tooManyFunctions.writeln('function f$i() { return 1; }');
      }
      expect(
        JsLibraryScope.wrap(tooManyFunctions.toString()).error,
        JsLibraryScopeError.tooLarge,
      );

      final tooLong =
          'function f() {}'
          '${'x' * (JsLibraryScope.maxLibraryLength - 14)}';
      expect(tooLong.length, JsLibraryScope.maxLibraryLength + 1);
      expect(JsLibraryScope.wrap(tooLong).error, JsLibraryScopeError.tooLarge);

      final tooManyBindings = StringBuffer();
      for (var i = 0; i < 65; i++) {
        tooManyBindings.writeln("var v$i = 'x';");
      }
      expect(
        JsLibraryScope.wrap(tooManyBindings.toString()).error,
        JsLibraryScopeError.tooLarge,
      );

      expect(
        JsLibraryScope.wrap("var big = '${'x' * 2049}';").error,
        JsLibraryScopeError.tooLarge,
      );

      final tooLargeTotal = StringBuffer();
      for (var i = 0; i < 64; i++) {
        tooLargeTotal.writeln("var v$i = '${'x' * (i == 63 ? 257 : 256)}';");
      }
      expect(
        JsLibraryScope.wrap(tooLargeTotal.toString()).error,
        JsLibraryScopeError.tooLarge,
      );
    });
  });

  group('jsLib 注入（端到端）', () {
    final engine = DefaultRuleEngine(
      jsEvaluator: const JsInterpreterEvaluator(),
    );

    Future<RuleResponse> run(String rule, String jsLib) {
      return engine.evaluate(
        RuleRequest(
          rule: rule,
          content: '',
          mode: RuleResultMode.first,
          context: RuleContext(jsLib: jsLib),
        ),
      );
    }

    test('顶层 var + function Map 的 jsLib 现在被注入并可调用', () async {
      const lib = '''
var defaultUrl = 'https://manwa.me';
function Map(e) {
    return defaultUrl + '/' + e;
}
''';
      final res = await run("@js:\nMap('list')", lib);
      expect(res.diagnostics, isEmpty);
      expect(res.values, <String>['https://manwa.me/list']);
    });

    test('危险名 jsLib 仍不注入并给出保留名诊断', () async {
      final res = await run("@js:\n'ok'", 'function eval(e) { return e; }');
      expect(res.values, <String>['ok']);
      expect(
        res.diagnostics.map((d) => d.message),
        contains('[js] 书源 jsLib 声明了保留名，未注入全局函数库'),
      );
    });

    test('顶层数组字面量绑定与字面量赋值的 jsLib 被注入并可调用', () async {
      const lib = '''
var C = [{name: '全部', id: 0}];
tg = 'ok';
function label() {
  return C[0].name + tg;
}
''';
      final res = await run('@js:\nlabel()', lib);
      expect(res.diagnostics, isEmpty);
      expect(res.values, <String>['全部ok']);
    });
  });
}
