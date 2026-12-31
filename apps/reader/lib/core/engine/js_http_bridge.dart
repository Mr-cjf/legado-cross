import 'dart:async';
import 'dart:convert';
import 'dart:io' show InternetAddress, InternetAddressType;

import 'package:js_interpreter/js_interpreter.dart';

import '../contracts/rule_engine.dart';
import '../contracts/source_http_client.dart';
import 'js_async_host.dart';
import 'js_source_response.dart';

/// 可注入的主机解析器：返回目标主机的全部 IP 字面量地址。
///
/// 默认使用 [InternetAddress.lookup]；离线测试或自定义网络环境可注入。
/// 解析结果为空、无法解析或任一地址不是公网地址时，桥会明确拒绝请求。
typedef JsHttpHostResolver = Future<List<String>> Function(String host);

/// 独立 JS HTTP 适配器：同源校验、网络目的地校验、限长、超时与脱敏。
///
/// 通过 [JsHttpBridge.forClient] 构造的真实客户端路径执行以下策略：
/// - 仅允许与 [baseUri] 同源的普通 GET，禁止 URL userinfo；
/// - 目标主机必须是公网地址：IP 字面量做静态校验，域名在发送前解析并校验
///   全部解析地址，任一地址非公网即拒绝；解析出的全部公网地址去重后通过
///   [SourceRequest.dnsIps] 交给连接层轮换（避免连接阶段重新解析造成 DNS
///   重绑定），Host 头与 TLS 证书校验仍使用原域名；
/// - 底层强制 `followRedirects: false`，重定向由桥接层逐跳处理：仅
///   301/302/303/307/308 且带合法 `Location` 时跟随（最多 5 跳）；每跳重新
///   做同源、全 DNS 公网与 IP 固定校验，共用同一超时与请求预算；循环、304、
///   无 Location、跨协议/主机/端口、userinfo 与私网跳转一律拒绝；
/// - 不设置代理；所有入口（`ajax` / `connect` / `get` / `post`）继承书源
///   静态请求头（[RuleContext.sourceHeaders]），与允许白名单取交集：白名单
///   之外的项（含 Accept-Encoding、Referer）、敏感头（Cookie、Authorization、
///   Proxy-* 等）与非法值（控制字符/超长）静默剔除，绝不外发；`get` /
///   `post` 的显式请求头仍按白名单校验（敏感头与非法头直接拒绝）并大小写
///   不敏感覆盖同名书源头；
/// - 书源 `enabledCookieJar` 开关透传到每一跳 [SourceRequest]：`true` 时由
///   客户端保存响应 `Set-Cookie`，`false` 时不保存但仍附带已有 Cookie；
///   connect 与 `get` / `post` 共用同一份响应头白名单
///   （[jsResponsePublicHeaderNames]），白名单之外的自定义头（含
///   `X-Session-Token` 一类会话头）一律不回显；
/// - `get` / `post` 返回由 [buildJsSourceResponseObject] 构造的只读响应对象
///   （JS 侧仅 `body()` / `header(name)` / `code()`），构造发生在来源校验、
///   白名单头过滤与限额检查之后；`ajax` 仍返回正文文本，`connect` 返回既有
///   脱敏字段（`url` / `statusCode` / `body` / `headers` / `contentType` /
///   `charset`）并额外补齐 `getBody()` / `code()` / `isSuccessful()` /
///   `toString()` 方法（见 [_describe]）；
/// - `post` 只接受显式传入的 UTF-8 文本请求体且大小有界，不猜测内容类型、
///   不做隐式 JSON 编码；旧式注入（只有 GET 通道）下 `post` 明确拒绝，绝不
///   静默退化成 GET；
/// - 限制单次超时、响应字节数与每次求值的请求次数；
/// - 单次请求使用单调时钟截止时间：DNS 解析、发出前、发送阶段共用同一份
///   预算，解析或取消导致的迟到请求不会再发出；[close] 可拒绝尚未开始的 IO；
/// - HTTPS 仍由注入客户端按 URL 原域名完成证书与主机名校验（含固定 IP 场景），
///   本桥不关闭证书校验。
class JsHttpBridge {
  JsHttpBridge({
    required this.baseUri,
    required this.request,
    this.timeout = defaultTimeout,
  }) : sourceKey = '',
       maxRequestsPerEvaluation = defaultMaxRequestsPerEvaluation,
       maxResponseBytes = defaultMaxResponseBytes,
       _enforcePublicNetwork = false,
       _sourceHeaders = const <String, String>{} {
    _validateBaseUri(baseUri, requirePublicHost: false);
    // 旧式注入只有 `(Uri) => SourceResponse` 的 GET 通道：显式限定为无请求
    // 头、无请求体的 GET，其余形态一律拒绝，不静默改造请求。
    _transmit = _legacyTransmit(request);
  }

  JsHttpBridge._({
    required this.baseUri,
    required this.request,
    required this.sourceKey,
    required this.timeout,
    required this.maxRequestsPerEvaluation,
    required this.maxResponseBytes,
    required Future<SourceResponse> Function(Uri, _BridgeRequest) transmit,
    required bool enforcePublicNetwork,
    required Map<String, String> sourceHeaders,
  }) : _enforcePublicNetwork = enforcePublicNetwork,
       _sourceHeaders = _sanitizeSourceHeaders(sourceHeaders) {
    _validateBaseUri(baseUri, requirePublicHost: enforcePublicNetwork);
    _transmit = transmit;
  }

  /// 真实客户端工厂：用 [SourceRequest] 与 [SourceHttpClient.send] 发送请求。
  ///
  /// 每个实例对应一次求值，请求计数在实例内累计。HTTPS 服务器身份校验由
  /// 注入客户端保持：固定公网 IP 时 URL 与 TLS 主机名仍为原域名。
  factory JsHttpBridge.forClient({
    required SourceHttpClient client,
    required Uri baseUri,
    required String sourceKey,
    Duration timeout = defaultTimeout,
    int maxRequestsPerEvaluation = defaultMaxRequestsPerEvaluation,
    int maxResponseBytes = defaultMaxResponseBytes,
    JsHttpHostResolver? hostResolver,
    Map<String, String> sourceHeaders = const <String, String>{},
    bool enabledCookieJar = false,
  }) {
    _validateBaseUri(baseUri, requirePublicHost: true);
    if (timeout <= Duration.zero ||
        maxRequestsPerEvaluation <= 0 ||
        maxResponseBytes <= 0) {
      throw const JsHttpBridgeException('invalid_request');
    }
    final sender = _ClientSender(
      client: client,
      baseUri: baseUri,
      timeout: timeout,
      maxResponseBytes: maxResponseBytes,
      hostResolver: hostResolver ?? _defaultResolveHost,
      enabledCookieJar: enabledCookieJar,
    );
    final bridge = JsHttpBridge._(
      baseUri: baseUri,
      request: (Uri target) =>
          sender.send(target, const _BridgeRequest(method: 'GET')),
      transmit: sender.send,
      sourceKey: sourceKey,
      timeout: timeout,
      maxRequestsPerEvaluation: maxRequestsPerEvaluation,
      maxResponseBytes: maxResponseBytes,
      enforcePublicNetwork: true,
      sourceHeaders: sourceHeaders,
    );
    // 每次跟随重定向前预留一次请求预算，并检查取消状态。
    sender.beforeRedirectHop = () {
      if (bridge._closed) {
        throw const JsHttpBridgeException('cancelled');
      }
      if (bridge._requestsUsed >= bridge.maxRequestsPerEvaluation) {
        throw const JsHttpBridgeException('request_limit');
      }
      bridge._requestsUsed++;
    };
    bridge._onClose = sender.cancel;
    return bridge;
  }

  final Uri baseUri;
  final Future<SourceResponse> Function(Uri) request;
  final Duration timeout;

  /// 内部书源标识；仅用于调用方关联，不进入请求或错误文案。
  final String sourceKey;

  /// 单次求值允许发起的最大请求数。
  final int maxRequestsPerEvaluation;

  /// 响应体最大字节数（UTF-8 与 bodyBytes 同时校验）。
  final int maxResponseBytes;

  final bool _enforcePublicNetwork;

  /// 书源静态请求头（已与白名单取交集、小写键）；每次请求都会附带。
  final Map<String, String> _sourceHeaders;

  /// 受限传输入口：请求方法、白名单请求头与有界文本请求体都由本桥校验后
  /// 传入；[JsHttpBridge] 旧式构造退化为仅 GET 的注入通道。
  late final Future<SourceResponse> Function(Uri, _BridgeRequest) _transmit;

  /// 求值结束时的内部取消入口；仅 [JsHttpBridge.forClient] 注入。
  void Function()? _onClose;
  int _requestsUsed = 0;
  bool _closed = false;

  static const Duration defaultTimeout = Duration(seconds: 20);
  static const int defaultMaxRequestsPerEvaluation = 32;
  static const int defaultMaxResponseBytes = 2 * 1024 * 1024;
  static const int maxUrlLength = 8192;
  static const int maxOutputChars = 2 * 1024 * 1024;

  /// 文本请求体上限（UTF-8 字节）：超出即拒绝，不截断、不重发。
  static const int maxRequestBodyBytes = 256 * 1024;

  /// 单次请求允许携带的白名单请求头数量上限。
  static const int maxRequestHeaderCount = 8;

  /// 单个请求头名或值的长度上限。
  static const int maxRequestHeaderLength = 1024;

  /// 允许书源设置的非敏感请求头（小写）。白名单之外一律拒绝。
  static const Set<String> _allowedRequestHeaders = <String>{
    'accept',
    'accept-language',
    'cache-control',
    'content-type',
    'pragma',
    'user-agent',
  };

  static const Set<String> _sensitiveHeaderNames = <String>{
    'authorization',
    'proxy-authorization',
    'www-authenticate',
    'proxy-authenticate',
    'cookie',
    'cookie2',
    'set-cookie',
    'set-cookie2',
    'x-api-key',
    'x-auth-token',
    'x-access-token',
  };

  static const Set<String> _blockedHostSuffixes = <String>{
    'localhost',
    'local',
    'localdomain',
    'internal',
    'intranet',
    'lan',
    'home',
    'arpa',
    'test',
    'invalid',
    'example',
    'onion',
    'alt',
    'corp',
    'private',
  };

  static final RegExp _dottedNumericHost = RegExp(r'^[0-9.]+$');
  static final RegExp _numericLabelHost = RegExp(
    r'^(0x[0-9a-f]+|[0-9]+)(\.(0x[0-9a-f]+|[0-9]+))+$',
  );
  static final RegExp _allDigits = RegExp(r'^[0-9]+$');
  static final RegExp _headerNameToken = RegExp(r"^[!#$%&'*+.^_`|~0-9a-z-]+$");

  /// 本次求值已发起的请求数。
  int get requestsUsed => _requestsUsed;

  /// 本次求值剩余可用请求数（不小于 0）。
  int get remainingRequests {
    final remaining = maxRequestsPerEvaluation - _requestsUsed;
    return remaining < 0 ? 0 : remaining;
  }

  /// 本次求值是否已关闭（关闭后不再开始新的请求）。
  bool get isClosed => _closed;

  /// 结束本次求值：之后到达的请求一律拒绝，不再开始新的 IO。
  ///
  /// 已在飞行中的请求无法中断（[SourceHttpClient] 契约没有取消入口），
  /// 但它们仍受自身剩余超时约束；解析中或解析完成但尚未发出的请求会在
  /// 下一个检查点被拒绝。
  void close() {
    if (_closed) return;
    _closed = true;
    _onClose?.call();
  }

  /// 解析并校验目标：只允许同源相对路径或同源 HTTP(S) 绝对地址，禁止用户信息。
  Uri resolve(Object? raw) {
    if (raw is! String ||
        raw.isEmpty ||
        raw.length > maxUrlLength ||
        _containsControlChars(raw)) {
      throw const JsHttpBridgeException('invalid_request');
    }
    final parsed = Uri.tryParse(raw);
    if (parsed == null || parsed.userInfo.isNotEmpty) {
      throw const JsHttpBridgeException('invalid_request');
    }
    final target = baseUri.resolveUri(parsed);
    _validateTargetUri(
      target,
      baseUri,
      requirePublicHost: _enforcePublicNetwork,
    );
    return target;
  }

  /// 执行一次受限 GET（无请求头、无请求体）。
  Future<SourceResponse> fetch(Uri target) =>
      _fetch(target, const _BridgeRequest(method: 'GET'));

  Future<SourceResponse> _fetch(Uri target, _BridgeRequest spec) async {
    if (_closed) {
      throw const JsHttpBridgeException('cancelled');
    }
    _validateTargetUri(
      target,
      baseUri,
      requirePublicHost: _enforcePublicNetwork,
    );
    if (_requestsUsed >= maxRequestsPerEvaluation) {
      throw const JsHttpBridgeException('request_limit');
    }
    _requestsUsed++;
    final effectiveSpec = _withSourceHeaders(spec);
    final SourceResponse response;
    try {
      response = await _transmit(target, effectiveSpec).timeout(timeout);
    } on TimeoutException {
      throw const JsHttpTimeoutException();
    } on JsHttpBridgeException {
      rethrow;
    } catch (_) {
      // 传输层失败（连接重置/中断等）映射为可重试的 HTTP 诊断，见
      // [JsHttpTransportException]；安全校验拒绝仍走上面的
      // JsHttpBridgeException（按其内部原因码映射对外诊断码）。
      throw const JsHttpTransportException();
    }
    _validateResponse(response);
    return response;
  }

  /// 合并书源静态请求头与请求级显式请求头（后者大小写不敏感覆盖同名项）。
  ///
  /// 书源静态头已在构造期与白名单取交集（见 [_sanitizeSourceHeaders]），
  /// 请求级显式头由 [_parseRequestHeaders] 按原规则校验，二者都不会放宽
  /// 白名单或敏感头限制。
  _BridgeRequest _withSourceHeaders(_BridgeRequest spec) {
    if (_sourceHeaders.isEmpty) return spec;
    if (spec.headers.isEmpty) {
      return _BridgeRequest(
        method: spec.method,
        headers: _sourceHeaders,
        body: spec.body,
      );
    }
    final merged = <String, String>{..._sourceHeaders};
    for (final entry in spec.headers.entries) {
      merged[entry.key] = entry.value;
    }
    return _BridgeRequest(
      method: spec.method,
      headers: Map<String, String>.unmodifiable(merged),
      body: spec.body,
    );
  }

  /// 书源静态请求头与允许白名单取交集（小写键）。
  ///
  /// 只保留 [_allowedRequestHeaders] 内、非敏感、名/值长度受限且不含控制
  /// 字符的条目；白名单之外的公开项（如 Accept-Encoding、Referer）、敏感头
  /// （Cookie、Authorization、Proxy-* 等）与畸形/超长/CRLF 值一律静默丢弃，
  /// 绝不外发；请求级白名单校验不受影响。
  static Map<String, String> _sanitizeSourceHeaders(Map<String, String> raw) {
    if (raw.isEmpty) return const <String, String>{};
    final filtered = <String, String>{};
    for (final entry in raw.entries) {
      final name = entry.key;
      final value = entry.value;
      if (name.length > maxRequestHeaderLength ||
          value.length > maxRequestHeaderLength ||
          _containsControlChars(name) ||
          _containsControlChars(value)) {
        continue;
      }
      final lower = name.toLowerCase();
      if (_isSensitiveHeaderName(lower) || !_isAllowedHeaderName(lower)) {
        continue;
      }
      if (filtered.containsKey(lower)) continue;
      filtered[lower] = value;
    }
    if (filtered.isEmpty) return const <String, String>{};
    return Map<String, String>.unmodifiable(filtered);
  }

  /// 映射 `java.ajax(url)`、`java.connect(url)`、`java.get(url[, headers])`
  /// 与 `java.post(url, body[, headers])` 到 JS 可调用回调。
  ///
  /// 四个入口共用同一份 [_fetch] 校验（同源、公网 DNS 固定、超时、请求预算、
  /// 响应体上限、3xx 逐跳跟随/拒绝）；所有入口继承书源静态请求头，`get` /
  /// `post` 的显式头经白名单校验后覆盖同名书源头，`post` 必须显式传入有界
  /// UTF-8 文本请求体。
  ///
  /// 返回形态（当前实现策略）：
  /// - `ajax` 仍返回纯文本正文（截断到 [maxOutputChars]），不改既有语义；
  /// - `connect` 保持既有脱敏字段（`url` / `statusCode` / `body` /
  ///   `headers` / `contentType` / `charset`），兼容已有脚本，并补齐
  ///   `getBody()` / `code()` / `isSuccessful()` / `toString()` 方法；
  ///   `headers` 与 `get` / `post` 共用
  ///   [JsSourceResponse.sanitizePublicHeaders] 白名单，未列举的头（含自定义
  ///   敏感头）不进入返回结构；
  /// - `get` / `post` 返回只读响应对象（`body()` / `header(name)` /
  ///   `code()`），由 [_responseObject] 在响应通过全部校验后构造。
  ///
  /// [onDenied] 只收到脱敏的 `(错误码, 固定成员名)`，用于响应头被剔除或
  /// 响应不可公开时的诊断；不含 URL、头名、头值或正文片段。
  Future<Object?> Function(List<Object?>) bridgeFor(
    String name, {
    void Function(String code, String member)? onDenied,
  }) {
    return (List<Object?> args) async {
      switch (name) {
        case 'ajax':
          final response = await fetch(_argumentAt(args, 0));
          return _truncate(response.body);
        case 'connect':
          return _describe(await fetch(_argumentAt(args, 0)));
        case 'get':
          return _responseObject(await _fetchCustom('GET', args), onDenied);
        case 'post':
          return _responseObject(await _fetchCustom('POST', args), onDenied);
        default:
          throw const JsHttpBridgeException('unsupported_bridge');
      }
    };
  }

  /// 构造 `get` / `post` 的只读 JS 响应对象：`body()` / `header(name)` /
  /// `code()`（见 [buildJsSourceResponseObject]）。
  ///
  /// 入参响应已由 [_fetch] 完成同源来源校验、3xx 拒绝、请求预算与响应体
  /// 上限检查；本方法再做一次可公开性判定与白名单头过滤，无法确认可公开时
  /// 以脱敏错误码拒绝，不返回部分对象，也不回传 URL、头或正文片段。
  static Object _responseObject(
    SourceResponse response,
    void Function(String code, String member)? onDenied,
  ) {
    final object = buildJsSourceResponseObject(response, onDenied: onDenied);
    if (object == null) {
      throw const JsHttpBridgeException('response_not_publishable');
    }
    return object;
  }

  /// 取第 [index] 个实参并按 [resolve] 校验；缺失时按 null 处理（明确拒绝）。
  Uri _argumentAt(List<Object?> args, int index) =>
      resolve(args.length > index ? args[index] : null);

  /// `get` / `post` 的共用入口：参数形态固定，不做任何隐式推断。
  ///
  /// - `get(url[, headers])`
  /// - `post(url, body[, headers])`：body 缺失或非 String 一律拒绝，绝不
  ///   静默改用空体或 GET。
  Future<SourceResponse> _fetchCustom(String method, List<Object?> args) async {
    final target = _argumentAt(args, 0);
    final Map<String, String> headers;
    final String? body;
    if (method == 'POST') {
      if (args.length < 2) {
        throw const JsHttpBridgeException('invalid_request');
      }
      final rawBody = args[1];
      if (rawBody is! String) {
        throw const JsHttpBridgeException('invalid_request');
      }
      body = _validatedRequestBody(rawBody);
      headers = _parseRequestHeaders(args.length > 2 ? args[2] : null);
    } else {
      body = null;
      headers = _parseRequestHeaders(args.length > 1 ? args[1] : null);
    }
    return _fetch(
      target,
      _BridgeRequest(method: method, headers: headers, body: body),
    );
  }

  /// `connect` 的脱敏返回结构：字段固定，`headers` 走 `get` / `post` 同一
  /// 白名单（[jsResponsePublicHeaderNames]），只保留公开元数据头。
  ///
  /// 属性（`url` / `statusCode` / `body` / `headers` / `contentType` /
  /// `charset`）保持既有可读形态；同一对象上同名属性与函数不能共存，因此
  /// 冲突名（`body` / `url` / `headers`）以既有属性为准，方法入口改为
  /// `getBody()`（正文）、`code()`（= `statusCode`）、`isSuccessful()`
  /// （2xx）与 `toString()`（正文）。
  static JSObject _describe(SourceResponse response) {
    final body = _truncate(response.body);
    final object = JSValueFactory.object();
    object.setProperty('url', JSValueFactory.string(response.url));
    object.setProperty(
      'statusCode',
      JSValueFactory.number(response.statusCode),
    );
    object.setProperty('body', JSValueFactory.string(body));
    object.setProperty(
      'headers',
      JSValueFactory.fromDart(
        JsSourceResponse.sanitizePublicHeaders(response.headers),
      ),
    );
    final contentType = response.contentType;
    object.setProperty(
      'contentType',
      contentType == null
          ? JSValueFactory.nullValue()
          : JSValueFactory.string(contentType),
    );
    final charset = response.charset;
    object.setProperty(
      'charset',
      charset == null
          ? JSValueFactory.nullValue()
          : JSValueFactory.string(charset),
    );
    _defineMethod(object, 'getBody', () => JSValueFactory.string(body));
    _defineMethod(
      object,
      'code',
      () => JSValueFactory.number(response.statusCode),
    );
    _defineMethod(
      object,
      'isSuccessful',
      () => JSValueFactory.boolean(
        response.statusCode >= 200 && response.statusCode < 300,
      ),
    );
    _defineMethod(object, 'toString', () => JSValueFactory.string(body));
    return object;
  }

  /// 以不可覆写、不可删除、可枚举的方式定义零参方法。
  static void _defineMethod(
    JSObject object,
    String name,
    JSValue Function() impl,
  ) {
    object.defineProperty(
      name,
      PropertyDescriptor(
        value: JSNativeFunction(
          functionName: name,
          expectedArgs: 0,
          nativeImpl: (List<JSValue> _) => impl(),
        ),
        writable: false,
        enumerable: true,
        configurable: false,
      ),
    );
  }

  /// 校验文本请求体：UTF-8 编码后不得超过 [maxRequestBodyBytes]。
  static String _validatedRequestBody(String body) {
    if (body.length > maxRequestBodyBytes ||
        utf8.encode(body).length > maxRequestBodyBytes) {
      throw const JsHttpBridgeException('request_body_too_large');
    }
    if (_containsForbiddenControlChars(body)) {
      throw const JsHttpBridgeException('invalid_request');
    }
    return body;
  }

  /// 解析并校验请求头：只放行白名单内的非敏感头。
  static Map<String, String> _parseRequestHeaders(Object? raw) {
    if (raw == null) return const <String, String>{};
    if (raw is! Map) {
      throw const JsHttpBridgeException('header_not_allowed');
    }
    if (raw.length > maxRequestHeaderCount) {
      throw const JsHttpBridgeException('header_not_allowed');
    }
    final headers = <String, String>{};
    for (final entry in raw.entries) {
      final name = entry.key;
      final value = entry.value;
      if (name is! String || value is! String) {
        throw const JsHttpBridgeException('header_not_allowed');
      }
      if (name.length > maxRequestHeaderLength ||
          value.length > maxRequestHeaderLength ||
          _containsControlChars(name) ||
          _containsControlChars(value)) {
        throw const JsHttpBridgeException('header_not_allowed');
      }
      final lower = name.toLowerCase();
      if (_isSensitiveHeaderName(lower)) {
        throw const JsHttpBridgeException('sensitive_header_denied');
      }
      if (!_isAllowedHeaderName(lower)) {
        throw const JsHttpBridgeException('header_not_allowed');
      }
      if (headers.containsKey(lower)) {
        throw const JsHttpBridgeException('header_not_allowed');
      }
      headers[lower] = value;
    }
    return Map<String, String>.unmodifiable(headers);
  }

  /// 敏感头判定：命中已知集合或属于凭据/会话类前缀名。
  static bool _isSensitiveHeaderName(String lower) {
    if (_sensitiveHeaderNames.contains(lower)) return true;
    return lower.startsWith('cookie') ||
        lower.startsWith('authorization') ||
        lower.startsWith('proxy-') ||
        lower.startsWith('x-auth') ||
        lower.startsWith('x-api-key') ||
        lower.startsWith('x-access') ||
        lower.contains('token') ||
        lower.contains('secret') ||
        lower.contains('session');
  }

  /// 白名单判定：同时要求合法 HTTP token 形态，杜绝注入与畸形头名。
  static bool _isAllowedHeaderName(String lower) =>
      _allowedRequestHeaders.contains(lower) &&
      _headerNameToken.hasMatch(lower);

  /// 旧式注入适配：只放行无请求头、无请求体的 GET。
  ///
  /// POST、自定义请求头或请求体一律抛 `unsupported_bridge` 明确拒绝，
  /// 绝不静默降级为 GET 或丢弃请求头。
  static Future<SourceResponse> Function(Uri, _BridgeRequest) _legacyTransmit(
    Future<SourceResponse> Function(Uri) request,
  ) {
    return (Uri target, _BridgeRequest spec) {
      if (spec.method != 'GET' ||
          spec.headers.isNotEmpty ||
          spec.body != null) {
        throw const JsHttpBridgeException('unsupported_bridge');
      }
      return request(target);
    };
  }

  void _validateResponse(SourceResponse response) {
    // 真实客户端路径已在 [_ClientSender] 逐跳处理并拒绝非法重定向；这里对
    // 残留 3xx（旧式注入路径或未跟随的 3xx）一律拒绝，避免任何跳转绕过。
    if (response.statusCode >= 300 && response.statusCode < 400) {
      throw const JsHttpBridgeException('redirect_denied');
    }
    final finalUri = Uri.tryParse(response.url);
    if (finalUri == null ||
        finalUri.userInfo.isNotEmpty ||
        finalUri.host.isEmpty ||
        !_isHttpScheme(finalUri.scheme) ||
        !_sameOrigin(finalUri, baseUri)) {
      throw const JsHttpBridgeException('redirect_denied');
    }
    final bodyBytes = response.bodyBytes;
    if (bodyBytes != null && bodyBytes.length > maxResponseBytes) {
      throw const JsHttpBridgeException('response_too_large');
    }
    if (response.body.length > maxResponseBytes ||
        utf8.encode(response.body).length > maxResponseBytes) {
      throw const JsHttpBridgeException('response_too_large');
    }
  }

  static String _truncate(String body) =>
      body.length > maxOutputChars ? body.substring(0, maxOutputChars) : body;

  static void _validateBaseUri(Uri baseUri, {required bool requirePublicHost}) {
    if (!_isHttpScheme(baseUri.scheme) ||
        baseUri.host.isEmpty ||
        baseUri.userInfo.isNotEmpty ||
        (baseUri.hasPort && baseUri.port == 0)) {
      throw const JsHttpBridgeException('origin_denied');
    }
    if (requirePublicHost) {
      _ensurePublicHost(baseUri.host);
    }
  }

  static void _validateTargetUri(
    Uri target,
    Uri baseUri, {
    required bool requirePublicHost,
  }) {
    if (!_isHttpScheme(target.scheme) ||
        target.host.isEmpty ||
        target.userInfo.isNotEmpty ||
        (target.hasPort && target.port == 0) ||
        !_sameOrigin(target, baseUri)) {
      throw const JsHttpBridgeException('origin_denied');
    }
    if (requirePublicHost) {
      _ensurePublicHost(target.host);
    }
  }

  static bool _isHttpScheme(String scheme) {
    final lower = scheme.toLowerCase();
    return lower == 'http' || lower == 'https';
  }

  static bool _sameOrigin(Uri a, Uri b) {
    final aScheme = a.scheme.toLowerCase();
    final bScheme = b.scheme.toLowerCase();
    if (aScheme != bScheme) return false;
    if (_normalizeHost(a.host) != _normalizeHost(b.host)) return false;
    return _effectivePort(a) == _effectivePort(b);
  }

  static int _effectivePort(Uri uri) {
    if (uri.hasPort) return uri.port;
    return uri.scheme.toLowerCase() == 'https' ? 443 : 80;
  }

  static String _normalizeHost(String rawHost) {
    var host = rawHost.trim().toLowerCase();
    if (host.length > 2 && host.startsWith('[') && host.endsWith(']')) {
      host = host.substring(1, host.length - 1);
    }
    while (host.length > 1 && host.endsWith('.')) {
      host = host.substring(0, host.length - 1);
    }
    return host;
  }

  static bool _containsControlChars(String value) {
    for (var i = 0; i < value.length; i++) {
      final code = value.codeUnitAt(i);
      if (code < 0x20 || code == 0x7f) return true;
    }
    return false;
  }

  /// 请求体文本禁止的控制字符（保留 \t、\n、\r）。
  static bool _containsForbiddenControlChars(String value) {
    for (var i = 0; i < value.length; i++) {
      final code = value.codeUnitAt(i);
      if (code == 0x09 || code == 0x0a || code == 0x0d) continue;
      if (code < 0x20 || code == 0x7f) return true;
    }
    return false;
  }

  /// 发送前的静态公网校验：无法确认安全的目标直接拒绝。
  static void _ensurePublicHost(String rawHost) {
    final host = _normalizeHost(rawHost);
    if (host.isEmpty || host.length > 253) {
      throw const JsHttpBridgeException('private_network_denied');
    }
    if (host.contains(':') || _looksLikeNumericHost(host)) {
      if (host.contains(':')) {
        final address = InternetAddress.tryParse(host);
        if (address == null || !_isPublicAddress(address)) {
          throw const JsHttpBridgeException('private_network_denied');
        }
        return;
      }
      if (_hasAmbiguousNumericLabel(host)) {
        throw const JsHttpBridgeException('private_network_denied');
      }
      final labels = host.split('.');
      if (labels.length != 4) {
        throw const JsHttpBridgeException('private_network_denied');
      }
      final address = InternetAddress.tryParse(host);
      if (address == null ||
          address.rawAddress.length != 4 ||
          !_isPublicAddress(address)) {
        throw const JsHttpBridgeException('private_network_denied');
      }
      return;
    }
    if (!_isPublicHostname(host)) {
      throw const JsHttpBridgeException('private_network_denied');
    }
  }

  static bool _looksLikeNumericHost(String host) =>
      _dottedNumericHost.hasMatch(host) || _numericLabelHost.hasMatch(host);

  static bool _hasAmbiguousNumericLabel(String host) {
    if (host.contains(':')) return false;
    for (final label in host.split('.')) {
      if (label.isEmpty) return true;
      if (label.length > 1 && label.startsWith('0')) return true;
      if (label.toLowerCase().startsWith('0x')) return true;
    }
    return false;
  }

  static bool _isPublicHostname(String host) {
    final labels = host.split('.');
    if (labels.length < 2) return false;
    for (final label in labels) {
      if (label.isEmpty || label.length > 63) return false;
      if (label.startsWith('-') || label.endsWith('-')) return false;
      for (final code in label.codeUnits) {
        final isDigit = code >= 0x30 && code <= 0x39;
        final isLower = code >= 0x61 && code <= 0x7a;
        final isHyphen = code == 0x2d;
        final isNonAscii = code >= 0x80;
        if (!isDigit && !isLower && !isHyphen && !isNonAscii) {
          return false;
        }
      }
    }
    final tld = labels.last;
    if (_allDigits.hasMatch(tld)) return false;
    if (_blockedHostSuffixes.contains(tld)) return false;
    return true;
  }

  static bool _isPublicAddress(InternetAddress address) {
    final raw = address.rawAddress;
    if (raw.length == 4) return _isPublicIpv4(raw);
    if (raw.length == 16) return _isPublicIpv6(raw);
    return false;
  }

  static bool _isPublicIpv4(List<int> bytes) {
    final a = bytes[0];
    final b = bytes[1];
    final c = bytes[2];
    if (a == 0) return false;
    if (a == 10) return false;
    if (a == 100 && b >= 64 && b <= 127) return false;
    if (a == 127) return false;
    if (a == 169 && b == 254) return false;
    if (a == 172 && b >= 16 && b <= 31) return false;
    if (a == 192 && b == 0 && (c == 0 || c == 2)) return false;
    if (a == 192 && b == 88 && c == 99) return false;
    if (a == 192 && b == 168) return false;
    if (a == 198 && (b == 18 || b == 19)) return false;
    if (a == 198 && b == 51 && c == 100) return false;
    if (a == 203 && b == 0 && c == 113) return false;
    if (a >= 224) return false;
    return true;
  }

  static bool _isPublicIpv6(List<int> bytes) {
    bool allZero(int start, int end) {
      for (var i = start; i < end; i++) {
        if (bytes[i] != 0) return false;
      }
      return true;
    }

    // IPv4-mapped ::ffff:0:0/96：按内嵌 IPv4 判断。
    if (allZero(0, 10) && bytes[10] == 0xff && bytes[11] == 0xff) {
      return _isPublicIpv4(bytes.sublist(12));
    }
    // 未指定 ::、回环 ::1 及已废弃的 IPv4-compatible ::/96。
    if (allZero(0, 12)) return false;
    // NAT64 64:ff9b::/96：按内嵌 IPv4 判断。
    if (bytes[0] == 0x00 &&
        bytes[1] == 0x64 &&
        bytes[2] == 0xff &&
        bytes[3] == 0x9b &&
        allZero(4, 12)) {
      return _isPublicIpv4(bytes.sublist(12));
    }
    // 唯一本地地址 fc00::/7。
    if ((bytes[0] & 0xfe) == 0xfc) return false;
    // 链路本地 fe80::/10、站点本地 fec0::/10、组播 ff00::/8。
    if (bytes[0] == 0xfe && (bytes[1] & 0xc0) != 0) return false;
    if (bytes[0] == 0xff) return false;
    // IETF 协议分配 2001:0000::/23（含 Teredo、ORCHID、基准测试等）。
    if (bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] <= 0x01) {
      return false;
    }
    // 文档地址 2001:db8::/32。
    if (bytes[0] == 0x20 &&
        bytes[1] == 0x01 &&
        bytes[2] == 0x0d &&
        bytes[3] == 0xb8) {
      return false;
    }
    // 6to4 2002::/16。
    if (bytes[0] == 0x20 && bytes[1] == 0x02) return false;
    // 仅接受全球单播 2000::/3。
    return (bytes[0] & 0xe0) == 0x20;
  }
}

/// 真实客户端的受限发送器：发送前解析并固定公网地址，构造固定 SourceRequest。
/// 单次受限传输的请求描述：方法、白名单请求头与有界文本请求体。
class _BridgeRequest {
  const _BridgeRequest({
    required this.method,
    this.headers = const <String, String>{},
    this.body,
  });

  final String method;
  final Map<String, String> headers;
  final String? body;
}

class _ClientSender {
  _ClientSender({
    required this.client,
    required this.baseUri,
    required this.timeout,
    required this.maxResponseBytes,
    required this.hostResolver,
    required this.enabledCookieJar,
  });

  final SourceHttpClient client;
  final Uri baseUri;
  final Duration timeout;
  final int maxResponseBytes;
  final JsHttpHostResolver hostResolver;

  /// 书源级 Cookie 开关：透传到每一跳 [SourceRequest.enabledCookieJar]。
  final bool enabledCookieJar;

  /// 跟随重定向前预留下一次请求预算；由 [JsHttpBridge.forClient] 注入。
  ///
  /// 抛 [JsHttpBridgeException]（`request_limit` / `cancelled`）时不再发下一跳。
  void Function()? beforeRedirectHop;

  bool _cancelled = false;

  /// 单次求值内允许跟随的最大重定向跳数（与客户端实现保持一致）。
  static const int _maxRedirectHops = 5;

  /// 取消：此后不会再开始新的解析或发送，也不复用到待发请求。
  void cancel() {
    _cancelled = true;
  }

  /// 单次请求（含逐跳重定向）：整个流程共用同一个单调时钟与截止时间
  /// （[timeout]），超时与请求预算都不因跳转重置。
  Future<SourceResponse> send(Uri target, _BridgeRequest spec) async {
    final clock = Stopwatch()..start();
    try {
      return await _sendFollowingRedirects(target, spec, clock);
    } on TimeoutException {
      throw const JsHttpTimeoutException();
    } finally {
      clock.stop();
    }
  }

  /// 逐跳跟随重定向：底层始终 `followRedirects: false`，每跳由本方法显式
  /// 校验 `Location`、同源、公网 DNS 与 IP 固定，最多 [_maxRedirectHops] 跳。
  Future<SourceResponse> _sendFollowingRedirects(
    Uri target,
    _BridgeRequest spec,
    Stopwatch clock,
  ) async {
    var currentUri = target;
    var currentSpec = spec;
    var redirects = 0;
    final visited = <String>{target.toString()};
    while (true) {
      final response = await _sendHop(currentUri, currentSpec, clock);
      final status = response.statusCode;
      if (status < 300 || status >= 400) {
        return response;
      }
      final nextUri = _redirectTarget(currentUri, response);
      if (redirects >= _maxRedirectHops) {
        throw const JsHttpBridgeException('redirect_denied');
      }
      // 循环重定向：目标已在本链路上访问过，直接拒绝。
      if (!visited.add(nextUri.toString())) {
        throw const JsHttpBridgeException('redirect_denied');
      }
      // 下一跳发出前预留请求预算并检查取消（预算不因跳转重置）。
      final beforeHop = beforeRedirectHop;
      if (beforeHop != null) beforeHop();
      _ensureActive();
      redirects++;
      currentSpec = _redirectedSpec(currentSpec, status);
      currentUri = nextUri;
    }
  }

  /// 校验并解析 `Location`：仅 301/302/303/307/308 可跟随；304、无 Location
  /// 或非法值一律拒绝；目标必须与书源同源且通过静态公网校验。
  Uri _redirectTarget(Uri currentUri, SourceResponse response) {
    if (!_isFollowableRedirectStatus(response.statusCode)) {
      throw const JsHttpBridgeException('redirect_denied');
    }
    final rawLocation = _headerValue(response.headers, 'location');
    if (rawLocation == null) {
      throw const JsHttpBridgeException('redirect_denied');
    }
    final location = rawLocation.trim();
    if (location.isEmpty ||
        location.length > JsHttpBridge.maxUrlLength ||
        JsHttpBridge._containsControlChars(location)) {
      throw const JsHttpBridgeException('redirect_denied');
    }
    final parsed = Uri.tryParse(location);
    if (parsed == null) {
      throw const JsHttpBridgeException('redirect_denied');
    }
    final nextUri = currentUri.resolveUri(parsed);
    try {
      JsHttpBridge._validateTargetUri(
        nextUri,
        baseUri,
        requirePublicHost: true,
      );
    } on JsHttpBridgeException {
      // 跨协议/主机/端口、userinfo、私网字面量等跳转目标统一按重定向拒绝。
      throw const JsHttpBridgeException('redirect_denied');
    }
    return nextUri;
  }

  static bool _isFollowableRedirectStatus(int status) =>
      status == 301 ||
      status == 302 ||
      status == 303 ||
      status == 307 ||
      status == 308;

  static String? _headerValue(Map<String, String> headers, String lowerName) {
    for (final entry in headers.entries) {
      if (entry.key.trim().toLowerCase() == lowerName) return entry.value;
    }
    return null;
  }

  /// 重定向后的请求形态：303 改 GET 并丢弃请求体；301/302/303 不再重发
  /// 请求体，307/308 保留方法与请求体（与客户端逐跳语义一致）。
  static _BridgeRequest _redirectedSpec(_BridgeRequest spec, int status) {
    var method = spec.method;
    var body = spec.body;
    if (status == 303 && method.toUpperCase() != 'HEAD') {
      method = 'GET';
      body = null;
    } else if (status != 307 && status != 308) {
      body = null;
    }
    return _BridgeRequest(method: method, headers: spec.headers, body: body);
  }

  /// 单跳发送：重新做同源/公网静态校验，解析全部 DNS 地址并固定公网 IP。
  Future<SourceResponse> _sendHop(
    Uri target,
    _BridgeRequest spec,
    Stopwatch clock,
  ) async {
    _ensureActive();
    JsHttpBridge._validateTargetUri(target, baseUri, requirePublicHost: true);
    final dnsIps = await _verifiedPublicIps(target, _remaining(clock));
    // 解析耗时可能吃掉全部预算，或被求值结束取消：发出前再拒绝一次。
    _ensureActive();
    final remaining = _remaining(clock);
    final request = SourceRequest(
      url: target.toString(),
      method: spec.method,
      headers: spec.headers,
      body: spec.body,
      timeout: remaining,
      followRedirects: false,
      proxy: null,
      // 单个已验证地址沿用旧的 dnsIp 单 IP 语义；多个地址交给连接层轮换。
      dnsIp: dnsIps != null && dnsIps.length == 1 ? dnsIps.single : null,
      dnsIps: dnsIps != null && dnsIps.length > 1 ? dnsIps : null,
      enabledCookieJar: enabledCookieJar,
      maxResponseBytes: maxResponseBytes,
    );
    return client.send(request);
  }

  /// 剩余预算；耗尽即视为超时，避免把非正时长交给下游。
  Duration _remaining(Stopwatch clock) {
    final remaining = timeout - clock.elapsed;
    if (remaining <= Duration.zero) {
      throw const JsHttpTimeoutException();
    }
    return remaining;
  }

  void _ensureActive() {
    if (_cancelled) {
      throw const JsHttpBridgeException('cancelled');
    }
  }

  /// 解析并校验目标主机的全部地址，返回去重后的公网 IP 名单。
  ///
  /// 任一地址非公网即整体拒绝（返回 null 表示目标是 IP 字面量、无需固定）。
  /// 保持全部已验证地址而不是只取首个，供连接层按顺序轮换。
  Future<List<String>?> _verifiedPublicIps(Uri target, Duration budget) async {
    final host = JsHttpBridge._normalizeHost(target.host);
    // IP 字面量已在静态校验中确认是公网地址，无需再解析或固定。
    if (host.contains(':') || JsHttpBridge._looksLikeNumericHost(host)) {
      return null;
    }
    // 每跳都重新解析并校验全部地址（不使用跨跳缓存）：后续 DNS 变为私网时
    // 必须在发出下一跳之前拒绝。
    final List<String> resolved;
    try {
      resolved = await hostResolver(host).timeout(budget);
    } on TimeoutException {
      throw const JsHttpTimeoutException();
    } on JsHttpBridgeException {
      rethrow;
    } catch (_) {
      throw const JsHttpBridgeException('destination_unverified');
    }
    if (resolved.isEmpty) {
      throw const JsHttpBridgeException('destination_unverified');
    }
    final selected = <String>[];
    final seen = <String>{};
    final ipv4 = <String>[];
    final others = <String>[];
    for (final raw in resolved) {
      final address = InternetAddress.tryParse(raw);
      if (address == null) {
        throw const JsHttpBridgeException('destination_unverified');
      }
      if (!JsHttpBridge._isPublicAddress(address)) {
        throw const JsHttpBridgeException('private_network_denied');
      }
      if (!seen.add(address.address)) continue;
      if (address.type == InternetAddressType.IPv4) {
        ipv4.add(address.address);
      } else {
        others.add(address.address);
      }
    }
    // 优先 IPv4（保持既有偏好），其后跟随其余已验证地址；连接层按此顺序轮换。
    selected.addAll(ipv4);
    selected.addAll(others);
    if (selected.isEmpty) {
      throw const JsHttpBridgeException('destination_unverified');
    }
    return selected;
  }
}

Future<List<String>> _defaultResolveHost(String host) async {
  final addresses = await InternetAddress.lookup(host);
  return <String>[for (final address in addresses) address.address];
}

/// 脱敏错误：只携带固定错误码，不回传 URL、凭据或底层异常文本。
///
/// 实现 [JsAsyncHostDiagnosticError]：`code` 保留桥内部原因码（15 种固定
/// 枚举），`diagnosticCode` 按 [diagnosticCodeFor] 映射到 [RuleDiagnosticCode]，
/// 使 [JsAsyncHost] 按对外诊断码归类（网络/超时类可重试，安全校验拒绝为
/// 权限拒绝，资源/请求体/响应体超限为资源超限），并另把内部原因码作为
/// `reasonCode` 传给上层诊断与日志。
class JsHttpBridgeException implements Exception, JsAsyncHostDiagnosticError {
  const JsHttpBridgeException(this.code);

  /// 桥内部原因码（稳定枚举，15 种之一）。
  final String code;

  /// 内部原因码（与 [code] 相同），供诊断去重与日志白名单显示。
  @override
  String get reasonCode => code;

  /// 对外诊断码：按内部原因码映射到 [RuleDiagnosticCode]。
  @override
  String get diagnosticCode => diagnosticCodeFor(code);

  /// 内部原因码 → 对外诊断码的固定映射（未知原因按 `E_JS_EXCEPTION`）。
  ///
  /// - destination_unverified / transport_failed / timeout → E_HTTP（可重试）
  /// - private_network_denied / origin_denied / redirect_denied /
  ///   header_not_allowed / sensitive_header_denied / response_not_publishable
  ///   → E_PERMISSION_DENIED
  /// - invalid_request → E_JS_EXCEPTION
  /// - unsupported_bridge → E_MEMBER_UNSUPPORTED
  /// - request_limit / request_body_too_large / response_too_large
  ///   → E_RESOURCE_LIMIT
  /// - cancelled → E_CANCELLED
  static String diagnosticCodeFor(String reason) => switch (reason) {
    'destination_unverified' ||
    'transport_failed' ||
    'timeout' => RuleDiagnosticCode.http,
    'private_network_denied' ||
    'origin_denied' ||
    'redirect_denied' ||
    'header_not_allowed' ||
    'sensitive_header_denied' ||
    'response_not_publishable' => RuleDiagnosticCode.permissionDenied,
    'invalid_request' => RuleDiagnosticCode.jsException,
    'unsupported_bridge' => RuleDiagnosticCode.memberUnsupported,
    'request_limit' ||
    'request_body_too_large' ||
    'response_too_large' => RuleDiagnosticCode.resourceLimit,
    'cancelled' => RuleDiagnosticCode.cancelled,
    _ => RuleDiagnosticCode.jsException,
  };

  @override
  String toString() => 'JsHttpBridgeException($code)';
}

/// HTTP 传输层失败（连接重置、网络中断等）的脱敏异常。
///
/// 保留 `transport_failed` 的既有诊断文案，同时实现
/// [JsAsyncHostDiagnosticError]（对外诊断码 `E_HTTP`，内部原因码
/// `transport_failed`），使 [JsAsyncHost] 把对外错误码归为
/// [RuleDiagnosticCode.http]（而不是 `E_JS_EXCEPTION`）：上层
/// `parseExploreUrlAsync` 等据此识别为网络/HTTP 错误并执行有限重试。
class JsHttpTransportException
    implements JsHttpBridgeException, JsAsyncHostDiagnosticError {
  const JsHttpTransportException();

  /// 既有桥内部错误码（保持原诊断文案与存量判别不变）。
  @override
  String get code => 'transport_failed';

  /// 内部原因码：与 [code] 一致。
  @override
  String get reasonCode => code;

  /// 对外诊断码：可重试的 HTTP 诊断。
  @override
  String get diagnosticCode => RuleDiagnosticCode.http;

  @override
  String toString() => 'JsHttpBridgeException(transport_failed)';
}

/// HTTP 桥超时（[JsHttpBridge.timeout] 预算耗尽或传输层抛出
/// [TimeoutException]）的脱敏异常。
///
/// 保留 `timeout` 的既有诊断文案，同时实现 [JsAsyncHostDiagnosticError]
/// （对外诊断码 `E_HTTP`，内部原因码 `timeout`），使
/// [JsAsyncHost] 把对外错误码归为 [RuleDiagnosticCode.http]（而不是
/// `E_JS_EXCEPTION`）：上层 `parseExploreUrlAsync` / 搜索路径据此识别为
/// 瞬态错误并执行有限重试。
class JsHttpTimeoutException
    implements JsHttpBridgeException, JsAsyncHostDiagnosticError {
  const JsHttpTimeoutException();

  /// 既有桥内部错误码（保持 `timeout` 的存量判别与裸异常语义）。
  @override
  String get code => 'timeout';

  /// 内部原因码：与 [code] 一致。
  @override
  String get reasonCode => code;

  /// 对外诊断码：可重试的 HTTP 诊断（超时属于瞬态网络错误）。
  @override
  String get diagnosticCode => RuleDiagnosticCode.http;

  @override
  String toString() => 'JsHttpBridgeException(timeout)';
}
