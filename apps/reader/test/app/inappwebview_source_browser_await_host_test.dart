/// 统一 Dart 书源人机验证宿主（`flutter_inappwebview`）纯逻辑测试。
///
/// 只覆盖不依赖真实 WebView 的可测逻辑：
/// - 自动检测脚本常量、挑战标题与检测结果解析（挑战态 / 挑战消失 / 无法判定）；
/// - `cf_clearance` 快照值比对（B1）与预置 Cookie 过滤；
/// - 自动过门判定纯函数（B2：必须先见过挑战态，非 CF 中文挑战页只允许手动完成）；
/// - Cookie 头拆条、Cookie 头拼接过滤与 `cf_clearance` 判定；
/// - UA / 预置 Cookie / 标题 / 超时规范化；
/// - 结束原因到契约错误码的映射、平台支持判定；
/// - 宿主的 `supportsBrowserAwait` 与 `openBrowserAwait` 前置校验（不弹窗）。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/app/inappwebview_source_browser_await_host.dart';
import 'package:legado_cross/core/contracts/source_web_view.dart';
import 'package:legado_cross/core/engine/dart_io_source_http_client.dart';
import 'package:legado_cross/core/platform/platform_capabilities.dart';
import 'package:material_ui/material_ui.dart';

/// 断言 [action] 抛出 [SourceWebViewException] 且错误码为 [code]。
void _expectErrorCode(void Function() action, String code) {
  try {
    action();
    fail('期望抛出 SourceWebViewException($code)');
  } on SourceWebViewException catch (error) {
    expect(error.code, code);
  }
}

/// 把字符串逐码点转成 JS 的 `\uXXXX` 转义形态，用于与检测脚本里的中文挑战词
/// 字面量对照。
String _jsUnicodeEscaped(String text) {
  final buffer = StringBuffer();
  for (final code in text.runes) {
    buffer.write('\\u${code.toRadixString(16).padLeft(4, '0')}');
  }
  return buffer.toString();
}

void main() {
  group('自动检测脚本常量', () {
    test('覆盖挑战标题与挑战 DOM 元素，并返回字符串判定值', () {
      const script = kInAppWebViewAutoDetectScript;
      expect(script, contains("'just a moment...'"));
      expect(script, contains("'attention required!'"));
      // 中文「安全验证」以 JS unicode 转义写入，避免源文件编码歧义。
      expect(script, contains(r'\u5b89\u5168\u9a8c\u8bc1'));
      for (final selector in <String>[
        '#challenge-running',
        '#challenge-form',
        '.cf-browser-verification',
        '#challenge-stage',
        '#cf-please-wait',
      ]) {
        expect(script, contains(selector), reason: '缺少挑战选择器 $selector');
      }
      expect(script, contains("return '1';"));
      expect(script, contains("return '0';"));
      // 观察到挑战态单独返回 '2'，供「必须先见过挑战态」守卫使用。
      expect(script, contains("return '2';"));
      // 中文自建挑战标题词与 [kInAppWebViewChallengeTitleKeywords] 保持一致
      // （以 unicode 转义写入，避免源文件编码歧义）。
      for (final keyword in kInAppWebViewChallengeTitleKeywords) {
        expect(
          script,
          contains(_jsUnicodeEscaped(keyword)),
          reason: '自动化检测脚本缺少中文挑战词 $keyword',
        );
      }
      // 必须要求页面有可见正文，避免 about:blank 被误判为已过门。
      expect(script, contains('document.body.innerText'));
    });

    test('检测周期与过门 Cookie 名固定', () {
      expect(kInAppWebViewAwaitDetectInterval, const Duration(milliseconds: 800));
      expect(kInAppWebViewAwaitClearanceCookie, 'cf_clearance');
    });
  });

  group('isInAppWebViewChallengeTitle', () {
    test('挑战标题命中（大小写不敏感、允许首尾空白）', () {
      expect(isInAppWebViewChallengeTitle('Just a moment...'), isTrue);
      expect(isInAppWebViewChallengeTitle('  just a moment...  '), isTrue);
      expect(isInAppWebViewChallengeTitle('Attention Required!'), isTrue);
      expect(isInAppWebViewChallengeTitle('ATTENTION REQUIRED!'), isTrue);
      expect(isInAppWebViewChallengeTitle('安全验证'), isTrue);
      expect(isInAppWebViewChallengeTitle('  安全验证 '), isTrue);
    });

    test('普通标题与空标题不算挑战标题', () {
      expect(isInAppWebViewChallengeTitle(''), isFalse);
      expect(isInAppWebViewChallengeTitle('我的首页'), isFalse);
      expect(isInAppWebViewChallengeTitle('Just a moment'), isFalse);
      expect(isInAppWebViewChallengeTitle('安全验证页'), isFalse);
    });
  });

  group('isInAppWebViewChallengePageTitle', () {
    test('CF 挑战标题与中文自建挑战标题都算挑战页标题', () {
      expect(isInAppWebViewChallengePageTitle('Just a moment...'), isTrue);
      expect(isInAppWebViewChallengePageTitle('Attention Required!'), isTrue);
      expect(isInAppWebViewChallengePageTitle('安全验证'), isTrue);
      for (final word in <String>['人机验证', '滑动验证', '点击验证']) {
        expect(isInAppWebViewChallengePageTitle(word), isTrue, reason: word);
        expect(
          isInAppWebViewChallengePageTitle('请完成$word'),
          isTrue,
          reason: '包含匹配 $word',
        );
      }
    });

    test('普通标题与空标题不算挑战页标题', () {
      expect(isInAppWebViewChallengePageTitle(''), isFalse);
      expect(isInAppWebViewChallengePageTitle('   '), isFalse);
      expect(isInAppWebViewChallengePageTitle('我的首页'), isFalse);
    });
  });

  group('parseAwaitObservation', () {
    test("'1' / 1 / true 为挑战已消失", () {
      for (final result in <Object?>[
        '1',
        ' 1 ',
        '"1"',
        'true',
        'TRUE',
        1,
        true,
      ]) {
        expect(
          parseAwaitObservation(result),
          InAppWebViewChallengeObservation.passed,
          reason: '返回值 $result',
        );
      }
    });

    test("'2' / 2 / 'challenge' 为观察到挑战态", () {
      for (final result in <Object?>[
        '2',
        ' 2 ',
        '"2"',
        'challenge',
        'CHALLENGE',
        2,
      ]) {
        expect(
          parseAwaitObservation(result),
          InAppWebViewChallengeObservation.challenge,
          reason: '返回值 $result',
        );
      }
    });

    test('其它返回值一律按无法判定处理', () {
      for (final result in <Object?>['0', 0, false, null, '', 'done']) {
        expect(
          parseAwaitObservation(result),
          InAppWebViewChallengeObservation.unknown,
          reason: '返回值 $result',
        );
      }
    });
  });

  group('isInAppWebViewAwaitPassed', () {
    test('字符串 / 数字 / 布尔形态的「1」都算已过门', () {
      expect(isInAppWebViewAwaitPassed('1'), isTrue);
      expect(isInAppWebViewAwaitPassed(' 1 '), isTrue);
      expect(isInAppWebViewAwaitPassed('"1"'), isTrue);
      expect(isInAppWebViewAwaitPassed('true'), isTrue);
      expect(isInAppWebViewAwaitPassed('TRUE'), isTrue);
      expect(isInAppWebViewAwaitPassed(1), isTrue);
      expect(isInAppWebViewAwaitPassed(true), isTrue);
    });

    test('其它返回值一律视为未过门', () {
      expect(isInAppWebViewAwaitPassed('0'), isFalse);
      expect(isInAppWebViewAwaitPassed(0), isFalse);
      expect(isInAppWebViewAwaitPassed(false), isFalse);
      expect(isInAppWebViewAwaitPassed(null), isFalse);
      expect(isInAppWebViewAwaitPassed(''), isFalse);
      expect(isInAppWebViewAwaitPassed('done'), isFalse);
      expect(isInAppWebViewAwaitPassed(<String, Object?>{'passed': true}), isFalse);
    });
  });

  group('parseAwaitCookieHeader', () {
    test('拆条并去空白，保留值里的等号', () {
      final pairs = parseAwaitCookieHeader(' a=b ;  c=d==e ');
      expect(pairs, <AwaitCookiePair>[
        (name: 'a', value: 'b'),
        (name: 'c', value: 'd==e'),
      ]);
    });

    test('畸形片段跳过', () {
      final pairs = parseAwaitCookieHeader('a=;=b;noequals; ;x=y');
      expect(pairs, <AwaitCookiePair>[(name: 'x', value: 'y')]);
    });

    test('非法 Cookie 名跳过（含空白、分号与逗号）', () {
      expect(
        parseAwaitCookieHeader('a b=c; bad;n,m=e; p=q=r; ok=1'),
        <AwaitCookiePair>[
          (name: 'p', value: 'q=r'),
          (name: 'ok', value: '1'),
        ],
      );
    });

    test('null、空串与空白串返回空列表', () {
      expect(parseAwaitCookieHeader(null), isEmpty);
      expect(parseAwaitCookieHeader(''), isEmpty);
      expect(parseAwaitCookieHeader('   '), isEmpty);
    });
  });

  group('buildAwaitCookieHeader', () {
    test('拼成 name=value; ... 形态', () {
      expect(
        buildAwaitCookieHeader(<AwaitCookiePair>[
          (name: 'a', value: 'b'),
          (name: 'cf_clearance', value: 'token=='),
        ]),
        'a=b; cf_clearance=token==',
      );
    });

    test('过滤空名、空值与含分号的值', () {
      final header = buildAwaitCookieHeader(<AwaitCookiePair>[
        (name: '', value: 'x'),
        (name: 'a', value: ''),
        (name: 'b', value: null),
        (name: 'c', value: 'd;e'),
        (name: 'f', value: 'g'),
      ]);
      expect(header, 'f=g');
    });

    test('名含空白 / 分号 / 逗号 / 等号时跳过', () {
      final header = buildAwaitCookieHeader(<AwaitCookiePair>[
        (name: 'a b', value: '1'),
        (name: 'a;b', value: '1'),
        (name: 'a,b', value: '1'),
        (name: 'a=b', value: '1'),
        (name: 'ok', value: '1'),
      ]);
      expect(header, 'ok=1');
    });

    test('没有可用条目时返回 null（不返回空串）', () {
      expect(buildAwaitCookieHeader(const <AwaitCookiePair>[]), isNull);
      expect(
        buildAwaitCookieHeader(<AwaitCookiePair>[(name: 'a', value: '')]),
        isNull,
      );
    });
  });

  group('containsAwaitClearanceCookie', () {
    test('出现非空 cf_clearance 时为真（名字大小写不敏感）', () {
      expect(
        containsAwaitClearanceCookie(<AwaitCookiePair>[
          (name: 'a', value: '1'),
          (name: 'CF_Clearance', value: 'tok'),
        ]),
        isTrue,
      );
    });

    test('缺失或值为空时为假', () {
      expect(
        containsAwaitClearanceCookie(<AwaitCookiePair>[
          (name: 'a', value: '1'),
        ]),
        isFalse,
      );
      expect(
        containsAwaitClearanceCookie(<AwaitCookiePair>[
          (name: 'cf_clearance', value: '  '),
        ]),
        isFalse,
      );
      expect(containsAwaitClearanceCookie(const <AwaitCookiePair>[]), isFalse);
    });
  });

  group('awaitClearanceCookieValue', () {
    test('名字大小写不敏感，值去首尾空白', () {
      expect(
        awaitClearanceCookieValue(<AwaitCookiePair>[
          (name: 'a', value: '1'),
          (name: 'CF_Clearance', value: ' tok '),
        ]),
        'tok',
      );
    });

    test('同名多条取最后一个非空值', () {
      expect(
        awaitClearanceCookieValue(<AwaitCookiePair>[
          (name: 'cf_clearance', value: 'first'),
          (name: 'cf_clearance', value: '   '),
          (name: 'cf_clearance', value: 'last'),
        ]),
        'last',
      );
    });

    test('缺失或值为空返回 null', () {
      expect(awaitClearanceCookieValue(const <AwaitCookiePair>[]), isNull);
      expect(
        awaitClearanceCookieValue(<AwaitCookiePair>[
          (name: 'a', value: '1'),
          (name: 'cf_clearance', value: '   '),
        ]),
        isNull,
      );
    });
  });

  group('isAwaitClearancePassed（B1）', () {
    test('旧值未变不算通过（预置或残留的旧 cf_clearance）', () {
      expect(isAwaitClearancePassed(before: 'old', current: 'old'), isFalse);
      expect(isAwaitClearancePassed(before: ' old ', current: 'old'), isFalse);
    });

    test('旧值为空时新出现算通过', () {
      expect(isAwaitClearancePassed(before: null, current: 'new'), isTrue);
      expect(isAwaitClearancePassed(before: '', current: 'new'), isTrue);
      expect(isAwaitClearancePassed(before: '   ', current: 'new'), isTrue);
    });

    test('旧值非空且值已变化算通过', () {
      expect(isAwaitClearancePassed(before: 'old', current: 'new'), isTrue);
    });

    test('当前值为空不算通过', () {
      expect(isAwaitClearancePassed(before: null, current: null), isFalse);
      expect(isAwaitClearancePassed(before: 'old', current: '  '), isFalse);
    });
  });

  group('filterAwaitPreloadCookies（B1）', () {
    test('跳过 cf_clearance（名字大小写不敏感），其它 Cookie 照常预置', () {
      final filtered = filterAwaitPreloadCookies(<AwaitCookiePair>[
        (name: 'a', value: '1'),
        (name: 'CF_Clearance', value: 'old'),
        (name: 'cf_clearance', value: 'old2'),
        (name: 'b', value: '2'),
      ]);
      expect(filtered, <AwaitCookiePair>[
        (name: 'a', value: '1'),
        (name: 'b', value: '2'),
      ]);
    });
  });

  group('evaluateAwaitAutoPass（B2）', () {
    const homeTitle = '我的首页';

    test('见过挑战态后挑战消失 → 自动通过', () {
      final outcome = evaluateAwaitAutoPass(
        sawChallenge: true,
        clearancePassed: false,
        pageTitle: homeTitle,
        scriptResult: '1',
      );
      expect(outcome.passed, isTrue);
      expect(outcome.sawChallenge, isTrue);
    });

    test('未见过挑战态、页面正常 → 不自动通过（即使 JS 返回 1）', () {
      final outcome = evaluateAwaitAutoPass(
        sawChallenge: false,
        clearancePassed: false,
        pageTitle: homeTitle,
        scriptResult: '1',
      );
      expect(outcome.passed, isFalse);
      expect(outcome.sawChallenge, isFalse);
    });

    test('观察到的挑战态会被记住（脚本返回 2），当轮不通过', () {
      final outcome = evaluateAwaitAutoPass(
        sawChallenge: false,
        clearancePassed: false,
        pageTitle: homeTitle,
        scriptResult: '2',
      );
      expect(outcome.passed, isFalse);
      expect(outcome.sawChallenge, isTrue);
    });

    test('非 CF 中文挑战标题不自动通过（脚本返回 1 或 Cookie 达标都不行）', () {
      for (final title in <String>['人机验证', '滑动验证', '点击验证', '安全验证']) {
        for (final clearancePassed in <bool>[false, true]) {
          final outcome = evaluateAwaitAutoPass(
            sawChallenge: true,
            clearancePassed: clearancePassed,
            pageTitle: title,
            scriptResult: '1',
          );
          expect(
            outcome.passed,
            isFalse,
            reason: '$title / clearancePassed=$clearancePassed',
          );
          expect(
            outcome.sawChallenge,
            isTrue,
            reason: '$title / clearancePassed=$clearancePassed',
          );
        }
      }
    });

    test('CF 挑战标题仍在时不自动通过，且记为见过挑战态', () {
      final outcome = evaluateAwaitAutoPass(
        sawChallenge: false,
        clearancePassed: true,
        pageTitle: 'Just a moment...',
        scriptResult: '1',
      );
      expect(outcome.passed, isFalse);
      expect(outcome.sawChallenge, isTrue);
    });

    test('Cookie 路径：本次新得到 cf_clearance → 自动通过', () {
      final outcome = evaluateAwaitAutoPass(
        sawChallenge: false,
        clearancePassed: isAwaitClearancePassed(before: null, current: 'fresh'),
        pageTitle: homeTitle,
        scriptResult: '0',
      );
      expect(outcome.passed, isTrue);
    });

    test('Cookie 路径：旧 cf_clearance 未变 → 不自动通过', () {
      final outcome = evaluateAwaitAutoPass(
        sawChallenge: false,
        clearancePassed: isAwaitClearancePassed(before: 'old', current: 'old'),
        pageTitle: homeTitle,
        scriptResult: '1',
      );
      expect(outcome.passed, isFalse);
    });
  });

  group('resolveAwaitWindowUserAgent', () {
    test('显式 UA 原样使用', () {
      expect(
        resolveAwaitWindowUserAgent('  legado-test/1.0  '),
        'legado-test/1.0',
      );
    });

    test('null、空白与超长（>512 字节）回退默认 UA', () {
      const fallback = DartIoSourceHttpClient.defaultUserAgentValue;
      expect(resolveAwaitWindowUserAgent(null), fallback);
      expect(resolveAwaitWindowUserAgent('   '), fallback);
      expect(resolveAwaitWindowUserAgent('a' * 513), fallback);
      expect(resolveAwaitWindowUserAgent('a' * 512), 'a' * 512);
    });
  });

  group('resolveAwaitPreloadCookieHeader', () {
    test('正常值去空白后返回', () {
      expect(resolveAwaitPreloadCookieHeader('  a=b; c=d '), 'a=b; c=d');
    });

    test('null、空白与超长（>4096 字节）按无预置处理', () {
      expect(resolveAwaitPreloadCookieHeader(null), isNull);
      expect(resolveAwaitPreloadCookieHeader('   '), isNull);
      expect(resolveAwaitPreloadCookieHeader('a=${'b' * 4096}'), isNull);
      expect(resolveAwaitPreloadCookieHeader('a=b'), 'a=b');
    });
  });

  group('resolveAwaitWindowTitle', () {
    test('去空白后返回标题', () {
      expect(resolveAwaitWindowTitle(' 人机验证 '), '人机验证');
    });

    test('空白标题与超长标题按无效请求拒绝', () {
      _expectErrorCode(
        () => resolveAwaitWindowTitle('   '),
        SourceWebViewErrorCode.invalidRequest,
      );
      _expectErrorCode(
        () => resolveAwaitWindowTitle('标' * 300),
        SourceWebViewErrorCode.invalidRequest,
      );
    });
  });

  group('resolveAwaitTimeout', () {
    test('正常超时原样返回', () {
      expect(
        resolveAwaitTimeout(const Duration(seconds: 30)),
        const Duration(seconds: 30),
      );
    });

    test('过小与过大夹到契约上下限', () {
      expect(
        resolveAwaitTimeout(const Duration(milliseconds: 1)),
        SourceWebViewLimits.minTimeout,
      );
      expect(
        resolveAwaitTimeout(const Duration(minutes: 5)),
        SourceWebViewLimits.maxTimeout,
      );
    });

    test('非正数按无效请求拒绝', () {
      _expectErrorCode(
        () => resolveAwaitTimeout(Duration.zero),
        SourceWebViewErrorCode.invalidRequest,
      );
      _expectErrorCode(
        () => resolveAwaitTimeout(const Duration(seconds: -1)),
        SourceWebViewErrorCode.invalidRequest,
      );
    });
  });

  group('awaitFailureException', () {
    test('结束原因映射到契约错误码与固定文案', () {
      final cancelled = awaitFailureException(
        InAppWebViewAwaitFailure.cancelled,
      );
      expect(cancelled.code, SourceWebViewErrorCode.browserCancelled);
      expect(cancelled.message, '浏览器人机验证已取消');

      final timeout = awaitFailureException(InAppWebViewAwaitFailure.timeout);
      expect(timeout.code, SourceWebViewErrorCode.browserTimeout);
      expect(timeout.message, '浏览器人机验证超时');

      final unavailable = awaitFailureException(
        InAppWebViewAwaitFailure.unavailable,
      );
      expect(unavailable.code, SourceWebViewErrorCode.browserUnavailable);
      expect(unavailable.message, '浏览器人机验证能力不可用');
    });
  });

  group('isInAppWebViewSupportedPlatform', () {
    test('Android / iOS / macOS / Windows 支持', () {
      expect(isInAppWebViewSupportedPlatform(TargetPlatform.android), isTrue);
      expect(isInAppWebViewSupportedPlatform(TargetPlatform.iOS), isTrue);
      expect(isInAppWebViewSupportedPlatform(TargetPlatform.macOS), isTrue);
      expect(isInAppWebViewSupportedPlatform(TargetPlatform.windows), isTrue);
    });

    test('Linux 与 Fuchsia 不支持', () {
      expect(isInAppWebViewSupportedPlatform(TargetPlatform.linux), isFalse);
      expect(isInAppWebViewSupportedPlatform(TargetPlatform.fuchsia), isFalse);
    });
  });

  group('InAppWebViewSourceBrowserAwaitHost 前置校验', () {
    SourceBrowserAwaitRequest buildRequest({
      String url = 'https://example.test/verify',
      Duration timeout = const Duration(seconds: 60),
    }) {
      return SourceBrowserAwaitRequest(
        url: url,
        title: '人机验证',
        timeout: timeout,
      );
    }

    test('未注入 navigatorKey 时声明不支持', () {
      final host = InAppWebViewSourceBrowserAwaitHost(
        caps: PlatformCapabilities.forTarget(TargetPlatform.android),
      );
      expect(host.supportsBrowserAwait, isFalse);
    });

    test('Linux 平台不弹窗、直接抛 browserUnavailable', () async {
      final host = InAppWebViewSourceBrowserAwaitHost(
        caps: PlatformCapabilities.forTarget(TargetPlatform.linux),
      );
      expect(host.supportsBrowserAwait, isFalse);
      await expectLater(
        host.openBrowserAwait(buildRequest()),
        throwsA(
          isA<SourceWebViewException>().having(
            (SourceWebViewException error) => error.code,
            'code',
            SourceWebViewErrorCode.browserUnavailable,
          ),
        ),
      );
    });

    test('无进行中验证时 cancelBrowserAwait 为空操作', () {
      final host = InAppWebViewSourceBrowserAwaitHost(
        caps: PlatformCapabilities.forTarget(TargetPlatform.android),
      );
      host.cancelBrowserAwait();
      expect(host.supportsBrowserAwait, isFalse);
    });

    testWidgets('注入 navigator 后按平台声明支持', (WidgetTester tester) async {
      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(navigatorKey: navigatorKey, home: const SizedBox.shrink()),
      );
      expect(navigatorKey.currentState, isNotNull);

      final androidHost = InAppWebViewSourceBrowserAwaitHost(
        navigatorKey: navigatorKey,
        caps: PlatformCapabilities.forTarget(TargetPlatform.android),
      );
      expect(androidHost.supportsBrowserAwait, isTrue);

      final windowsHost = InAppWebViewSourceBrowserAwaitHost(
        navigatorKey: navigatorKey,
        caps: PlatformCapabilities.forTarget(TargetPlatform.windows),
      );
      expect(windowsHost.supportsBrowserAwait, isTrue);

      final linuxHost = InAppWebViewSourceBrowserAwaitHost(
        navigatorKey: navigatorKey,
        caps: PlatformCapabilities.forTarget(TargetPlatform.linux),
      );
      expect(linuxHost.supportsBrowserAwait, isFalse);
    });

    testWidgets('非法地址不弹窗，抛 invalidRequest', (WidgetTester tester) async {
      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(navigatorKey: navigatorKey, home: const SizedBox.shrink()),
      );
      final host = InAppWebViewSourceBrowserAwaitHost(
        navigatorKey: navigatorKey,
        caps: PlatformCapabilities.forTarget(TargetPlatform.android),
      );

      for (final url in <String>[
        '',
        'not a url',
        'ftp://example.test/verify',
        'http://127.0.0.1/verify',
        'http://localhost/verify',
      ]) {
        await expectLater(
          host.openBrowserAwait(buildRequest(url: url)),
          throwsA(
            isA<SourceWebViewException>().having(
              (SourceWebViewException error) => error.code,
              'code',
              SourceWebViewErrorCode.invalidRequest,
            ),
          ),
          reason: '地址 $url 应被拒绝',
        );
      }
      // 没有弹窗被推入。
      expect(find.byType(Dialog), findsNothing);
    });

    testWidgets('超时非法不弹窗，抛 invalidRequest', (WidgetTester tester) async {
      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(navigatorKey: navigatorKey, home: const SizedBox.shrink()),
      );
      final host = InAppWebViewSourceBrowserAwaitHost(
        navigatorKey: navigatorKey,
        caps: PlatformCapabilities.forTarget(TargetPlatform.android),
      );
      await expectLater(
        host.openBrowserAwait(buildRequest(timeout: Duration.zero)),
        throwsA(
          isA<SourceWebViewException>().having(
            (SourceWebViewException error) => error.code,
            'code',
            SourceWebViewErrorCode.invalidRequest,
          ),
        ),
      );
      expect(find.byType(Dialog), findsNothing);
    });
  });

  group('InAppWebViewSourceBrowserAwaitHost 能力矩阵注入', () {
    testWidgets('注入的 caps 覆盖 platform 参数', (WidgetTester tester) async {
      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(navigatorKey: navigatorKey, home: const SizedBox.shrink()),
      );
      final available = InAppWebViewSourceBrowserAwaitHost(
        navigatorKey: navigatorKey,
        platform: TargetPlatform.linux,
        caps: PlatformCapabilities.forTarget(TargetPlatform.android),
      );
      expect(available.supportsBrowserAwait, isTrue);

      final planned = InAppWebViewSourceBrowserAwaitHost(
        navigatorKey: navigatorKey,
        platform: TargetPlatform.android,
        caps: PlatformCapabilities.forTarget(TargetPlatform.linux),
      );
      expect(planned.supportsBrowserAwait, isFalse);
    });

    testWidgets('保留 platform 参数按 forTarget(platform) 判定', (
      WidgetTester tester,
    ) async {
      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(navigatorKey: navigatorKey, home: const SizedBox.shrink()),
      );
      final androidHost = InAppWebViewSourceBrowserAwaitHost(
        navigatorKey: navigatorKey,
        platform: TargetPlatform.android,
      );
      expect(androidHost.supportsBrowserAwait, isTrue);

      final linuxHost = InAppWebViewSourceBrowserAwaitHost(
        navigatorKey: navigatorKey,
        platform: TargetPlatform.linux,
      );
      expect(linuxHost.supportsBrowserAwait, isFalse);
    });

    test('browserAwait 不可用时不弹窗、抛 browserUnavailable', () async {
      final host = InAppWebViewSourceBrowserAwaitHost(
        caps: PlatformCapabilities.forTarget(TargetPlatform.linux),
      );
      expect(host.supportsBrowserAwait, isFalse);
      await expectLater(
        host.openBrowserAwait(
          SourceBrowserAwaitRequest(
            url: 'https://example.test/verify',
            title: '人机验证',
            timeout: const Duration(seconds: 60),
          ),
        ),
        throwsA(
          isA<SourceWebViewException>().having(
            (SourceWebViewException error) => error.code,
            'code',
            SourceWebViewErrorCode.browserUnavailable,
          ),
        ),
      );
    });
  });
}
