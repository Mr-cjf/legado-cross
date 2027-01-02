import '../services/http_log_sanitizer.dart';
import 'app_logger.dart';
import 'log_event.dart';

/// 本地诊断日志的独立文本脱敏防线（事件契约第 9 节）。
///
/// 字段白名单为主：事件只能经强类型工厂构造（[LogEvent]），当前
/// `schemaVersion = 1` 没有自由文本字段，合法事件不含 `***`。本类提供：
/// - [sanitize]：按契约第 3、4、8 节白名单重建并严格校验事件；
/// - [sanitizeFields] / [trySanitizeFields]：外部 map 的严格白名单入口
///   （未知/禁止键、非法枚举/格式、旧 `schemaVersion` 整条拒绝）；
/// - [sanitizeText]：文本兜底通道，顺序为
///   `HttpLogSanitizer.truncateUtf8(上限×4)` → `redactBody` → `sanitizeUrl`
///   → 本模块补充规则 → 末尾 `truncateUtf8(上限)`；命中片段统一替换为
///   `***`，不做哈希、不保留前后缀。
class LogSanitizer implements LogEventSanitizer {
  /// 无状态实例（可 `const`）。
  const LogSanitizer();

  /// 共享实例。
  static const LogSanitizer instance = LogSanitizer();

  /// 文本兜底通道的单条输出上限（UTF-8 字节，含截断标记），与 JSONL 单行上限一致。
  static const int maxTextBytes = logMaxLineBytes;

  /// 脱敏前先截断到 `maxTextBytes × 4` 的预算（与 `http_log_entry.dart:27-38`
  /// 的 `_sanitizeError` 同序，正则只扫描有界前缀）。
  static const int preScanMultiplier = 4;

  static final RegExp _urlPattern = RegExp(
    r'''[A-Za-z][A-Za-z0-9+.\-]*://[^\s"'<>]+''',
  );
  static final RegExp _windowsPathPattern = RegExp(
    r'''[A-Za-z]:[\\/][^\s"'<>|]*''',
  );
  static final RegExp _unixPathPattern = RegExp(
    r'''/(?:[^\s"'<>/]+/)*[^\s"'<>/]*''',
  );
  static final RegExp _bearerPattern = RegExp(
    r'''Bearer\s+[A-Za-z0-9._~+/=\-]+''',
    caseSensitive: false,
  );
  static final RegExp _jwtPattern = RegExp(
    r'''eyJ[A-Za-z0-9_\-]*\.[A-Za-z0-9_\-]+\.[A-Za-z0-9_\-]+''',
  );
  static final RegExp _userInfoPattern = RegExp(
    r'''[A-Za-z0-9._%+\-]+:[^\s@:/]+@[^\s"'<>]+''',
  );
  static final RegExp _emailPattern = RegExp(
    r'''[A-Za-z0-9._%+\-]+@[A-Za-z0-9\-]+(?:\.[A-Za-z0-9\-]+)+''',
  );
  static final RegExp _phonePattern = RegExp(r'1[3-9]\d{9}');

  /// 白名单重建并校验事件（契约第 8 节）：未知/不允许的键、缺失必填、非法
  /// 枚举/格式、`schemaVersion != 1` 抛 [LogValidationException]（整条拒绝，
  /// 异常只含固定原因码，不含原始值）；`durationMs`/`retryCount` 越界按契约截断。
  ///
  /// 当前事件字段全为枚举/有界数值/格式 ID，文本脱敏不作用于这些字段
  /// （脱敏会破坏格式，等价于拒写）。本方法不修改传入的 map。
  LogEvent sanitizeFields(Map<String, Object?> raw) => LogEvent.fromJson(raw);

  /// [sanitizeFields] 的宽容包装：非法输入返回 null，不抛出。
  LogEvent? trySanitizeFields(Object? raw) => LogEvent.tryFromJson(raw);

  /// 接口实现：返回按白名单重建的事件；不得向调用方抛错。
  ///
  /// [LogEvent] 只能经校验工厂构造，字段均为枚举/有界数值/格式 ID，不含自由
  /// 文本，因此重建结果与原事件等价。重建失败（不可达的防御分支）时返回原
  /// 事件，保证不抛错且不引入自由文本。
  @override
  LogEvent sanitize(LogEvent event) {
    try {
      return LogEvent.fromJson(event.toJson());
    } on Object {
      return event;
    }
  }

  /// 文本兜底脱敏（契约第 9 节）。
  ///
  /// 顺序：`truncateUtf8(text, maxBytes × 4)` → `redactBody` → `sanitizeUrl`
  /// → 补充识别（URL/路径/用户信息/Bearer/JWT/邮箱/手机号）→
  /// `truncateUtf8(result, maxBytes)`。输出 UTF-8 字节数 ≤ [maxBytes]（含
  /// `HttpLogSanitizer` 的截断标记）；`maxBytes <= 0` 返回空串。
  String sanitizeText(String text, {int maxBytes = maxTextBytes}) {
    if (maxBytes <= 0) return '';
    final bounded = HttpLogSanitizer.truncateUtf8(
      text,
      maxBytes * preScanMultiplier,
    );
    final redacted = HttpLogSanitizer.sanitizeUrl(
      HttpLogSanitizer.redactBody(bounded),
    );
    return HttpLogSanitizer.truncateUtf8(
      _redactSupplementary(redacted),
      maxBytes,
    );
  }

  static String _redactSupplementary(String text) {
    var result = _replaceAll(text, _urlPattern, (match, source) => true);
    result = _replaceAll(
      result,
      _windowsPathPattern,
      (match, source) =>
          match.start == 0 || !_isAsciiWord(source.codeUnitAt(match.start - 1)),
    );
    result = _replaceAll(
      result,
      _unixPathPattern,
      (match, source) =>
          match[0]!.length > 1 &&
          (match.start == 0 ||
              !_isPathBoundaryChar(source.codeUnitAt(match.start - 1))),
    );
    result = _replaceAll(result, _bearerPattern, (match, source) => true);
    result = _replaceAll(result, _jwtPattern, (match, source) => true);
    result = _replaceAll(result, _userInfoPattern, (match, source) => true);
    result = _replaceAll(result, _emailPattern, (match, source) => true);
    result = _replaceAll(
      result,
      _phonePattern,
      (match, source) =>
          (match.start == 0 ||
              !_isAsciiDigit(source.codeUnitAt(match.start - 1))) &&
          (match.end == source.length ||
              !_isAsciiDigit(source.codeUnitAt(match.end))),
    );
    return result;
  }

  /// 运行时日志轻量脱敏（用于 DSH 运行日志等需要排障地址/包路径的场景）。
  ///
  /// 与 [sanitizeText] 的区别：**保留**协议、主机、端口与文件路径，仅：
  /// - 把 URL 的 userinfo 替换为 `***`（保留 `@host:port/path`）；
  /// - 把 URL 查询串与片段的每个 `key=value` 值替换为 `***`（保留参数名）；
  /// - 经 [HttpLogSanitizer.redactBody] 处理 JSON 字段、`key=value`、`key: value`
  ///   形式的敏感字段（token/secret/password/apiKey 等）；
  /// - 擦除 Bearer 令牌、JWT 与邮箱。
  ///
  /// 输出 UTF-8 字节数 ≤ [maxBytes]。敏感内容优先于排障可读性：不用于诊断包
  /// 等可外发的整段文本，那些场景使用 [sanitizeText]。
  String sanitizeRuntimeText(String text, {int maxBytes = maxTextBytes}) {
    if (maxBytes <= 0) return '';
    final bounded = HttpLogSanitizer.truncateUtf8(
      text,
      maxBytes * preScanMultiplier,
    );
    var result = _redactUrls(bounded);
    result = HttpLogSanitizer.redactBody(result);
    result = _redactSupplementaryLite(result);
    return HttpLogSanitizer.truncateUtf8(result, maxBytes);
  }

  /// 处理文本中的每个 URL：userinfo 与查询/片段值脱敏，其余原样保留。
  static String _redactUrls(String text) =>
      text.replaceAllMapped(_urlPattern, (match) => _redactOneUrl(match[0]!));

  static String _redactOneUrl(String url) {
    final hash = url.indexOf('#');
    final head = hash < 0 ? url : url.substring(0, hash);
    final fragment = hash < 0 ? null : url.substring(hash + 1);
    final question = head.indexOf('?');
    final base = question < 0 ? head : head.substring(0, question);
    final query = question < 0 ? null : head.substring(question + 1);
    final scheme = base.indexOf('://');
    final authorityStart = scheme < 0 ? 0 : scheme + 3;
    final slash = base.indexOf('/', authorityStart);
    final authorityEnd = slash < 0 ? base.length : slash;
    final authority = base.substring(authorityStart, authorityEnd);
    final at = authority.lastIndexOf('@');
    final cleanAuthority = at < 0
        ? authority
        : '${HttpLogSanitizer.redacted}${authority.substring(at)}';
    final out = StringBuffer()
      ..write(base.substring(0, authorityStart))
      ..write(cleanAuthority)
      ..write(base.substring(authorityEnd));
    if (query != null) {
      out
        ..write('?')
        ..write(_redactPairs(query));
    }
    if (fragment != null) {
      out
        ..write('#')
        ..write(_redactPairs(fragment));
    }
    return out.toString();
  }

  /// 把 `a=b&c=d` 形式的每个值替换为 `***`，保留参数名与分隔符。
  static String _redactPairs(String raw) {
    if (raw.isEmpty) return raw;
    return raw.split('&').map((pair) {
      final eq = pair.indexOf('=');
      if (eq < 0) return pair;
      return '${pair.substring(0, eq)}=${HttpLogSanitizer.redacted}';
    }).join('&');
  }

  /// 轻量补充规则：仅 Bearer/JWT/邮箱，不替换整条 URL 与路径。
  static String _redactSupplementaryLite(String text) {
    var result = _replaceAll(text, _bearerPattern, (match, source) => true);
    result = _replaceAll(result, _jwtPattern, (match, source) => true);
    result = _replaceAll(result, _emailPattern, (match, source) => true);
    return result;
  }

  static String _replaceAll(
    String text,
    RegExp pattern,
    bool Function(Match match, String source) shouldRedact,
  ) {
    return text.replaceAllMapped(pattern, (match) {
      if (!shouldRedact(match, text)) return match[0]!;
      return HttpLogSanitizer.redacted;
    });
  }

  static bool _isAsciiDigit(int unit) => unit >= 0x30 && unit <= 0x39;

  static bool _isAsciiWord(int unit) =>
      _isAsciiDigit(unit) ||
      (unit >= 0x41 && unit <= 0x5A) ||
      (unit >= 0x61 && unit <= 0x7A) ||
      unit == 0x5F;

  static bool _isPathBoundaryChar(int unit) {
    if (_isAsciiWord(unit)) return true;
    return unit == 0x2E || // .
        unit == 0x3A || // :
        unit == 0x2D || // -
        unit == 0x2F || // /
        unit == 0x5C; // \
  }
}
