import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/debug_ws/debug_ws.dart';

void main() {
  group('buildWsTokenProtocol', () {
    test('令牌按 UTF-8 base64url 无填充编码', () {
      expect(buildWsTokenProtocol('test-token'), 'legado.token.dGVzdC10b2tlbg');
      expect(buildWsTokenProtocol('ab'), 'legado.token.YWI');
      expect(buildWsTokenProtocol('中文'), 'legado.token.5Lit5paH');
    });

    test('去除令牌首尾空白；空白或 null 返回 null', () {
      expect(buildWsTokenProtocol('  test-token  '), 'legado.token.dGVzdC10b2tlbg');
      expect(buildWsTokenProtocol(''), isNull);
      expect(buildWsTokenProtocol('   '), isNull);
      expect(buildWsTokenProtocol(null), isNull);
    });
  });

  group('hasValidWsProtocol', () {
    test('令牌保护开启：必须恰好 legado + legado.token.<令牌>', () {
      const valid = 'legado, legado.token.dGVzdC10b2tlbg';
      expect(hasValidWsProtocol(valid, accessToken: wsTestToken), isTrue);
      expect(
        hasValidWsProtocol('legado,legado.token.dGVzdC10b2tlbg', accessToken: wsTestToken),
        isTrue,
      );
      expect(hasValidWsProtocol(valid, accessToken: 'other'), isFalse);
      expect(hasValidWsProtocol('legado', accessToken: wsTestToken), isFalse);
      expect(
        hasValidWsProtocol(
          'legado.token.dGVzdC10b2tlbg, legado',
          accessToken: wsTestToken,
        ),
        isFalse,
      );
      expect(
        hasValidWsProtocol('$valid, extra', accessToken: wsTestToken),
        isFalse,
      );
      expect(hasValidWsProtocol(null, accessToken: wsTestToken), isFalse);
      expect(hasValidWsProtocol('', accessToken: wsTestToken), isFalse);
    });

    test('令牌保护开启但未配置令牌：一律拒绝', () {
      expect(
        hasValidWsProtocol(
          'legado, legado.token.dGVzdC10b2tlbg',
          accessToken: null,
        ),
        isFalse,
      );
      expect(
        hasValidWsProtocol('legado, legado.token.', accessToken: '   '),
        isFalse,
      );
    });

    test('令牌保护关闭：第一项为 legado 即可', () {
      expect(
        hasValidWsProtocol('legado', accessToken: null, tokenRequired: false),
        isTrue,
      );
      expect(
        hasValidWsProtocol(
          'legado, legado.token.dGVzdC10b2tlbg',
          accessToken: wsTestToken,
          tokenRequired: false,
        ),
        isTrue,
      );
      expect(
        hasValidWsProtocol('legado.token.dGVzdC10b2tlbg', tokenRequired: false),
        isFalse,
      );
      expect(hasValidWsProtocol(null, tokenRequired: false), isFalse);
    });
  });

  group('parseWsMessageObject', () {
    test('合法 JSON 对象解析为 {key, tag} 映射', () {
      final result = parseWsMessageObject('{"key":"abc","tag":"https://e.test"}');
      expect(result, <String, String?>{
        'key': 'abc',
        'tag': 'https://e.test',
      });
      final nullValue = parseWsMessageObject('{"key":"abc","tag":null}');
      expect(nullValue, <String, String?>{'key': 'abc', 'tag': null});
      final onlyKey = parseWsMessageObject('{"key":"abc"}');
      expect(onlyKey, <String, String?>{'key': 'abc', 'tag': null});
    });

    test('tag 去除首尾空白；空白 tag 视为 null', () {
      expect(
        parseWsMessageObject('{"key":"abc","tag":"  https://e.test  "}'),
        <String, String?>{'key': 'abc', 'tag': 'https://e.test'},
      );
      expect(
        parseWsMessageObject('{"key":"abc","tag":"   "}'),
        <String, String?>{'key': 'abc', 'tag': null},
      );
    });

    test('额外字段任意 JSON 类型一律忽略', () {
      final result = parseWsMessageObject(
        '{"key":"abc","tag":"https://e.test","n":123,"arr":[1,2],'
        '"obj":{"a":1},"b":true,"nil":null}',
      );

      expect(result, <String, String?>{
        'key': 'abc',
        'tag': 'https://e.test',
      });
      expect(
        parseWsMessageObject('{"key":"abc","extra":123,"nested":{"x":[1]}}'),
        <String, String?>{'key': 'abc', 'tag': null},
      );
    });

    test('非法 JSON / 非对象 / key 或 tag 类型错误返回 null', () {
      expect(parseWsMessageObject('not-json'), isNull);
      expect(parseWsMessageObject(''), isNull);
      expect(parseWsMessageObject('["abc"]'), isNull);
      expect(parseWsMessageObject('"abc"'), isNull);
      expect(parseWsMessageObject('{"key":123}'), isNull);
      expect(parseWsMessageObject('{"key":{"nested":1}}'), isNull);
      expect(parseWsMessageObject('{"key":"abc","tag":123}'), isNull);
      expect(parseWsMessageObject('{"key":"abc","tag":{"a":1}}'), isNull);
    });
  });

  test('isBlank 判定', () {
    expect(isBlank(null), isTrue);
    expect(isBlank(''), isTrue);
    expect(isBlank('   '), isTrue);
    expect(isBlank(' a '), isFalse);
  });

  test('路由集合', () {
    expect(WsRoutes.all, <String>{
      '/bookSourceDebug',
      '/rssSourceDebug',
      '/searchBook',
    });
  });
}

/// 测试令牌常量（与 debug_ws_test_support.dart 保持一致）。
const String wsTestToken = 'test-token';
