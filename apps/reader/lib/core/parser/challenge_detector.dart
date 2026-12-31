/// 书源挑战页（人机验证 / 反爬挑战页）识别（纯函数，无 IO、无网络）。
///
/// 只读取 [SourceResponse] 的状态码、体积、少量响应头、`<title>` 与正文指纹，
/// 不读取 `setCookieHeaders`，也不发起任何请求。识别结果只暴露固定信号枚举名
/// （[ChallengeHit.signal]），不携带响应正文与标题原文，可直接进日志。
library;

import 'dart:convert';

import '../contracts/source_http_client.dart';

/// 允许判为挑战页的最大响应体积（32 KiB）。
///
/// 真实的 Cloudflare / 人机验证页都很小；超过该体积的响应一律按正常业务页
/// 处理，即使正文里出现指纹字样也不判挑战，避免误伤大页面。
const int maxChallengeBodyBytes = 32 * 1024;

/// 允许判为挑战页的状态码白名单。
///
/// `200` 只靠强信号判挑战（中文弱词在 200 时永不参与）；`403` / `429` / `503`
/// 可凭强信号或中文弱词判挑战。
const Set<int> challengeStatusWhitelist = <int>{200, 403, 429, 503};

/// 挑战页命中结果。
///
/// 只保存「是否命中」与固定信号枚举名（见 [knownSignals]），不保存响应正文、
/// 标题原文或响应头取值，因此可以安全地写进日志或诊断。
class ChallengeHit {
  const ChallengeHit._(this.isChallenge, this.signal);

  /// 未命中挑战。
  static const ChallengeHit none = ChallengeHit._(false, '');

  /// 是否命中挑战页。
  final bool isChallenge;

  /// 命中的固定信号枚举名；未命中时为空串。取值见 [knownSignals]。
  final String signal;

  /// 强信号：响应头 `cf-mitigated` 非空。
  static const String signalHeaderCfMitigated = 'header_cf_mitigated';

  /// 强信号：响应头 `cf-chl-out` 非空。
  static const String signalHeaderCfChlOut = 'header_cf_chl_out';

  /// 强信号：`<title>` 精确匹配挑战页标题。
  static const String signalTitle = 'title';

  /// 强信号：正文含 `__cf_chl_`。
  static const String signalBodyCfChl = 'body_cf_chl';

  /// 强信号：正文含 `challenge-platform`。
  static const String signalBodyChallengePlatform = 'body_challenge_platform';

  /// 强信号：正文含 `cf-browser-verification`。
  static const String signalBodyCfBrowser = 'body_cf_browser';

  /// 弱信号：非 2xx 响应正文含中文验证弱词。
  static const String signalWeakCn = 'weak_cn';

  /// 全部固定信号枚举值（不含未命中时的空串）。
  static const Set<String> knownSignals = <String>{
    signalHeaderCfMitigated,
    signalHeaderCfChlOut,
    signalTitle,
    signalBodyCfChl,
    signalBodyChallengePlatform,
    signalBodyCfBrowser,
    signalWeakCn,
  };

  @override
  String toString() =>
      isChallenge ? 'ChallengeHit($signal)' : 'ChallengeHit.none';
}

/// 挑战页标题精确匹配集合（比较前先 trim 并转小写）。
const Set<String> _challengeTitles = <String>{
  'just a moment...',
  'attention required!',
  '安全验证',
};

/// 非 2xx 时才参与判定的中文验证弱词。
const List<String> _weakChineseWords = <String>['安全验证', '人机验证', '滑动验证', '点击验证'];

/// 首个 `<title>` 的内容（内容上限 512 字符，忽略大小写）。
final RegExp _titlePattern = RegExp(
  r'<title[^>]*>([\s\S]{0,512}?)</title>',
  caseSensitive: false,
);

/// 判定 [response] 是否为挑战页。
///
/// 判据为 AND 组合，全部通过才可能判挑战：
/// 1. 体积：`response.bodyBytes?.length ?? utf8.encode(response.body).length`
///    不超过 [maxChallengeBodyBytes]（32 KiB），超过直接返回
///    [ChallengeHit.none]；
/// 2. 状态码：属于 [challengeStatusWhitelist]（200 / 403 / 429 / 503），
///    否则返回 [ChallengeHit.none]；
/// 3. 强信号（任一命中即判挑战，按下面的先后顺序取第一个）：
///    - 响应头 `cf-mitigated` 或 `cf-chl-out` 非空；
///    - 首个 `<title>` 内容 trim 后转小写，精确等于 `just a moment...`、
///      `attention required!` 或 `安全验证`；
///    - 正文含 `__cf_chl_`、`challenge-platform` 或 `cf-browser-verification`；
/// 4. 中文弱词（`安全验证` / `人机验证` / `滑动验证` / `点击验证`）只在状态码
///    非 2xx（403 / 429 / 503）时参与判定，命中时信号为
///    [ChallengeHit.signalWeakCn]；`200` 响应只含弱词永不判挑战；
/// 5. 其余情况返回 [ChallengeHit.none]。
///
/// 不读取 `setCookieHeaders`，无 IO、无网络。
ChallengeHit detectChallenge(SourceResponse response) {
  final bodyLength =
      response.bodyBytes?.length ?? utf8.encode(response.body).length;
  if (bodyLength > maxChallengeBodyBytes) return ChallengeHit.none;
  if (!challengeStatusWhitelist.contains(response.statusCode)) {
    return ChallengeHit.none;
  }

  final headerSignal = _headerSignal(response);
  if (headerSignal != null) return ChallengeHit._(true, headerSignal);

  final titleSignal = _titleSignal(response.body);
  if (titleSignal != null) return ChallengeHit._(true, titleSignal);

  final bodySignal = _bodySignal(response.body);
  if (bodySignal != null) return ChallengeHit._(true, bodySignal);

  // 中文弱词只在非 2xx 时参与：`200` 正文里出现「安全验证」「人机验证」
  // 等字样不能说明是挑战页（正常页面也会写），永不判挑战。
  if (!response.isSuccess && _containsWeakChineseWord(response.body)) {
    return const ChallengeHit._(true, ChallengeHit.signalWeakCn);
  }
  return ChallengeHit.none;
}

String? _headerSignal(SourceResponse response) {
  if (_hasNonEmptyHeader(response, 'cf-mitigated')) {
    return ChallengeHit.signalHeaderCfMitigated;
  }
  if (_hasNonEmptyHeader(response, 'cf-chl-out')) {
    return ChallengeHit.signalHeaderCfChlOut;
  }
  return null;
}

bool _hasNonEmptyHeader(SourceResponse response, String name) {
  final value = response.header(name);
  return value != null && value.trim().isNotEmpty;
}

String? _titleSignal(String body) {
  final match = _titlePattern.firstMatch(body);
  if (match == null) return null;
  final title = match.group(1)?.trim().toLowerCase();
  if (title == null || title.isEmpty) return null;
  return _challengeTitles.contains(title) ? ChallengeHit.signalTitle : null;
}

String? _bodySignal(String body) {
  if (body.contains('__cf_chl_')) return ChallengeHit.signalBodyCfChl;
  if (body.contains('challenge-platform')) {
    return ChallengeHit.signalBodyChallengePlatform;
  }
  if (body.contains('cf-browser-verification')) {
    return ChallengeHit.signalBodyCfBrowser;
  }
  return null;
}

bool _containsWeakChineseWord(String body) {
  for (final word in _weakChineseWords) {
    if (body.contains(word)) return true;
  }
  return false;
}
