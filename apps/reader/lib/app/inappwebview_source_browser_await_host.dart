/// 统一 Dart 书源人机验证宿主：基于 `flutter_inappwebview` 在 Dialog 中内嵌
/// WebView 展示挑战页，一套代码覆盖 Android / iOS / macOS / Windows。
///
/// 行为约定：
/// - 平台能力读 `PlatformCapabilities.browserAwait`（默认
///   `PlatformCapabilities.forTarget(platform ?? defaultTargetPlatform)`）：
///   Android / iOS / macOS / Windows 可用，Linux / 鸿蒙为规划中、其余端不成立；
///   仅能力可用且注入了可用 navigator 时声明支持；`openBrowserAwait` 在能力不可用、
///   无 navigator 或已有验证在途时抛 `browserUnavailable`；
/// - 验证窗口 UA 与触发验证的 HTTP 请求保持一致（`request.userAgent`，缺省、
///   空白或超过 512 UTF-8 字节时回退默认 UA）；
/// - 弹窗打开前、任何 `setCookie` 之前先快照 `cf_clearance` 旧值；打开后先
///   `await` 预置 `request.preloadCookieHeader`（跳过 `cf_clearance`，拆条失败
///   或单条写入失败均忽略）再加载页面；
/// - 页面加载完成后立即检测一次，此后每 800ms 检测一次：`cf_clearance` 本次
///   新出现或值发生变化，或本弹窗见过挑战态后挑战消失，才自动结束；标题仍
///   停在挑战页（含「人机验证」「滑动验证」等中文自建挑战页）时只允许用户
///   手动点「完成」；用户也可点「取消」；`request.timeout` 到点以
///   `browserTimeout` 结束；窗口被关闭或点「取消」以 `browserCancelled` 结束；
///   并发弹窗以 `browserUnavailable` 拒绝；
/// - 结束前经 `CookieManager.getCookies` 读取该 URL 的全部 Cookie（含 HttpOnly
///   的 `cf_clearance`），拼成 `name=value; ...` 返回；读取失败时降级到
///   `document.cookie`（仅非 HttpOnly，可能为空）；
/// - 地址、标题或超时不合规以 `invalidRequest` 拒绝，不弹窗；
/// - Cookie 值、页面标题与正文不进日志、不进异常消息。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:material_ui/material_ui.dart';

import '../core/contracts/source_web_view.dart';
import '../core/parser/browser_await_target.dart';
import '../core/platform/platform_capabilities.dart';

/// 过门自动检测脚本：观察到挑战态（挑战标题或挑战 DOM 元素存在）返回 `'2'`；
/// 挑战已消失且页面已有可见正文返回 `'1'`；无法判定（脚本异常、空白页或跳转
/// 中）返回 `'0'`。
///
/// 判据与 Android 宿主弹窗内检测同口径（标题 + 挑战元素），额外要求
/// `document.body` 存在且有可见文本，避免把 `about:blank` 或跳转中的空白页
/// 误判为已通过。标题挑战词含中文自建挑战页常见词（「安全验证」「人机验证」
/// 「滑动验证」「点击验证」），以 unicode 转义写入避免源文件编码歧义。
const String kInAppWebViewAutoDetectScript = r'''
(function () {
  try {
    var title = (document.title || '').trim();
    var lower = title.toLowerCase();
    if (lower === 'just a moment...' || lower === 'attention required!') {
      return '2';
    }
    var challengeWords = [
      '\u5b89\u5168\u9a8c\u8bc1',
      '\u4eba\u673a\u9a8c\u8bc1',
      '\u6ed1\u52a8\u9a8c\u8bc1',
      '\u70b9\u51fb\u9a8c\u8bc1'
    ];
    for (var w = 0; w < challengeWords.length; w += 1) {
      if (title.indexOf(challengeWords[w]) !== -1) {
        return '2';
      }
    }
    var selectors = [
      '#challenge-running',
      '#challenge-form',
      '.cf-browser-verification',
      '#challenge-stage',
      '#cf-please-wait'
    ];
    for (var i = 0; i < selectors.length; i += 1) {
      if (document.querySelector(selectors[i])) {
        return '2';
      }
    }
    if (!document.body) {
      return '0';
    }
    if ((document.body.innerText || '').trim().length === 0) {
      return '0';
    }
    return '1';
  } catch (error) {
    return '0';
  }
})()
''';

/// 自动检测周期。
const Duration kInAppWebViewAwaitDetectInterval = Duration(milliseconds: 800);

/// 过门判据 Cookie 名：`CookieManager` 出现该 Cookie 即视为验证通过。
const String kInAppWebViewAwaitClearanceCookie = 'cf_clearance';

/// User-Agent 最大 UTF-8 字节数，超限按缺省处理（与契约一致）。
const int kInAppWebViewAwaitUserAgentMaxBytes = 512;

/// 预置 Cookie 请求头最大 UTF-8 字节数，超限按无预置处理（与契约一致）。
const int kInAppWebViewAwaitPreloadCookieMaxBytes = 4096;

/// 标题最大 UTF-8 字节数（与 Android 宿主同口径）。
const int _maxTitleBytes = 256;

/// 待写入或回写的单条 Cookie（name / value 形态，与插件类型解耦以便单测）。
typedef AwaitCookiePair = ({String name, String? value});

/// 验证会话的结束原因（与契约错误码一一对应的纯枚举）。
enum InAppWebViewAwaitFailure {
  /// 用户取消或窗口被关闭。
  cancelled,

  /// 等待超过 `request.timeout`。
  timeout,

  /// 平台不支持、navigator 不可用、已有验证在途或插件异常。
  unavailable,
}

/// 把结束原因映射为契约错误（固定错误码 + 固定中文消息）。
SourceWebViewException awaitFailureException(InAppWebViewAwaitFailure failure) {
  switch (failure) {
    case InAppWebViewAwaitFailure.cancelled:
      return const SourceWebViewException(
        SourceWebViewErrorCode.browserCancelled,
        '浏览器人机验证已取消',
      );
    case InAppWebViewAwaitFailure.timeout:
      return const SourceWebViewException(
        SourceWebViewErrorCode.browserTimeout,
        '浏览器人机验证超时',
      );
    case InAppWebViewAwaitFailure.unavailable:
      return const SourceWebViewException(
        SourceWebViewErrorCode.browserUnavailable,
        '浏览器人机验证能力不可用',
      );
  }
}

/// 平台是否支持统一 Dart 验证宿主：Android / iOS / macOS / Windows。
///
/// 判定改读能力矩阵 `PlatformCapabilities.browserAwait`（设计 §2.2 ②）：Linux
/// 无稳定实现（`flutter_inappwebview` 没有稳定 Linux 插件）为规划中、鸿蒙为规划中、
/// Fuchsia 落 `PlatformId.unknown` 不成立，三者一律声明不支持，由上层给出固定降级
/// 文案；逐平台结果与旧白名单等价。
bool isInAppWebViewSupportedPlatform(TargetPlatform platform) {
  return PlatformCapabilities.forTarget(platform).browserAwait.isAvailable;
}

/// 判定标题是否为挑战标题（与 Android 弹窗口径一致，大小写不敏感）。
bool isInAppWebViewChallengeTitle(String title) {
  final trimmed = title.trim();
  final lower = trimmed.toLowerCase();
  return lower == 'just a moment...' ||
      lower == 'attention required!' ||
      trimmed == '安全验证';
}

/// 中文自建挑战页标题关键词（包含匹配）：命中视为挑战态。
///
/// 与 [isInAppWebViewChallengeTitle] 的精确匹配不同，这里用包含匹配，覆盖
/// 「人机验证」「滑动验证」「点击验证」等自建挑战页标题；这类页面只允许用户
/// 手动点「完成」，不参与自动通过。
const List<String> kInAppWebViewChallengeTitleKeywords = <String>[
  '安全验证',
  '人机验证',
  '滑动验证',
  '点击验证',
];

/// 标题是否挑战页标题：CF 挑战标题，或包含中文挑战词（见
/// [kInAppWebViewChallengeTitleKeywords]）。
bool isInAppWebViewChallengePageTitle(String title) {
  if (isInAppWebViewChallengeTitle(title)) return true;
  final trimmed = title.trim();
  if (trimmed.isEmpty) return false;
  for (final keyword in kInAppWebViewChallengeTitleKeywords) {
    if (trimmed.contains(keyword)) return true;
  }
  return false;
}

/// 自动检测脚本观察到的页面状态。
enum InAppWebViewChallengeObservation {
  /// 无法判定（脚本异常、页面空白或跳转中）。
  unknown,

  /// 观察到挑战态：挑战标题，或挑战 DOM 元素存在。
  challenge,

  /// 挑战已消失，且页面已有可见正文。
  passed,
}

/// 解析 `evaluateJavascript(kInAppWebViewAutoDetectScript)` 的返回值：
/// 字符串 `'1'`、数字 `1` 或布尔 `true` 视为「挑战已消失」；字符串 `'2'`、
/// 数字 `2` 或字符串 `'challenge'` 视为「观察到挑战态」；被 JSON 序列化过的
/// `'"1"'` / `'"2"'` 同样接受；其它一律按
/// [InAppWebViewChallengeObservation.unknown] 处理。
InAppWebViewChallengeObservation parseAwaitObservation(Object? result) {
  if (result is bool) {
    return result
        ? InAppWebViewChallengeObservation.passed
        : InAppWebViewChallengeObservation.unknown;
  }
  if (result is num) {
    if (result == 1) return InAppWebViewChallengeObservation.passed;
    if (result == 2) return InAppWebViewChallengeObservation.challenge;
    return InAppWebViewChallengeObservation.unknown;
  }
  if (result is String) {
    var text = result.trim();
    if (text.length >= 2 && text.startsWith('"') && text.endsWith('"')) {
      text = text.substring(1, text.length - 1).trim();
    }
    final lower = text.toLowerCase();
    if (text == '1' || lower == 'true') {
      return InAppWebViewChallengeObservation.passed;
    }
    if (text == '2' || lower == 'challenge') {
      return InAppWebViewChallengeObservation.challenge;
    }
  }
  return InAppWebViewChallengeObservation.unknown;
}

/// 解析结果是否表示「挑战已消失」（等价于旧版脚本返回 `'1'` 的语义）。
bool isInAppWebViewAwaitPassed(Object? result) {
  return parseAwaitObservation(result) ==
      InAppWebViewChallengeObservation.passed;
}

/// 把 `a=b; c=d` 形态的 Cookie 头拆成 name / value 条目。
///
/// 空片段、不含 `=`、名为空、值为空或 Cookie 名含非法字符（空白、控制字符、
/// `;`、`,`、`=`）的片段直接跳过；值中的 `=` 保留（如 Base64 填充）。
List<AwaitCookiePair> parseAwaitCookieHeader(String? header) {
  final pairs = <AwaitCookiePair>[];
  final text = header;
  if (text == null || text.trim().isEmpty) return pairs;
  for (final part in text.split(';')) {
    final segment = part.trim();
    if (segment.isEmpty) continue;
    final eq = segment.indexOf('=');
    if (eq <= 0) continue;
    final name = segment.substring(0, eq).trim();
    final value = segment.substring(eq + 1).trim();
    if (!_isUsableCookieName(name)) continue;
    if (value.isEmpty) continue;
    pairs.add((name: name, value: value));
  }
  return pairs;
}

/// 把 Cookie 条目拼成 `a=b; c=d` 形态的请求头。
///
/// 名为空/含非法字符、值为空/含控制字符或 `;` 的条目跳过；没有任何可用条目时
/// 返回 null（不返回空串，避免把空 Cookie 头写回 CookieStore）。
String? buildAwaitCookieHeader(Iterable<AwaitCookiePair> cookies) {
  final parts = <String>[];
  for (final cookie in cookies) {
    final name = cookie.name.trim();
    final value = cookie.value?.trim();
    if (!_isUsableCookieName(name)) continue;
    if (value == null || !_isUsableCookieValue(value)) continue;
    parts.add('$name=$value');
  }
  if (parts.isEmpty) return null;
  return parts.join('; ');
}

/// 取 `cf_clearance` 的当前值（Cookie 名大小写不敏感，值去首尾空白）。
///
/// 出现多个同名条目时取最后一个非空值；缺失或值为空返回 null。
String? awaitClearanceCookieValue(Iterable<AwaitCookiePair> cookies) {
  String? value;
  for (final cookie in cookies) {
    if (cookie.name.trim().toLowerCase() != kInAppWebViewAwaitClearanceCookie) {
      continue;
    }
    final trimmed = cookie.value?.trim();
    if (trimmed != null && trimmed.isNotEmpty) value = trimmed;
  }
  return value;
}

/// Cookie 条目中是否已出现 `cf_clearance`（且值非空）。
bool containsAwaitClearanceCookie(Iterable<AwaitCookiePair> cookies) {
  return awaitClearanceCookieValue(cookies) != null;
}

/// `cf_clearance` 是否可视为「本次验证新得到」（B1 守卫）。
///
/// 只有当前值非空，且弹窗打开前快照的旧值为空（新出现）或与当前值不同（值
/// 已变化）时才算通过；旧值未变（预置 Cookie 或浏览器平台残留）一律不算。
/// 比较前双方都 trim，直接比较。
bool isAwaitClearancePassed({
  required String? before,
  required String? current,
}) {
  final currentValue = current?.trim();
  if (currentValue == null || currentValue.isEmpty) return false;
  final beforeValue = before?.trim();
  return beforeValue == null ||
      beforeValue.isEmpty ||
      beforeValue != currentValue;
}

/// 过滤待预置的 Cookie：跳过 `cf_clearance`（其它 Cookie 照常预置）。
///
/// 预置旧 `cf_clearance` 会让自动判据瞬间成立，用户失去验证机会（B1）。
List<AwaitCookiePair> filterAwaitPreloadCookies(
  Iterable<AwaitCookiePair> cookies,
) {
  return <AwaitCookiePair>[
    for (final cookie in cookies)
      if (cookie.name.trim().toLowerCase() != kInAppWebViewAwaitClearanceCookie)
        cookie,
  ];
}

/// 把插件 `Cookie` 列表转成 [AwaitCookiePair] 条目。
Iterable<AwaitCookiePair> awaitCookiePairs(Iterable<Cookie> cookies) sync* {
  for (final cookie in cookies) {
    yield (name: cookie.name, value: cookie.value?.toString());
  }
}

/// 自动过门判定结果：是否通过，以及本轮结束后是否已见过挑战态。
typedef AwaitAutoPassOutcome = ({bool passed, bool sawChallenge});

/// 自动过门判定（纯函数，便于单测）。
///
/// - [sawChallenge]：本弹窗打开后此前是否观察到挑战态；
/// - [clearancePassed]：Cookie 路径是否达标（见 [isAwaitClearancePassed]）；
/// - [pageTitle]：当前页面标题（可为空）；
/// - [scriptResult]：自动检测脚本返回值（`evaluateJavascript` 的原始结果）。
///
/// 规则：
/// 1. 标题仍是挑战页（CF 挑战标题，或含「人机验证」「滑动验证」「点击验证」
///    等中文挑战词）→ 不自动通过，只允许用户手动点「完成」；
/// 2. Cookie 路径达标 → 自动通过；
/// 3. 见过挑战态（标题或挑战元素）后挑战消失 → 自动通过；
/// 4. 本弹窗从未见过挑战态（页面本来就正常）→ 不自动通过，即使脚本返回 `'1'`。
AwaitAutoPassOutcome evaluateAwaitAutoPass({
  required bool sawChallenge,
  required bool clearancePassed,
  required String pageTitle,
  required Object? scriptResult,
}) {
  final challengeTitle = isInAppWebViewChallengePageTitle(pageTitle);
  final observation = parseAwaitObservation(scriptResult);
  final observed =
      sawChallenge ||
      challengeTitle ||
      observation == InAppWebViewChallengeObservation.challenge;
  if (challengeTitle) {
    return (passed: false, sawChallenge: true);
  }
  if (clearancePassed) {
    return (passed: true, sawChallenge: observed);
  }
  final passed =
      observed && observation == InAppWebViewChallengeObservation.passed;
  return (passed: passed, sawChallenge: observed);
}

/// 解析验证窗口使用的 User-Agent：显式值优先；空白或超过
/// [kInAppWebViewAwaitUserAgentMaxBytes] UTF-8 字节时回退 [pickAwaitUserAgent]
/// 给出的默认 UA（与 Dart 请求保持一致）。
String resolveAwaitWindowUserAgent(String? rawUserAgent) {
  final trimmed = rawUserAgent?.trim();
  final usable =
      trimmed != null &&
      trimmed.isNotEmpty &&
      sourceWebViewUtf8Bytes(trimmed) <= kInAppWebViewAwaitUserAgentMaxBytes;
  return pickAwaitUserAgent(<String, String>{
    'User-Agent': usable ? trimmed : '',
  });
}

/// 解析预置 Cookie 请求头：空白或超过
/// [kInAppWebViewAwaitPreloadCookieMaxBytes] UTF-8 字节时按无预置处理（null）。
String? resolveAwaitPreloadCookieHeader(String? rawHeader) {
  final trimmed = rawHeader?.trim();
  if (trimmed == null || trimmed.isEmpty) return null;
  if (sourceWebViewUtf8Bytes(trimmed) >
      kInAppWebViewAwaitPreloadCookieMaxBytes) {
    return null;
  }
  return trimmed;
}

/// 校验并规范化验证标题：空白或超长按无效请求拒绝（与 Android 宿主一致）。
String resolveAwaitWindowTitle(String rawTitle) {
  final title = rawTitle.trim();
  if (title.isEmpty) {
    throw const SourceWebViewException(
      SourceWebViewErrorCode.invalidRequest,
      '浏览器人机验证标题为空',
    );
  }
  if (sourceWebViewUtf8Bytes(title) > _maxTitleBytes) {
    throw const SourceWebViewException(
      SourceWebViewErrorCode.invalidRequest,
      '浏览器人机验证标题过长',
    );
  }
  return title;
}

/// 校验并规范化超时：非正数按无效请求拒绝，其余夹在契约上下限之间。
Duration resolveAwaitTimeout(Duration timeout) {
  if (timeout <= Duration.zero) {
    throw const SourceWebViewException(
      SourceWebViewErrorCode.invalidRequest,
      '浏览器人机验证超时时间无效',
    );
  }
  if (timeout < SourceWebViewLimits.minTimeout) {
    return SourceWebViewLimits.minTimeout;
  }
  if (timeout > SourceWebViewLimits.maxTimeout) {
    return SourceWebViewLimits.maxTimeout;
  }
  return timeout;
}

/// Cookie 名是否可用：非空，且不含空白、控制字符与 `;`、`,`、`=`。
bool _isUsableCookieName(String name) {
  if (name.isEmpty) return false;
  for (final code in name.codeUnits) {
    if (code <= 0x20 || code == 0x7f) return false;
    if (code == 0x3b || code == 0x2c || code == 0x3d) return false;
  }
  return true;
}

/// Cookie 值是否可用：非空，且不含控制字符与 `;`（分号会破坏 Cookie 头）。
bool _isUsableCookieValue(String value) {
  if (value.isEmpty) return false;
  for (final code in value.codeUnits) {
    if (code < 0x20 || code == 0x7f) return false;
    if (code == 0x3b) return false;
  }
  return true;
}

/// 统一 Dart 书源人机验证宿主实现。
class InAppWebViewSourceBrowserAwaitHost
    implements SourceBrowserAwaitHost, SourceBrowserUiHost {
  InAppWebViewSourceBrowserAwaitHost({
    this.navigatorKey,
    this.platform,
    this.caps,
    this.cookieManager,
  });

  /// 全局导航键；为 null 时视为不可用（验证窗口需要 Navigator 承载）。
  final GlobalKey<NavigatorState>? navigatorKey;

  /// 平台覆盖（测试注入）；省略时使用 [defaultTargetPlatform]。
  final TargetPlatform? platform;

  /// 能力矩阵覆盖（测试注入）；省略时按 [platform] 或 [defaultTargetPlatform]
  /// 经 `PlatformCapabilities.forTarget` 取矩阵。
  final PlatformCapabilities? caps;

  /// `CookieManager` 覆盖（测试注入）；省略时使用共享实例。
  final CookieManager? cookieManager;

  /// 当前进行中的验证会话；非空时拒绝并发弹窗。
  _BrowserAwaitSession? _pending;

  TargetPlatform get _targetPlatform => platform ?? defaultTargetPlatform;

  /// 生效的能力矩阵：显式注入优先，否则按目标平台取初始矩阵。
  PlatformCapabilities get _capabilities =>
      caps ?? PlatformCapabilities.forTarget(_targetPlatform);

  CookieManager get _cookieManagerInstance =>
      cookieManager ?? CookieManager.instance();

  @override
  bool get supportsBrowserAwait =>
      _capabilities.browserAwait.isAvailable &&
      navigatorKey?.currentState != null;

  @override
  Future<SourceBrowserAwaitResult> openBrowserAwait(
    SourceBrowserAwaitRequest request,
  ) async {
    if (!_capabilities.browserAwait.isAvailable) {
      throw awaitFailureException(InAppWebViewAwaitFailure.unavailable);
    }
    final navigator = navigatorKey?.currentState;
    if (navigator == null) {
      throw awaitFailureException(InAppWebViewAwaitFailure.unavailable);
    }
    if (_pending != null) {
      throw const SourceWebViewException(
        SourceWebViewErrorCode.browserUnavailable,
        '浏览器人机验证正在进行',
      );
    }
    final target = _resolveTargetUrl(request.url);
    if (target == null || !isPublicBrowserAwaitHost(target)) {
      throw const SourceWebViewException(
        SourceWebViewErrorCode.invalidRequest,
        '浏览器人机验证地址无效',
      );
    }
    final title = resolveAwaitWindowTitle(request.title);
    final timeout = resolveAwaitTimeout(request.timeout);
    final userAgent = resolveAwaitWindowUserAgent(request.userAgent);
    final preloadCookieHeader = resolveAwaitPreloadCookieHeader(
      request.preloadCookieHeader,
    );
    final targetUrl = target.toString();

    final session = _BrowserAwaitSession();
    _pending = session;
    session.timeoutTimer = Timer(timeout, () {
      _finishSession(
        session,
        error: awaitFailureException(InAppWebViewAwaitFailure.timeout),
      );
    });
    final navigatorContext = navigator.context;
    // B1：必须在弹窗打开、任何 setCookie 之前快照 `cf_clearance` 旧值。
    // 预置 Cookie 与浏览器平台 cookie jar 都可能残留上次验证的旧值，不先
    // 快照就会让自动判据瞬间成立、用户失去验证机会。
    final initialClearanceValue = await _readClearanceSnapshot(targetUrl);
    if (session.finished) {
      // 快照期间被取消或超时：不再弹窗，直接把结束原因交回调用方。
      return session.completer.future;
    }
    if (!navigatorContext.mounted) {
      // 快照期间导航器已被卸载：按能力不可用结束，不再弹窗。
      _finishSession(
        session,
        error: awaitFailureException(InAppWebViewAwaitFailure.unavailable),
      );
      return session.completer.future;
    }
    final route = DialogRoute<SourceBrowserAwaitResult>(
      context: navigatorContext,
      barrierDismissible: false,
      builder: (context) => _InAppWebViewAwaitDialog(
        url: targetUrl,
        isSecure: target.scheme.toLowerCase() == 'https',
        title: title,
        userAgent: userAgent,
        preloadCookieHeader: preloadCookieHeader,
        initialClearanceValue: initialClearanceValue,
        cookieManager: _cookieManagerInstance,
        onCompleted: (cookieHeader) {
          _finishSession(
            session,
            result: SourceBrowserAwaitResult(cookieHeader: cookieHeader),
          );
        },
        onCancelled: () {
          _finishSession(
            session,
            error: awaitFailureException(InAppWebViewAwaitFailure.cancelled),
          );
        },
        onUnavailable: () {
          _finishSession(
            session,
            error: awaitFailureException(InAppWebViewAwaitFailure.unavailable),
          );
        },
      ),
    );
    session.route = route;
    // 路由由宿主用 removeRoute 结束，忽略 push 返回值。
    unawaited(navigator.push<SourceBrowserAwaitResult>(route));
    try {
      return await session.completer.future;
    } finally {
      _cleanupSession(session);
    }
  }

  @override
  void cancelBrowserAwait() {
    final session = _pending;
    if (session == null) return;
    _finishSession(
      session,
      error: awaitFailureException(InAppWebViewAwaitFailure.cancelled),
    );
  }

  @override
  bool get supportsBrowserUi =>
      _capabilities.browserAwait.isAvailable &&
      navigatorKey?.currentState != null;

  @override
  Future<void> showBrowser(SourceBrowserUiRequest request) =>
      _openBrowserWindow(request);

  @override
  Future<void> openUrl(SourceBrowserUiRequest request) =>
      _openBrowserWindow(request);

  @override
  Future<void> openVideoPlayer(SourceBrowserUiRequest request) =>
      _openBrowserWindow(request);

  /// 打开内置浏览器窗口（不等待用户操作，立即返回）。
  ///
  /// 当前实现策略：`showBrowser` / `openUrl` / `openVideoPlayer` 统一用内置
  /// WebView 对话框承载目标地址（无 `url_launcher` 依赖；视频地址由 WebView
  /// 内置播放器播放）。目标必须是公网 http(s) 地址；无 navigator 或平台不
  /// 支持时抛 `browserUnavailable`。
  Future<void> _openBrowserWindow(SourceBrowserUiRequest request) async {
    if (!supportsBrowserUi) {
      throw awaitFailureException(InAppWebViewAwaitFailure.unavailable);
    }
    final navigator = navigatorKey?.currentState;
    if (navigator == null) {
      throw awaitFailureException(InAppWebViewAwaitFailure.unavailable);
    }
    final parsed = Uri.tryParse(request.url.trim());
    if (parsed == null ||
        !parsed.hasScheme ||
        parsed.userInfo.isNotEmpty ||
        !isPublicBrowserAwaitHost(parsed)) {
      throw const SourceWebViewException(
        SourceWebViewErrorCode.invalidRequest,
        '浏览器地址无效',
      );
    }
    final title = request.title.trim().isEmpty
        ? _defaultBrowserTitle(request.action)
        : request.title.trim();
    final route = DialogRoute<void>(
      context: navigator.context,
      builder: (context) =>
          _InAppWebViewBrowserDialog(url: parsed.toString(), title: title),
    );
    unawaited(navigator.push<void>(route));
  }

  /// 默认窗口标题（调用方未提供 title 时）。
  static String _defaultBrowserTitle(SourceBrowserUiAction action) {
    switch (action) {
      case SourceBrowserUiAction.openVideoPlayer:
        return '视频播放';
      case SourceBrowserUiAction.openUrl:
      case SourceBrowserUiAction.showBrowser:
        return '浏览器';
    }
  }

  /// 结束会话：一次性完成、移除路由并回复等待方。
  void _finishSession(
    _BrowserAwaitSession session, {
    SourceBrowserAwaitResult? result,
    SourceWebViewException? error,
  }) {
    if (session.finished) return;
    session.finished = true;
    _cleanupSession(session);
    if (error != null) {
      session.completer.completeError(error);
    } else {
      session.completer.complete(result ?? const SourceBrowserAwaitResult());
    }
  }

  /// 释放会话资源：取消计时器、移除仍在栈上的路由（触发弹窗 dispose 与
  /// WebView 释放）、清空互斥标记。
  void _cleanupSession(_BrowserAwaitSession session) {
    session.timeoutTimer?.cancel();
    session.timeoutTimer = null;
    final route = session.route;
    if (route != null && route.isActive) {
      route.navigator?.removeRoute(route);
    }
    if (identical(_pending, session)) {
      _pending = null;
    }
  }

  /// 解析并校验验证目标地址：必须是 http(s) 公网地址，拒绝 userinfo 与控制
  /// 字符。
  ///
  /// 宿主侧拿到的已是绝对地址，以自身作为同源基准复用共享校验工具。
  Uri? _resolveTargetUrl(String raw) {
    final text = raw.trim();
    if (text.isEmpty) return null;
    final parsed = Uri.tryParse(text);
    if (parsed == null || !parsed.hasScheme) return null;
    return resolveBrowserAwaitUrl(raw: text, sourceUri: parsed);
  }

  /// 读取验证地址当前的 `cf_clearance` 旧值；读取失败按无旧值处理。
  Future<String?> _readClearanceSnapshot(String url) async {
    try {
      final cookies = await _cookieManagerInstance.getCookies(url: WebUri(url));
      return awaitClearanceCookieValue(awaitCookiePairs(cookies));
    } catch (_) {
      return null;
    }
  }
}

/// 一次验证会话的状态：互斥标记、路由、计时器与结果。
class _BrowserAwaitSession {
  final Completer<SourceBrowserAwaitResult> completer =
      Completer<SourceBrowserAwaitResult>();
  DialogRoute<SourceBrowserAwaitResult>? route;
  Timer? timeoutTimer;
  bool finished = false;
}

/// 验证弹窗：承载 `InAppWebView`、Cookie 预置、自动检测、Cookie 回读与
/// 完成/取消交互。
class _InAppWebViewAwaitDialog extends StatefulWidget {
  const _InAppWebViewAwaitDialog({
    required this.url,
    required this.isSecure,
    required this.title,
    required this.userAgent,
    required this.preloadCookieHeader,
    required this.initialClearanceValue,
    required this.cookieManager,
    required this.onCompleted,
    required this.onCancelled,
    required this.onUnavailable,
  });

  final String url;
  final bool isSecure;
  final String title;
  final String userAgent;
  final String? preloadCookieHeader;

  /// 弹窗打开前快照的 `cf_clearance` 旧值（B1 守卫）；null 表示旧值不存在或
  /// 快照读取失败。
  final String? initialClearanceValue;
  final CookieManager cookieManager;
  final ValueChanged<String?> onCompleted;
  final VoidCallback onCancelled;
  final VoidCallback onUnavailable;

  @override
  State<_InAppWebViewAwaitDialog> createState() =>
      _InAppWebViewAwaitDialogState();
}

class _InAppWebViewAwaitDialogState extends State<_InAppWebViewAwaitDialog> {
  late final WebUri _targetUri;

  InAppWebViewController? _controller;
  Timer? _detectTimer;
  bool _disposed = false;
  bool _finishing = false;
  bool _detectInFlight = false;
  bool _readingCookie = false;
  bool _loading = true;
  bool _loadFailed = false;
  bool _loadRequested = false;

  /// 本弹窗打开后是否观察到过挑战态（B2 守卫）。
  bool _sawChallenge = false;
  String _pageTitle = '';

  @override
  void initState() {
    super.initState();
    _targetUri = WebUri(widget.url);
    _startDetectTimer();
  }

  @override
  void dispose() {
    _disposed = true;
    _stopDetectTimer();
    _controller = null;
    // 未走完「完成/取消」就从树上移除（例如宿主取消或路由被弹掉）：按取消处理。
    // `onCancelled` 与宿主 `_finishSession` 都幂等，重复调用安全。
    if (!_finishing) {
      _finishing = true;
      widget.onCancelled();
    }
    super.dispose();
  }

  /// 把 `request.preloadCookieHeader` 逐条写入 CookieManager。
  ///
  /// 拆条失败（名字或值不可用）与单条写入失败都忽略：预置只是让站点识别同一
  /// 会话的增强手段，不能阻断验证。
  Future<void> _preloadCookies() async {
    final header = widget.preloadCookieHeader;
    if (header == null) return;
    // B1：跳过 `cf_clearance`，预置旧 clearance 会让自动判据瞬间成立。
    final pairs = filterAwaitPreloadCookies(parseAwaitCookieHeader(header));
    for (final pair in pairs) {
      final value = pair.value;
      if (value == null || value.isEmpty) continue;
      try {
        await widget.cookieManager.setCookie(
          url: _targetUri,
          name: pair.name,
          value: value,
          path: '/',
          isSecure: widget.isSecure,
        );
      } catch (_) {
        // 单条预置失败忽略。
      }
    }
  }

  void _startDetectTimer() {
    _detectTimer?.cancel();
    _detectTimer = Timer.periodic(kInAppWebViewAwaitDetectInterval, (_) {
      unawaited(_checkPassed());
    });
  }

  void _stopDetectTimer() {
    _detectTimer?.cancel();
    _detectTimer = null;
  }

  void _handleWebViewCreated(InAppWebViewController controller) {
    _controller = controller;
    if (!mounted || _disposed) return;
    setState(() {});
    unawaited(_preloadAndLoad(controller));
  }

  /// S1：先 `await` Cookie 预置（失败忽略）再加载目标页，避免首屏请求落在
  /// 预置生效之前；预置完成后才加载，也保证自动检测看到的是目标页。
  Future<void> _preloadAndLoad(InAppWebViewController controller) async {
    if (_loadRequested) return;
    _loadRequested = true;
    try {
      await _preloadCookies();
    } catch (_) {
      // 预置失败不阻断加载。
    }
    if (!mounted || _disposed) return;
    try {
      await controller.loadUrl(urlRequest: URLRequest(url: _targetUri));
    } catch (_) {
      if (!mounted || _disposed) return;
      setState(() {
        _loadFailed = true;
        _loading = false;
      });
    }
  }

  void _handleLoadStop(InAppWebViewController controller, WebUri? url) {
    if (!mounted || _disposed) return;
    _controller = controller;
    if (_loading || _loadFailed) {
      setState(() {
        _loading = false;
        _loadFailed = false;
      });
    }
    unawaited(_checkPassed());
  }

  void _handleTitleChanged(InAppWebViewController controller, String? title) {
    if (!mounted || _disposed) return;
    _pageTitle = title ?? '';
  }

  void _handleReceivedError(
    InAppWebViewController controller,
    WebResourceRequest request,
    WebResourceError error,
  ) {
    if (!mounted || _disposed) return;
    // 只提示，不判定验证失败：用户仍可刷新页面或点「完成」。
    setState(() {
      _loadFailed = true;
      _loading = false;
    });
  }

  /// 检测是否已过门（守卫见 [evaluateAwaitAutoPass]）：
  /// - `cf_clearance` 必须在弹窗打开后新出现或值发生变化（B1）；
  /// - DOM 判据必须在本弹窗见过挑战态后、且当前挑战消失才允许自动通过（B2）。
  Future<void> _checkPassed() async {
    if (!mounted || _disposed || _finishing || _detectInFlight) return;
    final controller = _controller;
    if (controller == null) return;
    _detectInFlight = true;
    try {
      // Cookie 路径：cf_clearance 本次新出现或值变化（含 HttpOnly）。
      final cookies = await _readCookiesQuietly();
      if (!mounted || _disposed || _finishing) return;
      final clearancePassed = isAwaitClearancePassed(
        before: widget.initialClearanceValue,
        current: cookies == null
            ? null
            : awaitClearanceCookieValue(awaitCookiePairs(cookies)),
      );
      // DOM 路径：标题仍是挑战页时不必执行脚本（本轮只会被记为见过挑战态），
      // 否则执行脚本观察挑战态 / 挑战是否已消失。
      final Object? result = isInAppWebViewChallengePageTitle(_pageTitle)
          ? null
          : await controller.evaluateJavascript(
              source: kInAppWebViewAutoDetectScript,
            );
      if (!mounted || _disposed || _finishing) return;
      final decision = evaluateAwaitAutoPass(
        sawChallenge: _sawChallenge,
        clearancePassed: clearancePassed,
        pageTitle: _pageTitle,
        scriptResult: result,
      );
      _sawChallenge = decision.sawChallenge;
      if (decision.passed) {
        await _complete();
      }
    } catch (_) {
      // 页面跳转或执行上下文销毁时脚本可能失败；等下一轮检测。
    } finally {
      _detectInFlight = false;
    }
  }

  /// 读取该 URL 的全部 Cookie；失败时返回 null（不判定过门）。
  Future<List<Cookie>?> _readCookiesQuietly() async {
    try {
      return await widget.cookieManager.getCookies(url: _targetUri);
    } catch (_) {
      return null;
    }
  }

  /// 读取该 URL 的全部 Cookie 并拼成请求头；CookieManager 不可用时降级到
  /// `document.cookie`（仅非 HttpOnly，可能为空）。
  Future<String?> _readCookieHeader() async {
    final cookies = await _readCookiesQuietly();
    if (cookies != null) {
      final header = buildAwaitCookieHeader(awaitCookiePairs(cookies));
      if (header != null) return header;
    }
    return _readCookieHeaderFromDocument();
  }

  Future<String?> _readCookieHeaderFromDocument() async {
    final controller = _controller;
    if (controller == null) return null;
    try {
      final Object? result = await controller.evaluateJavascript(
        source: 'document.cookie',
      );
      if (result is String) {
        return buildAwaitCookieHeader(parseAwaitCookieHeader(result));
      }
    } catch (_) {
      // 读取失败时按无 Cookie 返回，由上层以固定文案提示。
    }
    return null;
  }

  /// 用户点「完成」或自动检测通过后：先读 Cookie，再把结果交回宿主。
  Future<void> _complete() async {
    if (_finishing || _disposed) return;
    _finishing = true;
    _stopDetectTimer();
    if (mounted) {
      setState(() => _readingCookie = true);
    }
    final cookieHeader = await _readCookieHeader();
    if (!mounted || _disposed) return;
    widget.onCompleted(cookieHeader);
  }

  void _handleCompletePressed() {
    if (_finishing || _controller == null) return;
    unawaited(_complete());
  }

  void _handleCancelPressed() {
    if (_finishing) return;
    _finishing = true;
    _stopDetectTimer();
    widget.onCancelled();
  }

  String _statusText() {
    if (_readingCookie) return '正在读取验证结果…';
    if (_loadFailed) return '页面加载失败，可稍后重试，或点击「完成」继续';
    if (_loading) return '正在打开验证页面…';
    return '请在页面内完成人机验证；验证通过后会自动关闭窗口';
  }

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    final double width = (screen.width * 0.86).clamp(360.0, 1000.0).toDouble();
    final double height = (screen.height * 0.86).clamp(420.0, 720.0).toDouble();
    final bool canFinish = _controller != null && !_finishing;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, Object? result) {
        if (didPop) return;
        _handleCancelPressed();
      },
      child: Dialog(
        insetPadding: const EdgeInsets.all(24),
        child: SizedBox(
          width: width,
          height: height,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
                child: Text(
                  widget.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              Expanded(
                child: Stack(
                  children: <Widget>[
                    InAppWebView(
                      initialSettings: InAppWebViewSettings(
                        userAgent: widget.userAgent,
                        javaScriptEnabled: true,
                        supportZoom: false,
                        allowsBackForwardNavigationGestures: false,
                      ),
                      onWebViewCreated: _handleWebViewCreated,
                      onLoadStop: _handleLoadStop,
                      onTitleChanged: _handleTitleChanged,
                      onReceivedError: _handleReceivedError,
                    ),
                    if (_loading && !_loadFailed)
                      const Center(child: CircularProgressIndicator()),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        _statusText(),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                    const SizedBox(width: 12),
                    OutlinedButton(
                      onPressed: _finishing ? null : _handleCancelPressed,
                      child: const Text('取消'),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      onPressed: canFinish ? _handleCompletePressed : null,
                      child: const Text('完成'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 简单内置浏览器弹窗：标题 + InAppWebView + 关闭按钮（不等待用户操作）。
class _InAppWebViewBrowserDialog extends StatefulWidget {
  const _InAppWebViewBrowserDialog({required this.url, required this.title});

  final String url;
  final String title;

  @override
  State<_InAppWebViewBrowserDialog> createState() =>
      _InAppWebViewBrowserDialogState();
}

class _InAppWebViewBrowserDialogState
    extends State<_InAppWebViewBrowserDialog> {
  bool _loading = true;

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    final double width = (screen.width * 0.86).clamp(360.0, 1000.0).toDouble();
    final double height = (screen.height * 0.86).clamp(420.0, 720.0).toDouble();
    return Dialog(
      insetPadding: const EdgeInsets.all(24),
      child: SizedBox(
        width: width,
        height: height,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
              child: Text(
                widget.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            Expanded(
              child: Stack(
                children: <Widget>[
                  InAppWebView(
                    initialSettings: InAppWebViewSettings(
                      javaScriptEnabled: true,
                      supportZoom: false,
                    ),
                    initialUrlRequest: URLRequest(url: WebUri(widget.url)),
                    onLoadStop: (controller, url) {
                      if (mounted && _loading) {
                        setState(() => _loading = false);
                      }
                    },
                    onReceivedError: (controller, request, error) {
                      if (mounted && _loading) {
                        setState(() => _loading = false);
                      }
                    },
                  ),
                  if (_loading)
                    const Center(child: CircularProgressIndicator()),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: <Widget>[
                  FilledButton(
                    onPressed: () => Navigator.of(context).maybePop(),
                    child: const Text('关闭'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
