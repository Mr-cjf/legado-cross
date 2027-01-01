/// JS 宿主 `java.base64Encode` / `java.base64Decode` / `java.encodeURI`
/// 同步桥（[buildJsSyncJavaBridge]）测试。
///
/// 覆盖：
/// - 默认 Base64：UTF-8 字节、标准字母表、带 `=` 填充、不换行；
/// - 单参解码：接受 URL-safe（`-`/`_`）、无填充/多填充、跳过非法字符（空白/
///   换行/杂字符）；畸形长度（有效字符数 mod 4 == 1）上报 `E_JS_EXCEPTION`；
/// - `hexDecodeToString`：十六进制 → UTF-8 文本，忽略空白/非十六进制字符与
///   可选 `0x` 前缀，奇数个有效十六进制字符上报 `E_JS_EXCEPTION`；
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

    test('hexDecodeToString 解码十六进制文本为 UTF-8 字符串', () {
      expect(java['hexDecodeToString']('68656c6c6f'), 'hello');
      expect(java['hexDecodeToString']('48656C6C6F'), 'Hello');
      expect(java['hexDecodeToString']('e4b8ade69687'), '中文');
      // 可选 0x 前缀、空白与非十六进制字符被忽略。
      expect(java['hexDecodeToString']('0x68656c6c6f'), 'hello');
      expect(java['hexDecodeToString'](' 68 65\n6c 6c 6f '), 'hello');
      expect(java['hexDecodeToString']('zz'), '');
      expect(java['hexDecodeToString'](''), '');
      // 非法 UTF-8 字节按 U+FFFD 替换，不抛异常。
      expect(java['hexDecodeToString']('ff'), '\uFFFD');
      expect(errors, isEmpty);

      // 有效十六进制字符数为奇数视为畸形。
      expect(java['hexDecodeToString']('686'), isNull);
      expect(errors, <String>[
        '${RuleDiagnosticCode.jsException}:hexDecodeToString',
      ]);
    });

    test('hexDecodeToString 拒绝非 String 实参与多余实参并受长度上限约束', () {
      expect(java['hexDecodeToString'](null), isNull);
      expect(java['hexDecodeToString'](), isNull);
      expect(java['hexDecodeToString']('6865', 'extra'), isNull);
      expect(errors, <String>[
        '${RuleDiagnosticCode.jsException}:hexDecodeToString',
        '${RuleDiagnosticCode.jsException}:hexDecodeToString',
        '${RuleDiagnosticCode.capabilityUnsupported}:hexDecodeToString',
      ]);
      errors.clear();

      final limits = <String>[];
      final limited = buildJsSyncJavaBridge(
        onError: (code, member) => limits.add('$code:$member'),
        maxInputLength: 8,
        maxOutputLength: 4,
      );
      // 输入超限：10 字符 > 8。
      expect(limited['hexDecodeToString']('68656c6c6f'), isNull);
      // 输入 8 字符合法，解码结果 4 字符刚好。
      expect(limited['hexDecodeToString']('68656c6c'), 'hell');
      expect(limits, <String>[
        '${RuleDiagnosticCode.resourceLimit}:hexDecodeToString',
      ]);
      limits.clear();

      // 输出超限：输入 12 字符合法（≤64），解码结果 6 字符 > 4。
      final outputLimited = buildJsSyncJavaBridge(
        onError: (code, member) => limits.add('$code:$member'),
        maxInputLength: 64,
        maxOutputLength: 4,
      );
      expect(outputLimited['hexDecodeToString']('68656c6c6f6f'), isNull);
      expect(limits, <String>[
        '${RuleDiagnosticCode.resourceLimit}:hexDecodeToString',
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

    test('digestHex 支持常见摘要算法并返回小写十六进制', () {
      expect(
        java['digestHex']('md5', 'abc'),
        '900150983cd24fb0d6963f7d28e17f72',
      );
      expect(
        java['digestHex'](' SHA-1 ', 'abc'),
        'a9993e364706816aba3e25717850c26c9cd0d89d',
      );
      expect(
        java['digestHex']('sha256', 'abc'),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      );
      expect(
        java['digestHex']('SHA_512', 'abc'),
        'ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a'
        '2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f',
      );
      // 中文输入按 UTF-8 字节计算。
      expect(
        java['digestHex']('md5', '中文'),
        'a7bac2239fcdcb3a067903d8077c4a07',
      );
      expect(errors, isEmpty);

      // 未知算法 / 多余实参 → 能力不支持；缺参 / 非 String → JS 异常。
      expect(java['digestHex']('crc32', 'abc'), isNull);
      expect(java['digestHex']('md5', 'abc', 'extra'), isNull);
      expect(java['digestHex']('md5'), isNull);
      expect(java['digestHex'](1, 'abc'), isNull);
      expect(errors, <String>[
        '${RuleDiagnosticCode.capabilityUnsupported}:digestHex',
        '${RuleDiagnosticCode.capabilityUnsupported}:digestHex',
        '${RuleDiagnosticCode.jsException}:digestHex',
        '${RuleDiagnosticCode.jsException}:digestHex',
      ]);
    });

    test('randomUUID 返回小写 UUID v4 并拒绝实参', () {
      final uuidPattern = RegExp(
        r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
      );
      final first = java['randomUUID']() as String;
      final second = java['randomUUID']() as String;
      expect(uuidPattern.hasMatch(first), isTrue, reason: first);
      expect(uuidPattern.hasMatch(second), isTrue, reason: second);
      expect(first, isNot(second));
      expect(errors, isEmpty);

      expect(java['randomUUID'](1), isNull);
      expect(errors, <String>[
        '${RuleDiagnosticCode.capabilityUnsupported}:randomUUID',
      ]);
      errors.clear();

      final limited = buildJsSyncJavaBridge(
        onError: (code, member) => errors.add('$code:$member'),
        maxOutputLength: 35,
      );
      expect(limited['randomUUID'](), isNull);
      expect(errors, <String>[
        '${RuleDiagnosticCode.resourceLimit}:randomUUID',
      ]);
    });

    test('aesBase64DecodeToString 支持 ECB/CBC 与 PKCS7/NoPadding', () {
      const key = '0123456789abcdef';
      const iv = 'fedcba9876543210';
      const key256 = '0123456789abcdef0123456789abcdef';
      // 各向量由 openssl enc 生成：明文 hello world / 中文测试 / 固定块。
      expect(
        java['aesBase64DecodeToString'](
          'gWm+1O9JqIdFWcWyANqt5w==',
          key,
        ),
        'hello world',
      );
      expect(
        java['aesBase64DecodeToString'](
          'EjCqBOVHpEbXXDjOe20Q1g==',
          key,
          'AES/CBC/PKCS5Padding',
          iv,
        ),
        'hello world',
      );
      // 第三参不含 `/` 时按 IV 处理（等价 CBC + PKCS7）。
      expect(
        java['aesBase64DecodeToString'](
          'EjCqBOVHpEbXXDjOe20Q1g==',
          key,
          iv,
        ),
        'hello world',
      );
      // AES-256-CBC，UTF-8 中文。
      expect(
        java['aesBase64DecodeToString']('epy6QSuyWIF4t0pKI/WuSg==', key256, iv),
        '中文测试',
      );
      // NoPadding 原样输出明文块。
      expect(
        java['aesBase64DecodeToString'](
          'cnJ+iB7c/QEApxhoeQm1ZQ==',
          key,
          'AES/ECB/NoPadding',
        ),
        '0123456789abcdef',
      );
      expect(
        java['aesBase64DecodeToString'](
          'GcFDIPTwdA5hZNV6BZui8w==',
          key,
          'AES/CBC/NoPadding',
          iv,
        ),
        'hello world12345',
      );
      expect(errors, isEmpty);
    });

    test('aesBase64DecodeToString 非法输入与不支持变换被拒绝', () {
      const key = '0123456789abcdef';
      const iv = 'fedcba9876543210';
      // 密文非 16 字节整块。
      expect(
        java['aesBase64DecodeToString']('YWJj', key),
        isNull,
      );
      // Base64 畸形。
      expect(java['aesBase64DecodeToString']('A', key), isNull);
      // key 长度不是 16/24/32 字节。
      expect(
        java['aesBase64DecodeToString']('gWm+1O9JqIdFWcWyANqt5w==', 'short'),
        isNull,
      );
      // CBC 缺 IV。
      expect(
        java['aesBase64DecodeToString'](
          'EjCqBOVHpEbXXDjOe20Q1g==',
          key,
          'AES/CBC/PKCS5Padding',
        ),
        isNull,
      );
      // IV 非 16 字节。
      expect(
        java['aesBase64DecodeToString'](
          'EjCqBOVHpEbXXDjOe20Q1g==',
          key,
          'AES/CBC/PKCS5Padding',
          'badiv',
        ),
        isNull,
      );
      // ECB 不接受 IV。
      expect(
        java['aesBase64DecodeToString'](
          'gWm+1O9JqIdFWcWyANqt5w==',
          key,
          'AES/ECB/PKCS5Padding',
          iv,
        ),
        isNull,
      );
      // PKCS#7 填充非法（NoPadding 密文按 PKCS7 解）。
      expect(
        java['aesBase64DecodeToString']('cnJ+iB7c/QEApxhoeQm1ZQ==', key),
        isNull,
      );
      // 不支持的变换与多余实参 → 能力不支持。
      expect(
        java['aesBase64DecodeToString'](
          'gWm+1O9JqIdFWcWyANqt5w==',
          key,
          'AES/GCM/PKCS5Padding',
        ),
        isNull,
      );
      expect(
        java['aesBase64DecodeToString'](
          'gWm+1O9JqIdFWcWyANqt5w==',
          key,
          'AES/CBC/PKCS5Padding',
          iv,
          'extra',
        ),
        isNull,
      );
      expect(errors, <String>[
        '${RuleDiagnosticCode.jsException}:aesBase64DecodeToString',
        '${RuleDiagnosticCode.jsException}:aesBase64DecodeToString',
        '${RuleDiagnosticCode.jsException}:aesBase64DecodeToString',
        '${RuleDiagnosticCode.jsException}:aesBase64DecodeToString',
        '${RuleDiagnosticCode.jsException}:aesBase64DecodeToString',
        '${RuleDiagnosticCode.jsException}:aesBase64DecodeToString',
        '${RuleDiagnosticCode.jsException}:aesBase64DecodeToString',
        '${RuleDiagnosticCode.capabilityUnsupported}:aesBase64DecodeToString',
        '${RuleDiagnosticCode.capabilityUnsupported}:aesBase64DecodeToString',
      ]);
    });

    test('JS 往返：digestHex/randomUUID/aesBase64DecodeToString 可用', () {
      final interpreter = JSInterpreter();
      interpreter.setGlobal('java', java);

      expect(
        interpreter.evalToDart('java.digestHex("md5", "abc")'),
        '900150983cd24fb0d6963f7d28e17f72',
      );
      expect(
        interpreter.evalToDart('java.hexDecodeToString("68656c6c6f")'),
        'hello',
      );
      expect(
        interpreter.evalToDart(
          'java.aesBase64DecodeToString("gWm+1O9JqIdFWcWyANqt5w==", '
          '"0123456789abcdef")',
        ),
        'hello world',
      );
      final uuid = interpreter.evalToDart('java.randomUUID()') as String;
      expect(
        RegExp(
          r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
        ).hasMatch(uuid),
        isTrue,
        reason: uuid,
      );
      expect(errors, isEmpty);
    });

    test('t2s/s2t 基于 OpenCC 数据转换繁简', () {
      expect(java['t2s']('繁體字'), '繁体字');
      expect(java['t2s']('漢字'), '汉字');
      expect(java['t2s']('一目瞭然'), '一目了然');
      expect(java['s2t']('汉字'), '漢字');
      expect(java['s2t']('一分钟'), '一分鐘');
      // 非 String 实参按 toString() 转换（贴近 Rhino 对 Java String 的宽松转换）。
      expect(java['t2s'](123), '123');
      expect(java['t2s'](true), 'true');
      // 多余实参 → E_CAPABILITY_UNSUPPORTED；null 与缺参 → E_JS_EXCEPTION。
      expect(java['t2s']('a', 'b'), isNull);
      expect(java['s2t']('a', 'b'), isNull);
      expect(java['t2s'](null), isNull);
      expect(java['s2t'](), isNull);
      expect(errors, <String>[
        '${RuleDiagnosticCode.capabilityUnsupported}:t2s',
        '${RuleDiagnosticCode.capabilityUnsupported}:s2t',
        '${RuleDiagnosticCode.jsException}:t2s',
        '${RuleDiagnosticCode.jsException}:s2t',
      ]);
    });

    test('t2s/s2t 受输入/输出长度上限约束', () {
      final limits = <String>[];
      final limited = buildJsSyncJavaBridge(
        onError: (code, member) => limits.add('$code:$member'),
        maxInputLength: 8,
        maxOutputLength: 4,
      );
      // 输入超限：10 字符。
      expect(limited['t2s']('1234567890'), isNull);
      expect(limited['s2t']('1234567890'), isNull);
      // 输出超限：输入 8 字符合法，转换结果 8 字符 > 4。
      expect(limited['t2s']('12345678'), isNull);
      expect(limited['s2t']('12345678'), isNull);
      expect(limits, <String>[
        '${RuleDiagnosticCode.resourceLimit}:t2s',
        '${RuleDiagnosticCode.resourceLimit}:s2t',
        '${RuleDiagnosticCode.resourceLimit}:t2s',
        '${RuleDiagnosticCode.resourceLimit}:s2t',
      ]);
    });

    test('JS 往返：java.t2s / java.s2t 可用且不再报未知成员', () {
      final interpreter = JSInterpreter();
      interpreter.setGlobal('java', java);

      expect(interpreter.evalToDart('java.t2s("繁體字")'), '繁体字');
      expect(interpreter.evalToDart('java.t2s("一目瞭然")'), '一目了然');
      expect(interpreter.evalToDart('java.s2t("汉字")'), '漢字');
      expect(errors, isEmpty);
    });
  });
}
