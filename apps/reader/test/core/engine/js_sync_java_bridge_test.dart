/// JS 宿主 `java.base64Encode` / `java.base64Decode` / `java.encodeURI`
/// 同步桥（[buildJsSyncJavaBridge]）测试。
///
/// 覆盖：
/// - 默认 Base64：UTF-8 字节、标准字母表、带 `=` 填充、不换行；
/// - 单参解码：接受 URL-safe（`-`/`_`）、无填充/多填充、跳过非法字符（空白/
///   换行/杂字符）；畸形长度（有效字符数 mod 4 == 1）上报 `E_JS_EXCEPTION`；
/// - 重载：仅支持单参 String；多余实参明确拒绝并上报
///   `E_CAPABILITY_UNSUPPORTED`；非 String 实参上报 `E_JS_EXCEPTION`；
/// - `encodeURI` 锁定策略：空格 → `%20`、`+` 原样保留、保留字符不转义、
///   Unicode 按 UTF-8 百分号转义；
/// - 输入/输出长度上限原子拒绝并上报 `E_RESOURCE_LIMIT`；
/// - `onError` 只含错误码与成员名，不含参数原文；
/// - 经 js_interpreter 注入为 `java` 全局后的 JS 往返调用。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:js_interpreter/js_interpreter.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/engine/js_sync_java_bridge.dart';

void main() {
  group('buildJsSyncJavaBridge', () {
    late List<String> errors;
    late Map<String, dynamic> java;

    setUp(() {
      errors = <String>[];
      java = buildJsSyncJavaBridge(
        onError: (code, member) => errors.add('$code:$member'),
      );
    });

    test('base64Encode 默认 UTF-8 标准带填充且不换行', () {
      expect(java['base64Encode']('hello'), 'aGVsbG8=');
      expect(java['base64Encode'](''), '');
      expect(java['base64Encode']('中文'), '5Lit5paH');
      // 3 字节整组无填充，且输出不含换行。
      expect(java['base64Encode']('abc'), 'YWJj');
      expect(java['base64Encode']('abcd'), 'YWJjZA==');
      expect(java['base64Encode']('a' * 100).contains('\n'), isFalse);
      expect(errors, isEmpty);
    });

    test('base64Decode 单参接受标准/URL-safe/无填充并跳过非法字符', () {
      expect(java['base64Decode']('aGVsbG8='), 'hello');
      expect(java['base64Decode']('aGVsbG8'), 'hello');
      expect(java['base64Decode']('5Lit5paH'), '中文');
      // URL-safe 字母表：'??>' → 标准 'Pz8+'、'???' → 标准 'Pz8/'。
      expect(java['base64Decode']('Pz8+'), '??>');
      expect(java['base64Decode']('Pz8-'), '??>');
      expect(java['base64Decode']('Pz8/'), '???');
      expect(java['base64Decode']('Pz8_'), '???');
      // URL-safe 无填充。
      expect(java['base64Decode']('Pz4'), '?>');
      // 跳过空白、换行与杂字符。
      expect(java['base64Decode'](' aGVs\nbG8= '), 'hello');
      expect(java['base64Decode']('aGV*sbG8='), 'hello');
      // 空串与纯非法字符返回空字符串。
      expect(java['base64Decode'](''), '');
      expect(java['base64Decode']('***'), '');
      expect(errors, isEmpty);
    });

    test('base64Decode 畸形输入上报 E_JS_EXCEPTION', () {
      expect(java['base64Decode']('A'), isNull);
      expect(java['base64Decode']('AAAAA'), isNull);
      expect(errors, <String>[
        '${RuleDiagnosticCode.jsException}:base64Decode',
        '${RuleDiagnosticCode.jsException}:base64Decode',
      ]);
    });

    test('重载只支持单参 String，其余明确拒绝', () {
      expect(java['base64Encode']('a', 'UTF-8'), isNull);
      expect(java['base64Decode']('YQ==', 'UTF-8'), isNull);
      expect(java['encodeURI']('a', true), isNull);
      expect(errors, <String>[
        '${RuleDiagnosticCode.capabilityUnsupported}:base64Encode',
        '${RuleDiagnosticCode.capabilityUnsupported}:base64Decode',
        '${RuleDiagnosticCode.capabilityUnsupported}:encodeURI',
      ]);
      errors.clear();

      expect(java['base64Encode'](123), isNull);
      expect(java['base64Decode'](null), isNull);
      expect(java['encodeURI'](), isNull);
      expect(errors, <String>[
        '${RuleDiagnosticCode.jsException}:base64Encode',
        '${RuleDiagnosticCode.jsException}:base64Decode',
        '${RuleDiagnosticCode.jsException}:encodeURI',
      ]);
    });

    test('encodeURI 锁定空格 %20、保留 + 与保留字符、Unicode UTF-8 转义', () {
      expect(java['encodeURI']('a b'), 'a%20b');
      expect(java['encodeURI']('a+b'), 'a+b');
      expect(java['encodeURI']('a%20b'), 'a%2520b');
      expect(java['encodeURI'](r';/?:@&=+$,#'), r';/?:@&=+$,#');
      expect(java['encodeURI']("-_.!~*'()"), "-_.!~*'()");
      expect(java['encodeURI']('中文'), '%E4%B8%AD%E6%96%87');
      expect(java['encodeURI']('"<>[]{}'), '%22%3C%3E%5B%5D%7B%7D');
      // 孤立代理码元按 U+FFFD 转义，不抛异常。
      expect(java['encodeURI']('\uD800'), '%EF%BF%BD');
      expect(errors, isEmpty);
    });

    test('输入/输出长度上限原子拒绝并上报 E_RESOURCE_LIMIT', () {
      final limits = <String>[];
      final limited = buildJsSyncJavaBridge(
        onError: (code, member) => limits.add('$code:$member'),
        maxInputLength: 8,
        maxOutputLength: 8,
      );

      // 输入超限：9 个字符。
      expect(limited['base64Encode']('123456789'), isNull);
      expect(limited['base64Decode']('MTIzNDU2Nzg5'), isNull);
      expect(limited['encodeURI']('123456789'), isNull);
      expect(limits, <String>[
        '${RuleDiagnosticCode.resourceLimit}:base64Encode',
        '${RuleDiagnosticCode.resourceLimit}:base64Decode',
        '${RuleDiagnosticCode.resourceLimit}:encodeURI',
      ]);
      limits.clear();

      // 输出超限（编码）：6 字节 → 8 字符 Base64 刚好，7 字节 → 12 字符超限。
      expect(limited['base64Encode']('123456'), 'MTIzNDU2');
      expect(limited['base64Encode']('1234567'), isNull);
      // encodeURI 输出超限：8 个空格 → 24 字符。
      expect(limited['encodeURI']('        '), isNull);
      expect(limits, <String>[
        '${RuleDiagnosticCode.resourceLimit}:base64Encode',
        '${RuleDiagnosticCode.resourceLimit}:encodeURI',
      ]);
      limits.clear();

      // 解码输出超限：输入 12 字符合法（≤64），解码结果 9 字符 > 8。
      final decodeLimited = buildJsSyncJavaBridge(
        onError: (code, member) => limits.add('$code:$member'),
        maxInputLength: 64,
        maxOutputLength: 8,
      );
      expect(decodeLimited['base64Decode']('MTIzNDU2Nzg5'), isNull);
      expect(limits, <String>[
        '${RuleDiagnosticCode.resourceLimit}:base64Decode',
      ]);
    });

    test('onError 只含错误码与成员名，不含参数原文', () {
      java['base64Encode']('秘密参数-1');
      java['base64Decode']('秘密参数-2', 'UTF-8');
      java['encodeURI']('秘密参数-3');
      expect(errors.length, 1);
      expect(errors.every((e) => !e.contains('秘密参数')), isTrue);
      expect(errors.every((e) => !e.contains('UTF-8')), isTrue);
    });

    test('JS 往返：java 全局的 base64Encode/base64Decode/encodeURI 可用', () {
      final interpreter = JSInterpreter();
      interpreter.setGlobal('java', java);

      expect(interpreter.evalToDart('java.base64Encode("hello")'), 'aGVsbG8=');
      expect(interpreter.evalToDart('java.base64Decode("aGVsbG8=")'), 'hello');
      expect(interpreter.evalToDart('java.encodeURI("a b")'), 'a%20b');
      expect(interpreter.evalToDart('java.encodeURI("a+b")'), 'a+b');
      expect(
        interpreter.evalToDart('java.base64Decode(java.base64Encode("中文"))'),
        '中文',
      );
      expect(errors, isEmpty);
    });
  });
}
