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
      final result = JsLibraryScope.wrap('data:text/javascript,function%20f(){}');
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

  group('其他拒绝条件保持不变', () {
    test('空、语法错误、异步/类声明、超限与非法绑定仍被拒绝', () {
      expect(
        JsLibraryScope.wrap('   ').error,
        JsLibraryScopeError.empty,
      );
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
      expect(
        JsLibraryScope.wrap("let a = 'x';").ok,
        isTrue,
      );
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

  group('jsLib 注入（端到端）', () {
    final engine = DefaultRuleEngine(jsEvaluator: const JsInterpreterEvaluator());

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
      final res = await run(
        "@js:\n'ok'",
        'function eval(e) { return e; }',
      );
      expect(res.values, <String>['ok']);
      expect(
        res.diagnostics.map((d) => d.message),
        contains('[js] 书源 jsLib 声明了保留名，未注入全局函数库'),
      );
    });
  });
}
