import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/source_http_client.dart';
import 'package:legado_cross/core/parser/challenge_detector.dart';

const String _url = 'https://example.test/search?q=abc';

SourceResponse _response({
  int statusCode = 200,
  String body = '',
  Map<String, String> headers = const <String, String>{},
  Uint8List? bodyBytes,
}) => SourceResponse(
  url: _url,
  statusCode: statusCode,
  body: body,
  headers: headers,
  bodyBytes: bodyBytes,
);

/// 把 [prefix] 补齐到恰好 [bytes] 字节（纯 ASCII，字符数与 UTF-8 字节数相同）。
String _paddedBody(String prefix, int bytes) =>
    prefix + 'x' * (bytes - prefix.length);

void main() {
  group('detectChallenge 强信号判定', () {
    test('200 + 挑战标题 Just a moment... 判挑战（signal=title）', () {
      final hit = detectChallenge(
        _response(
          body: '<html><head><title>Just a moment...</title></head></html>',
        ),
      );
      expect(hit.isChallenge, isTrue);
      expect(hit.signal, ChallengeHit.signalTitle);
    });

    test('标题匹配前 trim 并忽略大小写；Attention Required! / 安全验证 同样命中', () {
      for (final title in <String>[
        '\n  JUST A MOMENT...  ',
        'Attention Required!',
        'attention required!',
        '安全验证',
      ]) {
        final hit = detectChallenge(
          _response(body: '<html><head><title>$title</title></head></html>'),
        );
        expect(hit.isChallenge, isTrue, reason: '标题「$title」应判挑战');
        expect(hit.signal, ChallengeHit.signalTitle);
      }
    });

    test('200 + 正文含 __cf_chl_ 判挑战（signal=body_cf_chl）', () {
      final hit = detectChallenge(
        _response(body: '<script>window.__cf_chl_opt={};</script>'),
      );
      expect(hit.isChallenge, isTrue);
      expect(hit.signal, ChallengeHit.signalBodyCfChl);
    });

    test('200 + challenge-platform / cf-browser-verification 判挑战', () {
      final platform = detectChallenge(
        _response(body: '<div class="challenge-platform"></div>'),
      );
      expect(platform.isChallenge, isTrue);
      expect(platform.signal, ChallengeHit.signalBodyChallengePlatform);

      final browser = detectChallenge(
        _response(body: '<div class="cf-browser-verification"></div>'),
      );
      expect(browser.isChallenge, isTrue);
      expect(browser.signal, ChallengeHit.signalBodyCfBrowser);
    });

    test('403 + cf-mitigated 响应头判挑战（头名不区分大小写）', () {
      final hit = detectChallenge(
        _response(
          statusCode: 403,
          headers: const <String, String>{'CF-Mitigated': 'challenge'},
          body: '<html><body>forbidden</body></html>',
        ),
      );
      expect(hit.isChallenge, isTrue);
      expect(hit.signal, ChallengeHit.signalHeaderCfMitigated);
    });

    test('503 + cf-chl-out 响应头判挑战', () {
      final hit = detectChallenge(
        _response(
          statusCode: 503,
          headers: const <String, String>{'cf-chl-out': 'x'},
          body: '<html><body>service unavailable</body></html>',
        ),
      );
      expect(hit.isChallenge, isTrue);
      expect(hit.signal, ChallengeHit.signalHeaderCfChlOut);
    });
  });

  group('detectChallenge 中文弱词与状态码', () {
    test('200 正文只含中文弱词（安全验证/人机验证/滑动验证/点击验证）永不判挑战', () {
      for (final word in <String>['安全验证', '人机验证', '滑动验证', '点击验证']) {
        final hit = detectChallenge(
          _response(body: '<html><body>请完成$word后继续</body></html>'),
        );
        expect(hit.isChallenge, isFalse, reason: '200 + 弱词「$word」不应判挑战');
        expect(hit.signal, isEmpty);
      }
    });

    test('200 正文含「403 / 验证」等旧断言语义不判挑战', () {
      // 对应 test/core/parser/source_parser_risk_control_test.dart:101-114：
      // 200 正文含「403 Forbidden 请完成验证 请求过于频繁」仍是正常响应。
      final hit = detectChallenge(
        _response(
          body: '<div class="result"><h3>403 Forbidden 请完成验证 请求过于频繁</h3></div>',
        ),
      );
      expect(hit.isChallenge, isFalse);
    });

    test('403 + 中文弱词（无强信号）判挑战（signal=weak_cn）', () {
      final hit = detectChallenge(
        _response(statusCode: 403, body: '<html><body>请完成人机验证</body></html>'),
      );
      expect(hit.isChallenge, isTrue);
      expect(hit.signal, ChallengeHit.signalWeakCn);
    });

    test('429 / 503 无强信号且无弱词不判挑战', () {
      for (final status in <int>[429, 503]) {
        final hit = detectChallenge(
          _response(
            statusCode: status,
            body: '<html><body>status $status</body></html>',
          ),
        );
        expect(hit.isChallenge, isFalse, reason: 'HTTP $status 无信号不判挑战');
      }
    });

    test('403 无信号不判挑战', () {
      final hit = detectChallenge(
        _response(statusCode: 403, body: '<html><body>forbidden</body></html>'),
      );
      expect(hit.isChallenge, isFalse);
      expect(hit.signal, isEmpty);
    });

    test('状态码白名单之外（404 / 500 / 302）即使带强信号也不判挑战', () {
      for (final status in <int>[404, 500, 302]) {
        final hit = detectChallenge(
          _response(
            statusCode: status,
            headers: const <String, String>{'cf-mitigated': 'challenge'},
            body:
                '<title>Just a moment...</title>'
                '<script>window.__cf_chl_opt={}</script>',
          ),
        );
        expect(hit.isChallenge, isFalse, reason: 'HTTP $status 不在状态码白名单');
      }
    });

    test('判定不读取 setCookieHeaders', () {
      final hit = detectChallenge(
        SourceResponse(
          url: _url,
          statusCode: 403,
          body: '<html><body>forbidden</body></html>',
          setCookieHeaders: const <String>['cf_clearance=abc; Path=/'],
        ),
      );
      expect(hit.isChallenge, isFalse);
    });
  });

  group('detectChallenge 体积与边界', () {
    test('超过 32 KiB 即使带强信号也不判挑战', () {
      final body = _paddedBody('__cf_chl_', 32 * 1024 + 1);
      expect(body.length, 32 * 1024 + 1);
      final hit = detectChallenge(_response(body: body));
      expect(hit.isChallenge, isFalse);
    });

    test('恰好 32 KiB 仍可判挑战；bodyBytes 长度优先于 body 字符长度', () {
      final exact = _paddedBody('__cf_chl_', 32 * 1024);
      final hit = detectChallenge(_response(body: exact));
      expect(hit.isChallenge, isTrue);
      expect(hit.signal, ChallengeHit.signalBodyCfChl);

      final over = detectChallenge(
        _response(
          body: '<title>Just a moment...</title>',
          bodyBytes: Uint8List(32 * 1024 + 1),
        ),
      );
      expect(over.isChallenge, isFalse, reason: 'bodyBytes 超过 32 KiB 不判挑战');
    });
  });

  group('detectChallenge 信号与隐私', () {
    test('signal 只取固定枚举值，未命中时为空串', () {
      final hits = <ChallengeHit>[
        detectChallenge(_response(body: '<title>Just a moment...</title>')),
        detectChallenge(_response(body: '__cf_chl_')),
        detectChallenge(_response(body: 'challenge-platform')),
        detectChallenge(_response(body: 'cf-browser-verification')),
        detectChallenge(
          _response(
            statusCode: 403,
            headers: const <String, String>{'cf-mitigated': 'challenge'},
          ),
        ),
        detectChallenge(
          _response(
            statusCode: 503,
            headers: const <String, String>{'cf-chl-out': 'x'},
          ),
        ),
        detectChallenge(_response(statusCode: 403, body: '人机验证')),
        detectChallenge(_response(body: '人机验证')),
      ];
      for (final hit in hits) {
        if (hit.isChallenge) {
          expect(ChallengeHit.knownSignals, contains(hit.signal));
        } else {
          expect(hit.signal, isEmpty);
        }
      }
      expect(
        hits.where((hit) => hit.isChallenge).map((hit) => hit.signal).toSet(),
        containsAll(<String>[
          ChallengeHit.signalTitle,
          ChallengeHit.signalBodyCfChl,
          ChallengeHit.signalBodyChallengePlatform,
          ChallengeHit.signalBodyCfBrowser,
          ChallengeHit.signalHeaderCfMitigated,
          ChallengeHit.signalHeaderCfChlOut,
          ChallengeHit.signalWeakCn,
        ]),
      );
    });

    test('命中结果不携带正文、标题原文与响应头取值', () {
      const secretBody = 'SECRET_BODY_MARKER';
      const secretHeader = 'SECRET_HEADER_MARKER';
      final hit = detectChallenge(
        _response(
          statusCode: 403,
          headers: const <String, String>{'cf-mitigated': secretHeader},
          body: '<title>Just a moment...</title><body>$secretBody</body>',
        ),
      );
      expect(hit.isChallenge, isTrue);
      expect(hit.signal, ChallengeHit.signalHeaderCfMitigated);
      expect(hit.toString(), contains(ChallengeHit.signalHeaderCfMitigated));
      expect(hit.toString(), isNot(contains(secretBody)));
      expect(hit.toString(), isNot(contains(secretHeader)));
      expect(hit.toString(), isNot(contains('Just a moment')));
      expect(ChallengeHit.knownSignals, isNot(contains(secretBody)));
      expect(ChallengeHit.knownSignals, isNot(contains(secretHeader)));
      expect(ChallengeHit.knownSignals, isNot(contains('Just a moment...')));
    });

    test('标题精确匹配：带后缀的 Cloudflare 标题与超长标题不命中', () {
      final suffixed = detectChallenge(
        _response(body: '<title>Attention Required! | Cloudflare</title>'),
      );
      expect(suffixed.isChallenge, isFalse);

      final longTitle = '<title>Just a moment...${'a' * 600}</title>';
      final tooLong = detectChallenge(_response(body: longTitle));
      expect(tooLong.isChallenge, isFalse);
    });

    test('非挑战时 toString 不泄露正文', () {
      const secretBody = 'SECRET_BODY_MARKER';
      final hit = detectChallenge(
        _response(statusCode: 200, body: '<body>$secretBody</body>'),
      );
      expect(hit.isChallenge, isFalse);
      expect(hit.toString(), 'ChallengeHit.none');
      expect(hit.toString(), isNot(contains(secretBody)));
    });
  });
}
