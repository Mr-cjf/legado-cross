/// 书源 JS 宿主里「响应结果对象」的只读结果绑定器。
///
/// 契约（当前实现策略，非上游源码复制；与 Legado `Response` 的差异在此记录）：
/// - 只为**已由 [SourceResponse] 过滤、校验过**的响应构造纯读视图，JS 侧只有
///   三个成员：`body()`、`header(name)`、`code()`；不提供 `headers` 映射、
///   `url`、`request`、`cookies` 等任何原始对象或续接网络能力的成员。
/// - 构造期一次性复制：正文（按字符上限截断，保留 UTF-16 代理对完整）、
///   状态码、白名单响应头。不保留 [SourceResponse]、其 `headers` 原始映射、
///   `setCookieHeaders`、`bodyBytes` 或请求对象的引用；构造后修改入参不影响
///   视图，视图中也没有通往它们的路径。
/// - 响应头采用**白名单**（[jsResponsePublicHeaderNames]）而非黑名单：只有逐条
///   列出的公开头可读，`cookie` / `set-cookie` / `authorization` /
///   `proxy-authorization` / `www-authenticate` / `x-api-key` 等凭据头以及任意
///   未列举的私有头一律不可见，`header(name)` 对它们返回 null。
/// - `header(name)` 大小写不敏感、名字限长 [jsResponseMaxHeaderNameChars]；
///   值限长 [jsResponseMaxHeaderValueChars] 且不得含控制字符（含 CR/LF），否则
///   该头在构造期即被剔除（防响应头注入，不进入快照）。
/// - 三个成员以 `writable: false, configurable: false, enumerable: true` 定义，
///   运行期不能替换或删除；不注入任何其它属性，也不做 `for..in` 反射。
/// - 无副作用：成员只返回新构造的标量 [JSValue]，不写宿主状态、不发 IO、
///   不记账；同一视图重复调用结果一致。
/// - 不改既有 `java.ajax(url)` 的文本语义：本对象只在调用方显式需要结构化
///   响应时使用，`ajax` 仍返回纯文本。
/// - 拒绝路径只回传脱敏诊断 `(错误码, 固定成员名)`，不含 URL、头名、头值、
///   正文片段或底层异常文本。
library;

import 'package:js_interpreter/js_interpreter.dart';

import '../contracts/rule_engine.dart';
import '../contracts/source_http_client.dart';

/// 响应头名最大字符数；超长名字视为不可公开。
const int jsResponseMaxHeaderNameChars = 64;

/// 单个响应头值最大字符数；超长值不进入快照。
const int jsResponseMaxHeaderValueChars = 4096;

/// 正文默认字符上限（与 `java.connect` 的文本上限同一量级）。
const int jsResponseDefaultMaxBodyChars = 2 * 1024 * 1024;

/// 明确允许公开的响应头（小写，逐条列举；不做前缀或通配匹配）。
///
/// 只包含传输/缓存/内容元数据类头，不含任何凭据、会话或服务端实现细节头。
const Set<String> jsResponsePublicHeaderNames = <String>{
  'accept-ranges',
  'age',
  'allow',
  'cache-control',
  'content-disposition',
  'content-encoding',
  'content-language',
  'content-length',
  'content-range',
  'content-type',
  'date',
  'expires',
  'last-modified',
  'pragma',
  'retry-after',
  'vary',
};

/// 拒绝诊断里固定使用的成员名（不含任何头名、URL 或取值片段）。
const String _memberResponse = 'response';
const String _memberHeader = 'header';

/// `header(name)` 实参非法（既非字符串也不是 this 绑定对象）的哨兵。
const Object _invalidHeaderArg = Object();

/// 已被过滤的响应的只读视图；JS 侧成员为 `body()` / `header(name)` / `code()`。
class JsSourceResponse {
  JsSourceResponse._(
    this._body,
    this._statusCode,
    Map<String, String> publicHeaders,
  ) : _publicHeaders = Map<String, String>.unmodifiable(publicHeaders);

  /// 从响应快照构造只读视图；响应不可公开时返回 null 并回传脱敏诊断。
  ///
  /// [maxBodyChars] 为正文最大字符数（超过则截断，不报错）；
  /// [onDenied] 只收到 `(错误码, 固定成员名)`，成员名为 `response` / `header`。
  static JsSourceResponse? fromResponse(
    SourceResponse response, {
    int maxBodyChars = jsResponseDefaultMaxBodyChars,
    void Function(String code, String member)? onDenied,
  }) {
    if (maxBodyChars <= 0) {
      throw ArgumentError.value(maxBodyChars, 'maxBodyChars', '必须大于 0');
    }
    if (!_isPublishableResponse(response)) {
      _reportDenied(onDenied, RuleDiagnosticCode.jsException, _memberResponse);
      return null;
    }
    return JsSourceResponse._(
      _truncateBody(response.body, maxBodyChars),
      response.statusCode,
      sanitizePublicHeaders(response.headers, onDenied: onDenied),
    );
  }

  /// 构造期过滤：白名单 + 名字/值长度与控制字符校验，返回全新映射。
  ///
  /// 不修改入参、不保留入参引用；未列举的头静默剔除，非法头值按
  /// `E_JS_EXCEPTION` 上报（成员名固定 `header`，不含头名）。
  ///
  /// `java.connect` 的响应头同样走本白名单（见 `JsHttpBridge`），因此两个
  /// 通道的可读响应头集合始终一致，未列举的自定义头（如会话类令牌头）不可见。
  static Map<String, String> sanitizePublicHeaders(
    Map<String, String> headers, {
    void Function(String code, String member)? onDenied,
  }) {
    final sanitized = <String, String>{};
    for (final entry in headers.entries) {
      final name = _normalizeHeaderName(entry.key);
      if (name.isEmpty || !jsResponsePublicHeaderNames.contains(name)) {
        continue;
      }
      // 同名（大小写不同）只保留首个，避免歧义覆盖。
      if (sanitized.containsKey(name)) continue;
      final value = entry.value;
      if (!_isSafeHeaderValue(value)) {
        _reportDenied(onDenied, RuleDiagnosticCode.jsException, _memberHeader);
        continue;
      }
      sanitized[name] = value;
    }
    return sanitized;
  }

  final String _body;
  final int _statusCode;
  final Map<String, String> _publicHeaders;

  /// 正文（已按构造上限截断）。
  String get body => _body;

  /// HTTP 状态码。
  int get statusCode => _statusCode;

  /// 构造期已过滤的公开响应头数量（不含非白名单头）。
  int get publicHeaderCount => _publicHeaders.length;

  /// 不区分大小写读取白名单响应头；非白名单/缺失/非法名字返回 null。
  String? header(String name) {
    final normalized = _normalizeHeaderName(name);
    if (normalized.isEmpty) return null;
    return _publicHeaders[normalized];
  }

  /// 构造 JS 可直接调用的只读对象：`body()` / `header(name)` / `code()`。
  JSObject toJsValue({void Function(String code, String member)? onDenied}) {
    final object = JSValueFactory.object();
    _defineMethod(
      object,
      'body',
      expectedArgs: 0,
      impl: (List<JSValue> _) => JSValueFactory.string(_body),
    );
    _defineMethod(
      object,
      'header',
      expectedArgs: 1,
      impl: (List<JSValue> args) => _headerFromArgs(args, onDenied),
    );
    _defineMethod(
      object,
      'code',
      expectedArgs: 0,
      impl: (List<JSValue> _) => JSValueFactory.number(_statusCode),
    );
    return object;
  }

  JSValue _headerFromArgs(
    List<JSValue> args,
    void Function(String code, String member)? onDenied,
  ) {
    final parsed = _headerNameArg(args);
    if (identical(parsed, _invalidHeaderArg)) {
      _reportDenied(onDenied, RuleDiagnosticCode.jsException, _memberHeader);
      return JSValueFactory.nullValue();
    }
    if (parsed is! String) return JSValueFactory.nullValue();
    final value = header(parsed);
    if (value == null) {
      _reportDenied(
        onDenied,
        RuleDiagnosticCode.memberUnsupported,
        _memberHeader,
      );
      return JSValueFactory.nullValue();
    }
    return JSValueFactory.string(value);
  }

  /// 以不可覆写、不可删除、可枚举的方式定义成员方法。
  static void _defineMethod(
    JSObject object,
    String name, {
    required int expectedArgs,
    required NativeFunction impl,
  }) {
    object.defineProperty(
      name,
      PropertyDescriptor(
        value: JSNativeFunction(
          functionName: name,
          expectedArgs: expectedArgs,
          nativeImpl: impl,
        ),
        writable: false,
        enumerable: true,
        configurable: false,
      ),
    );
  }
}

/// 便捷入口：把已过滤响应转换为 JS 只读对象；不可公开时返回 null。
///
/// 成员名与 [JsSourceResponse.toJsValue] 一致：`body()` / `header(name)` / `code()`。
JSValue? buildJsSourceResponseObject(
  SourceResponse response, {
  int maxBodyChars = jsResponseDefaultMaxBodyChars,
  void Function(String code, String member)? onDenied,
}) {
  final view = JsSourceResponse.fromResponse(
    response,
    maxBodyChars: maxBodyChars,
    onDenied: onDenied,
  );
  if (view == null) return null;
  return view.toJsValue(onDenied: onDenied);
}

/// 响应是否可安全公开：状态码在 100–599，且最终 URL 为同源可解析的 HTTP(S)
/// 地址、不含 userinfo 与控制字符。无法确认安全时一律拒绝。
bool _isPublishableResponse(SourceResponse response) {
  final status = response.statusCode;
  if (status < 100 || status > 599) return false;
  final uri = Uri.tryParse(response.url);
  if (uri == null || uri.userInfo.isNotEmpty || uri.host.isEmpty) return false;
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') return false;
  if (_containsControlChars(response.url)) return false;
  return true;
}

/// 头名规范化：去首尾空白、转小写；含控制字符或超长时返回空串（视为不匹配）。
String _normalizeHeaderName(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty || trimmed.length > jsResponseMaxHeaderNameChars) {
    return '';
  }
  if (_containsControlChars(trimmed)) return '';
  return trimmed.toLowerCase();
}

/// 头值是否可公开：长度受限且不含控制字符（允许横向制表符）。
bool _isSafeHeaderValue(String value) {
  if (value.length > jsResponseMaxHeaderValueChars) return false;
  for (var i = 0; i < value.length; i++) {
    final unit = value.codeUnitAt(i);
    if (unit == 0x09) continue;
    if (unit < 0x20 || unit == 0x7f) return false;
  }
  return true;
}

bool _containsControlChars(String value) {
  for (var i = 0; i < value.length; i++) {
    final unit = value.codeUnitAt(i);
    if (unit < 0x20 || unit == 0x7f) return true;
  }
  return false;
}

/// 解析 `header(name)` 实参：无实参返回 null；非字符串非对象实参返回哨兵。
///
/// 遍历时跳过对象实参，兼容解释器可能前置的 this 绑定；因此 `header(123)`
/// 记为非法，而 `header('Content-Type')` 正常解析。
Object? _headerNameArg(List<JSValue> args) {
  for (final arg in args) {
    if (arg is JSString) return arg.value;
    if (arg is JSObject) continue;
    return _invalidHeaderArg;
  }
  return null;
}

/// 按字符上限截断正文，避免切断 UTF-16 代理对留下孤立码元。
String _truncateBody(String body, int maxChars) {
  if (body.length <= maxChars) return body;
  var end = maxChars;
  if (end > 0) {
    final unit = body.codeUnitAt(end - 1);
    if (unit >= 0xD800 && unit <= 0xDBFF) end -= 1;
  }
  return body.substring(0, end);
}

void _reportDenied(
  void Function(String code, String member)? onDenied,
  String code,
  String member,
) {
  if (onDenied == null) return;
  try {
    onDenied(code, member);
  } catch (_) {
    // 诊断回调异常不影响调用方取值。
  }
}
