import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:charset/charset.dart';

import '../contracts/platform_diagnostic.dart';
import '../contracts/source_http_client.dart';
import '../persistence/atomic_json_store.dart';
import '../platform/platform_capabilities.dart';
import 'charset_decoder.dart';
import 'doh_resolver.dart';
import 'js_http_bridge.dart' show JsHttpBridgeException;
import 'system_proxy_provider.dart';

/// 基于 `dart:io HttpClient` 的书源 HTTP 客户端实现。
///
/// 已支持：
/// - 自定义方法/请求头、文本与二进制请求体（`bodyBytes` 优先于 `body`）
/// - 字符集解码（显式 > 响应头 > BOM > meta > UTF-8）、超时、`close()`
/// - 手动逐跳跟随重定向（最多 [_maxRedirects] 次）；逐跳收集
///   `Set-Cookie`，最终响应的 `setCookieHeaders` 包含链路各跳的 `Set-Cookie`；
///   [SourceRequest.enabledCookieJar] 为 `true` 时写入 [cookieStore]，
///   为 `false` 时仍附加 [cookieStore] 中已保存的 Cookie 但不保存新响应
/// - HTTP 代理（[SourceRequest.proxy]）：明文 HTTP 代理，HTTPS 目标经
///   `CONNECT` 隧道转发并仍按目标域名校验证书
/// - 系统代理（按平台读取器读取，见 `SystemProxyProvider.read()`）：未显式
///   指定 [SourceRequest.proxy] 且未指定 `dnsIp`/`dnsIps` 时读取系统
///   ProxyInfo，通过请求级临时 HttpClient 应用 `findProxy`；排除列表命中走
///   直连，PAC 配置不支持并降级直连记录。优先级：显式 [SourceRequest.proxy] >
///   系统代理 > 直连。能力矩阵 `systemProxyRead` 为 planned / unavailable 或
///   读取器返回 unconfigured / unsupported 时不应用系统代理，记对应
///   `platform_capability_*` 诊断码，并在诊断快照 `proxyStatus` 给出固定枚举
/// - DoH 兜底解析（[DohResolver]）：仅当直连路径（无显式
///   [SourceRequest.proxy]、无 `dnsIp`/`dnsIps`、系统代理未生效、`uri.host`
///   不是 IP 字面量）且**请求尚未发送**（连接阶段，请求体未写完/未
///   `close()`）发生连接失败（[SocketException] / [TimeoutException]）时，
///   用 DoH 查询该域名的公网 IP 并按 `dnsIps` 机制重试一次；请求一旦进入
///   发送阶段（`close()` 之前置 sent 标志）后再发生 `SocketException`，
///   直接抛原错，不重放请求（避免 POST 被提交两次）。重试仍用原域名做
///   Host 头、TLS SNI 与证书校验，只消耗请求剩余预算，且不会递归触发 DoH。
///   重试的固定 IP 只绑定 DoH 解析的那个 host：跨主机重定向（重定向到其它
///   域名）切回默认连接策略——不再使用固定 IP，并重新遵循系统代理。结果
///   记录在 [lastDohFallback] 与 [lastDohIps]
/// - 指定解析 IP（[SourceRequest.dnsIp]）：直连该 IP，Host 头与 TLS
///   SNI/证书校验仍使用 URL 原域名
/// - 指定解析 IP 名单（[SourceRequest.dnsIps]）：按名单轮换连接，逐个尝试
///   （必须等到 TCP + TLS 握手成功才算成功），失败销毁连接后按 100ms×2^n
///   的指数退避（封顶 1s、±20% 抖动）换下一个 IP；名单大于尝试预算时随机
///   轮转起点；总尝试次数有上限且与超时/取消共享截止时间；单个 IP 的
///   TCP + TLS 尝试限时 min([attemptTimeout], 总剩余预算)，超时立即取消
///   连接任务并销毁 socket，再换下一个 IP（避免黑洞 IP 耗尽整份预算）
/// - 成功 IP 亲和（[IpAffinityCache]）：按 host 记录最近成功连接的 IP，
///   下次连接同一 host 且该 IP 仍在本次已验证的 dnsIps 名单中时排到第一位
///   先试；缓存只是排序，不放宽任何安全校验
/// - 请求级响应字节上限（[SourceRequest.maxResponseBytes]）：流式接收时累计
///   字节，超限立即取消订阅并报 `response_too_large` 资源诊断，不先拼完整
///   响应
///
/// 明确拒绝（抛错而非静默降级）：
/// - `socks*://` 代理、`https://` 代理：dart:io `HttpClient` 原生不支持，
///   抛 [UnsupportedError]
/// - `proxy` 与 `dnsIp`/`dnsIps` 同时指定、`dnsIp` 与 `dnsIps` 同时指定：
///   互斥，抛 [ArgumentError]
/// - 无法解析的代理地址、非 IP 的 `dnsIp`/`dnsIps` 项、空的 `dnsIps`：
///   抛 [ArgumentError]
/// - `maxResponseBytes` 非正：抛 [ArgumentError]，不允许退化为无限制
/// - 重定向次数超过 [_maxRedirects]：抛 [RedirectException]
///
/// 平台说明：[SourceRequest.dnsIp] 基于 dart:io 公共能力
/// `HttpClient.connectionFactory` 与 `Socket.startConnect`，Android / iOS /
/// Windows / macOS / Linux 均可用，未使用平台专属 API；HarmonyOS 沿用
/// dart:io 实现。
class DartIoSourceHttpClient
    implements SourceHttpClient, SourceRequestDiagnosticsProvider {
  DartIoSourceHttpClient({
    HttpClient? httpClient,
    this.cookieStore,
    this.defaultUserAgent = defaultUserAgentValue,
    Future<void> Function(Duration duration)? wait,
    int? Function(int max)? randomInt,
    this.maxConnectionAttempts = defaultMaxConnectionAttempts,
    IpConnectionTaskFactory? connector,
    this.attemptTimeout = IpConnectionDialer.defaultAttemptTimeout,
    IpAffinityCache? affinityCache,
    String? affinityCacheFile,
    SystemProxyProvider? systemProxyProvider,
    PlatformCapabilities? platformCapabilities,
    HttpClient Function()? httpClientFactory,
    DohResolver? dohResolver,
    Duration connectionTimeout = defaultConnectionTimeout,
  }) : _client = _createClient(httpClient, connectionTimeout),
       _dohResolver = dohResolver ?? DohResolver(),
       _systemProxyProvider = systemProxyProvider ?? SystemProxyProvider(),
       _platformCapabilities =
           platformCapabilities ?? PlatformCapabilities.current,
       _httpClientFactory = httpClientFactory ?? _defaultHttpClientFactory,
       _affinity =
           affinityCache ?? IpAffinityCache(filePath: affinityCacheFile),
       _wait = wait ?? Future<void>.delayed,
       _randomInt = randomInt ?? _defaultRandomInt,
       _connector = connector ?? IpConnectionDialer.defaultConnector;

  final HttpClient _client;

  /// 系统代理提供者（按平台读取器读取系统代理三态结果）。
  final SystemProxyProvider _systemProxyProvider;

  /// 平台能力矩阵：区分「平台不支持 / 规划中 / 未配置」的系统代理诊断。
  final PlatformCapabilities _platformCapabilities;

  /// 请求级临时 HttpClient 工厂（测试可注入；默认新建 dart:io HttpClient）。
  final HttpClient Function() _httpClientFactory;

  static HttpClient _defaultHttpClientFactory() => HttpClient();

  /// DoH 兜底解析器；仅在直连连接失败时按需调用。
  final DohResolver _dohResolver;

  /// 默认 User-Agent：书源未显式设置任何 `user-agent` 请求头时使用。
  ///
  /// 固定值、跨平台一致，避免 `dart:io` 默认的 `Dart/<ver> (dart:io)` 成为
  /// 站点风控的显眼信号；不伪造 `sec-ch-ua` / `Accept-CH` / `sec-fetch-*`
  /// 等客户端提示头（与真实 TLS/HTTP2 指纹不一致反而更可疑）。
  static const String defaultUserAgentValue =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

  /// 默认 User-Agent 兜底值；传 `null`（或空串）可完全关闭，作为逃生口。
  final String? defaultUserAgent;

  /// 内部新建 [HttpClient] 的默认连接超时；外部注入的 `httpClient` 不受影响。
  static const Duration defaultConnectionTimeout = Duration(seconds: 8);

  /// 创建默认 HttpClient：只对内部新建实例设置 [connectionTimeout]，
  /// 不修改外部注入的 [httpClient]。
  static HttpClient _createClient(
    HttpClient? injected,
    Duration connectionTimeout,
  ) {
    if (injected != null) return injected;
    final client = HttpClient();
    if (connectionTimeout > Duration.zero) {
      client.connectionTimeout = connectionTimeout;
    }
    return client;
  }

  /// 可选 Cookie 存储；非空时自动附加 Cookie 请求头，并在
  /// [SourceRequest.enabledCookieJar] 为 `true` 时保存响应 Set-Cookie。
  final CookieStore? cookieStore;

  /// 单次请求的连接尝试总预算（含多 IP 轮换的每一次拨号）。
  ///
  /// 预算在超时与取消之外单独限制拨号次数，避免名单很长时长时间重试。
  final int maxConnectionAttempts;

  static const int defaultMaxConnectionAttempts = 10;

  /// 单个 IP 的 TCP + TLS 尝试超时上限（实际取它与总剩余预算的较小值）。
  final Duration attemptTimeout;

  /// 可注入的等待实现，供测试用假时钟验证退避与取消。
  final Future<void> Function(Duration duration) _wait;

  /// 可注入的随机整数源，返回 [0, max) 的整数；供测试固定轮转起点。
  final int? Function(int max) _randomInt;

  /// 可注入的连接实现；默认用 dart:io 真实拨号。
  final IpConnectionTaskFactory _connector;

  /// 成功 IP 亲和缓存（内存级 + 可选文件持久化）。
  final IpAffinityCache _affinity;

  /// 成功 IP 亲和缓存（诊断/测试用）。
  IpAffinityCache get ipAffinity => _affinity;

  static int? _defaultRandomInt(int max) {
    if (max <= 1) return 0;
    return Random().nextInt(max);
  }

  /// 最近一次 [send] 的连接尝试统计（诊断用）。
  ///
  /// 每次 [send] 开始时重置；包含每次尝试的 IP、耗时、错误类别以及最终
  /// 成功轮次。只保留脱敏信息（不含 URL、请求头或响应内容）。
  List<ConnectionAttemptRecord> get lastAttempts =>
      List<ConnectionAttemptRecord>.unmodifiable(_lastAttempts);

  List<ConnectionAttemptRecord> _lastAttempts = <ConnectionAttemptRecord>[];

  /// 最近一次 [send] 成功时的轮次（1 基）；未成功为 null。
  int? get lastSuccessAttempt => _lastSuccessAttempt;

  int? _lastSuccessAttempt;

  /// 最近一次 [send] 使用的代理来源：`explicit` / `system` / `none`。
  ///
  /// PAC 配置不支持，降级直连时来源为 `none`，并由
  /// [lastProxyDiagnostic] 记录 `pac_unsupported_fallback_direct`。
  String? get lastProxySource => _lastProxySource;
  String? _lastProxySource;

  /// 最近一次 [send] 的代理降级 / 能力诊断（脱敏枚举，不含代理主机等配置）。
  ///
  /// 取值：`pac_unsupported_fallback_direct` 或 `PlatformDiagnosticCode` 的
  /// `platform_capability_*`；未触发降级时为 null。
  String? get lastProxyDiagnostic => _lastProxyDiagnostic;
  String? _lastProxyDiagnostic;

  /// 最近一次 [send] 的 DoH 兜底状态：`none` / `used` / `success` / `failed`。
  ///
  /// 每次 [send] 开始时重置为 `none`；`used` 表示已发起 DoH 查询，
  /// `success` 表示 DoH 重试成功，`failed` 表示解析为空、预算耗尽或重试失败。
  String get lastDohFallback => _lastDohFallback;
  String _lastDohFallback = 'none';

  /// 最近一次 [send] 中 DoH 解析到的公网 IP 数量（未触发/解析为空时为 0）。
  int get lastDohIps => _lastDohIps;
  int _lastDohIps = 0;

  /// 请求级诊断快照（按请求对象身份绑定）：并发请求各自独立，不串用。
  final Expando<SourceRequestDiagnostics> _requestSnapshots =
      Expando<SourceRequestDiagnostics>('SourceRequestDiagnostics');

  /// 读取 [request] 对应的代理 / PAC / DoH 诊断快照（不消费）。
  @override
  SourceRequestDiagnostics? diagnosticsFor(SourceRequest request) =>
      _requestSnapshots[request];

  /// 取出并清除 [request] 对应的诊断快照；不存在时返回 null。
  ///
  /// 日志装饰器在 [send] 结束后调用；只消费一次，避免同一请求对象复用时
  /// 读到旧快照。
  @override
  SourceRequestDiagnostics? takeDiagnostics(SourceRequest request) {
    final snapshot = _requestSnapshots[request];
    if (snapshot != null) _requestSnapshots[request] = null;
    return snapshot;
  }

  static const int _maxRedirects = 5;

  static const Set<String> _restrictedHeaders = <String>{
    'content-length',
    'host',
    'transfer-encoding',
    'connection',
  };

  /// 跨源重定向时剥离的敏感请求头。
  static const Set<String> _sensitiveHeaders = <String>{
    'authorization',
    'www-authenticate',
    'proxy-authorization',
    'proxy-authenticate',
    'cookie',
    'cookie2',
  };

  @override
  Future<SourceResponse> send(SourceRequest request) async {
    final tracker = _RequestDiagnosticsTracker();
    try {
      return await _send(request, tracker);
    } finally {
      // 无论成功或失败，都把本次请求的固定枚举/计数与请求对象绑定，供日志
      // 装饰器读取；并发请求各自使用自己的 tracker，不会串。
      _requestSnapshots[request] = tracker.snapshot();
    }
  }

  Future<SourceResponse> _send(
    SourceRequest request,
    _RequestDiagnosticsTracker diagnostics,
  ) async {
    final stopwatch = Stopwatch()..start();
    final deadline = DateTime.now().add(request.timeout);
    final parsedUri = Uri.tryParse(request.url);
    final target = parsedUri == null
        ? request.url
        : '${parsedUri.host}${parsedUri.path.isEmpty ? '/' : parsedUri.path}';
    final byteLimit = _resolveByteLimit(request.maxResponseBytes);
    final proxyDirective = _buildProxyDirective(request.proxy);
    final dnsIp = _normalizeDnsIp(request.dnsIp);
    final dnsIps = _normalizeDnsIps(request.dnsIps);
    if (dnsIp != null && dnsIps != null) {
      throw ArgumentError('dnsIp 与 dnsIps 互斥，不能同时指定');
    }
    if (proxyDirective != null && (dnsIp != null || dnsIps != null)) {
      throw ArgumentError('proxy 与 dnsIp/dnsIps 互斥，不能同时指定');
    }

    _lastAttempts = <ConnectionAttemptRecord>[];
    _lastSuccessAttempt = null;
    _lastProxySource = 'none';
    _lastProxyDiagnostic = null;
    _lastDohFallback = 'none';
    _lastDohIps = 0;
    await _affinity.ensureLoaded();

    HttpClient? ephemeral;
    IpConnectionDialer? dialer;
    // 本次请求是否实际经系统代理的 PROXY 指令发出（命中排除列表走
    // DIRECT 不算）。系统代理生效时不做 DoH 兜底，保持代理优先级不变。
    var systemProxyApplied = false;
    // 系统代理配置（读取一次，供直连与 DoH 重试的跨主机重定向复用）。
    SystemProxyInfo? systemProxy;
    if (proxyDirective != null) {
      _setProxySource(diagnostics, 'explicit');
      ephemeral = _httpClientFactory()..findProxy = (_) => proxyDirective;
    } else if (dnsIp != null || dnsIps != null) {
      final addresses = dnsIps != null
          ? <InternetAddress>[
              for (final value in dnsIps) _parseIpLiteral(value),
            ]
          : <InternetAddress>[_parseIpLiteral(dnsIp!)];
      final created = IpConnectionDialer(
        addresses: addresses,
        maxAttempts: maxConnectionAttempts,
        timeout: request.timeout,
        attemptTimeout: attemptTimeout,
        clock: stopwatch,
        wait: _wait,
        randomInt: _randomInt,
        connector: _connector,
        affinity: _affinity,
        onAttempt: (record) => _lastAttempts.add(record),
        onSuccessAttempt: (attempt) => _lastSuccessAttempt = attempt,
      );
      dialer = created;
      ephemeral = _httpClientFactory()
        ..findProxy = (_) {
          return 'DIRECT';
        }
        ..connectionFactory = (Uri uri, String? proxyHost, int? proxyPort) {
          return created.connect(uri);
        };
    } else {
      systemProxy = await _readSystemProxy(
        deadline,
        request,
        target,
        diagnostics,
      );
      if (systemProxy != null) {
        if (systemProxy.hasPac) {
          // 不支持 PAC 自动代理配置：降级直连并记录诊断。
          _setProxyDiagnostic(
            diagnostics,
            'pac_unsupported_fallback_direct',
          );
        } else if (systemProxy.hasHostProxy) {
          _setProxySource(diagnostics, 'system');
          final resolvedProxy = systemProxy;
          ephemeral = _httpClientFactory()
            ..findProxy = (Uri uri) {
              final directive = resolvedProxy.directiveForHost(uri.host);
              if (directive.startsWith('PROXY ')) systemProxyApplied = true;
              return directive;
            };
        }
      }
    }
    final client = ephemeral ?? _client;
    HttpClientRequest? httpReq;
    var timedOut = false;
    // 请求是否已进入发送阶段（请求体写完、`req.close()` 之前置位）。
    //
    // 只有 sent == false（连接阶段，尚未向源站发出请求）才允许 DoH 兜底重试；
    // 一旦已发送，连接层再失败也只能抛原错，避免 POST 等请求被重放两次。
    var requestSent = false;

    // 直连路径（无显式 proxy、无 dnsIp/dnsIps）才允许 DoH 兜底。
    final directEligible =
        proxyDirective == null && dnsIp == null && dnsIps == null;

    try {
      final remaining = deadline.difference(DateTime.now());
      if (remaining <= Duration.zero) {
        throw TimeoutException(
          '请求超时（${request.timeout.inMilliseconds}ms）: $target',
        );
      }
      return await _run(
        request,
        client,
        stopwatch,
        byteLimit: byteLimit,
        onRequest: (req) => httpReq = req,
        onSent: () => requestSent = true,
        isCancelled: () => timedOut,
      ).timeout(
        remaining,
        onTimeout: () {
          // 先标记本次请求已超时并中止当前请求，防止迟到的 openUrl
          // 继续写入请求体或向源站发起新请求。
          timedOut = true;
          dialer?.cancel();
          _safeAbort(httpReq);
          return Future<SourceResponse>.error(
            TimeoutException('请求超时（${request.timeout.inMilliseconds}ms）'),
          );
        },
      );
    } on TimeoutException {
      _safeAbort(httpReq);
      if (directEligible && !requestSent) {
        final retried = await _retryViaDoh(
          request,
          stopwatch,
          deadline: deadline,
          byteLimit: byteLimit,
          systemProxyApplied: systemProxyApplied,
          systemProxy: systemProxy,
          diagnostics: diagnostics,
        );
        if (retried != null) return retried;
      }
      throw TimeoutException(
        '请求超时（${request.timeout.inMilliseconds}ms）: $target',
      );
    } catch (error) {
      _safeAbort(httpReq);
      // 仅在请求尚未发送（连接阶段失败）时才用 DoH 解析结果重试一次；
      // 已发送后发生 SocketException 直接抛原错，不重放请求。
      if (directEligible && !requestSent && error is SocketException) {
        final retried = await _retryViaDoh(
          request,
          stopwatch,
          deadline: deadline,
          byteLimit: byteLimit,
          systemProxyApplied: systemProxyApplied,
          systemProxy: systemProxy,
          diagnostics: diagnostics,
        );
        if (retried != null) return retried;
      }
      rethrow;
    } finally {
      dialer?.close();
      ephemeral?.close(force: true);
    }
  }

  /// 直连失败后的 DoH 兜底：按 DoH 解析到的公网 IP 重试一次。
  ///
  /// 返回 null 表示未触发或重试失败，调用方应抛出原始错误。触发前提：
  /// 系统代理未生效、请求尚未发送、`uri.host` 不是 IP 字面量、且请求仍有
  /// 剩余预算（`request.timeout - 已耗时间 > 0`）。重试沿用 `dnsIps` 机制
  /// （请求级临时 HttpClient + [IpConnectionDialer]），Host 头、TLS SNI 与
  /// 证书校验仍使用原域名；重试本身直接调用 [_run]，不会再触发 DoH。
  ///
  /// 固定 IP 只绑定 DoH 解析的那个 host：跨主机重定向时切回默认连接策略，
  /// 不再沿用固定 IP，并重新遵循 [systemProxy] 给出的系统代理指令。
  Future<SourceResponse?> _retryViaDoh(
    SourceRequest request,
    Stopwatch stopwatch, {
    required DateTime deadline,
    required int? byteLimit,
    required bool systemProxyApplied,
    required SystemProxyInfo? systemProxy,
    required _RequestDiagnosticsTracker diagnostics,
  }) async {
    // 系统代理生效（实际走了 PROXY 指令）时不触发 DoH。
    if (systemProxyApplied) return null;
    final uri = Uri.tryParse(request.url);
    if (uri == null || uri.host.isEmpty) return null;
    // IP 字面量无需 DNS/DoH 解析。
    if (InternetAddress.tryParse(uri.host) != null) return null;

    final remaining = deadline.difference(DateTime.now());
    if (remaining <= Duration.zero) return null;

    _setDohFallback(diagnostics, 'used');
    var ips = const <String>[];
    try {
      ips = await _dohResolver.resolve(uri.host).timeout(remaining);
    } catch (_) {
      ips = const <String>[];
    }
    if (ips.isEmpty) {
      _setDohFallback(diagnostics, 'failed');
      return null;
    }
    _setDohIps(diagnostics, ips.length);

    final addresses = <InternetAddress>[];
    try {
      for (final value in ips) {
        addresses.add(_parseIpLiteral(value));
      }
    } on ArgumentError {
      _setDohFallback(diagnostics, 'failed');
      return null;
    }

    final retryRemaining = deadline.difference(DateTime.now());
    if (retryRemaining <= Duration.zero) {
      _setDohFallback(diagnostics, 'failed');
      return null;
    }

    final retryDialer = IpConnectionDialer(
      addresses: addresses,
      maxAttempts: maxConnectionAttempts,
      timeout: request.timeout,
      attemptTimeout: attemptTimeout,
      clock: stopwatch,
      wait: _wait,
      randomInt: _randomInt,
      connector: _connector,
      affinity: _affinity,
      onAttempt: (record) => _lastAttempts.add(record),
      onSuccessAttempt: (attempt) => _lastSuccessAttempt = attempt,
    );
    // DoH 固定 IP 只绑定被解析的那个 host：只有目标 host 与它一致时
    // 才用固定 IP 拨号。跨主机重定向不得沿用该 IP（否则会把 A 的 IP
    // 用在 B 上），改为切回默认连接策略并重新遵循系统代理。
    final boundHost = IpAffinityCache.normalizeHost(uri.host);
    final retryClient = _httpClientFactory()
      ..findProxy = (Uri target) {
        if (IpAffinityCache.normalizeHost(target.host) == boundHost) {
          return 'DIRECT';
        }
        final directive = systemProxy?.directiveForHost(target.host) ?? 'DIRECT';
        if (directive.startsWith('PROXY ')) {
          _setProxySource(diagnostics, 'system');
        }
        return directive;
      }
      ..connectionFactory = (Uri target, String? proxyHost, int? proxyPort) {
        if (IpAffinityCache.normalizeHost(target.host) == boundHost) {
          return retryDialer.connect(target);
        }
        return _defaultConnect(target, proxyHost, proxyPort);
      };
    HttpClientRequest? retryReq;
    var retryTimedOut = false;
    try {
      final response = await _run(
        request,
        retryClient,
        stopwatch,
        byteLimit: byteLimit,
        onRequest: (req) => retryReq = req,
        onSent: () {},
        isCancelled: () => retryTimedOut,
      ).timeout(
        retryRemaining,
        onTimeout: () {
          retryTimedOut = true;
          retryDialer.cancel();
          _safeAbort(retryReq);
          return Future<SourceResponse>.error(
            TimeoutException(
              'DoH 重试超时（${retryRemaining.inMilliseconds}ms）',
            ),
          );
        },
      );
      _setDohFallback(diagnostics, 'success');
      return response;
    } catch (error) {
      _safeAbort(retryReq);
      if (error is SocketException ||
          error is TimeoutException ||
          error is HttpException) {
        _setDohFallback(diagnostics, 'failed');
        return null;
      }
      rethrow;
    } finally {
      retryDialer.close();
      retryClient.close(force: true);
    }
  }

  /// 同时更新既有实例级 getter 状态与本次请求的局部快照状态。
  ///
  /// 实例级字段保持既有「最近一次 send」语义不变；请求级快照只写本次
  /// tracker，保证并发请求互不覆盖。
  void _setProxySource(_RequestDiagnosticsTracker tracker, String value) {
    _lastProxySource = value;
    tracker.proxySource = value;
  }

  void _setProxyDiagnostic(
    _RequestDiagnosticsTracker tracker,
    String? value,
  ) {
    _lastProxyDiagnostic = value;
    tracker.proxyDiagnostic = value;
  }

  void _setProxyStatus(_RequestDiagnosticsTracker tracker, String value) {
    tracker.proxyStatus = value;
  }

  /// 读取系统代理并按能力矩阵写诊断，返回实际生效的代理配置（未生效为 null）。
  ///
  /// 能力矩阵优先：`systemProxyRead` 为 planned / unavailable 时不读取系统
  /// 代理（不访问通道/进程），直接写对应诊断码；能力可用时按 `read()` 三态：
  /// - configured → 返回代理配置，后续代理应用 / PAC / 优先级语义不变；
  /// - unconfigured → `platform_capability_unconfigured`；
  /// - unsupported → `platform_capability_unavailable`（能力可用但读取器
  ///   未实现的 fallback）。
  Future<SystemProxyInfo?> _readSystemProxy(
    DateTime deadline,
    SourceRequest request,
    String target,
    _RequestDiagnosticsTracker diagnostics,
  ) async {
    final capability = _platformCapabilities.systemProxyRead;
    if (capability != CapabilityStatus.available) {
      if (capability == CapabilityStatus.planned) {
        _setProxyStatus(diagnostics, 'planned');
        _setProxyDiagnostic(
          diagnostics,
          PlatformDiagnosticCode.platformCapabilityPlanned,
        );
      } else {
        _setProxyStatus(diagnostics, 'unavailable');
        _setProxyDiagnostic(
          diagnostics,
          PlatformDiagnosticCode.platformCapabilityUnavailable,
        );
      }
      return null;
    }
    final remaining = deadline.difference(DateTime.now());
    if (remaining <= Duration.zero) {
      throw TimeoutException(
        '请求超时（${request.timeout.inMilliseconds}ms）: $target',
      );
    }
    final SystemProxyReadResult result;
    try {
      result = await _systemProxyProvider.read().timeout(remaining);
    } on TimeoutException {
      throw TimeoutException(
        '请求超时（${request.timeout.inMilliseconds}ms）: $target',
      );
    }
    if (result.isConfigured) {
      _setProxyStatus(diagnostics, 'configured');
      return result.info;
    }
    if (result.isUnsupported) {
      // 能力可用但读取器返回 unsupported：按能力不可用 fallback 记诊断。
      _setProxyStatus(diagnostics, 'unavailable');
      _setProxyDiagnostic(
        diagnostics,
        PlatformDiagnosticCode.platformCapabilityUnavailable,
      );
      return null;
    }
    // 未配置（含 configured 但缺 info 的异常形态）：按未配置记诊断，走直连。
    _setProxyStatus(diagnostics, 'unconfigured');
    _setProxyDiagnostic(
      diagnostics,
      PlatformDiagnosticCode.platformCapabilityUnconfigured,
    );
    return null;
  }

  void _setDohFallback(_RequestDiagnosticsTracker tracker, String value) {
    _lastDohFallback = value;
    tracker.dohFallback = value;
  }

  void _setDohIps(_RequestDiagnosticsTracker tracker, int value) {
    _lastDohIps = value;
    tracker.dohIps = value;
  }

  Future<ConnectionTask<Socket>> _defaultConnect(
    Uri target,
    String? proxyHost,
    int? proxyPort,
  ) async {
    final useProxy = proxyHost != null && proxyPort != null;
    final host = useProxy ? proxyHost : target.host;
    final port = useProxy ? proxyPort : target.port;
    final addresses = await InternetAddress.lookup(host);
    if (addresses.isEmpty) {
      throw SocketException('Failed host lookup: $host');
    }
    final task = await Socket.startConnect(addresses.first, port);
    if (useProxy || target.scheme != 'https') {
      return task;
    }
    return ConnectionTask.fromSocket(
      task.socket.then((socket) => SecureSocket.secure(socket, host: target.host)),
      task.cancel,
    );
  }

  @override
  void close() {
    _client.close(force: true);
  }

  Future<SourceResponse> _run(
    SourceRequest request,
    HttpClient client,
    Stopwatch stopwatch, {
    required int? byteLimit,
    required void Function(HttpClientRequest request) onRequest,
    required void Function() onSent,
    required bool Function() isCancelled,
  }) async {
    final collectedSetCookies = <String>[];
    var currentUri = Uri.parse(request.url);
    var currentUrl = request.url;
    var currentMethod = request.method;
    var currentBody = request.body;
    var currentBodyBytes = request.bodyBytes;
    var currentHeaders = Map<String, String>.from(request.headers);
    var followedRedirects = 0;

    void checkCancelled(HttpClientRequest? req) {
      if (!isCancelled()) return;
      _safeAbort(req);
      throw TimeoutException('请求超时，已取消后续请求');
    }

    // 默认 User-Agent：书源未提供任何 `user-agent` 头（大小写不敏感）时补默认值，
    // 绝不覆盖书源显式 UA；重定向复用同一 map，跨跳 UA 保持一致。
    final fallbackUserAgent = defaultUserAgent;
    if (fallbackUserAgent != null &&
        fallbackUserAgent.isNotEmpty &&
        !currentHeaders.keys.any((key) => key.toLowerCase() == 'user-agent')) {
      currentHeaders['User-Agent'] = fallbackUserAgent;
    }

    while (true) {
      // 每次发起新请求前检查：超时后不再进入下一跳。
      checkCancelled(null);
      final req = await client.openUrl(currentMethod, currentUri);
      // 迟到的 openUrl 结果只能中止，不能继续设置请求头/写请求体/close。
      checkCancelled(req);
      onRequest(req);
      // 重定向由本实现手动逐跳处理，以便收集链路中间响应的 Set-Cookie。
      req.followRedirects = false;

      // 请求头
      String? manualCookie;
      for (final entry in currentHeaders.entries) {
        final name = entry.key;
        final lower = name.toLowerCase();
        if (lower == 'cookie') {
          manualCookie = entry.value;
          continue;
        }
        if (_restrictedHeaders.contains(lower)) continue;
        req.headers.set(name, entry.value, preserveHeaderCase: true);
      }

      // Cookie 注入（请求头中的手动 Cookie 与 CookieStore 合并）
      final mergedCookie = _mergeCookies(
        manualCookie,
        cookieStore?.getCookieHeader(currentUrl),
      );
      if (mergedCookie != null) {
        req.headers.set(HttpHeaders.cookieHeader, mergedCookie);
      }

      checkCancelled(req);
      // 请求体（bodyBytes 优先于 body，与契约一致）
      if (currentBodyBytes != null) {
        req.contentLength = currentBodyBytes.length;
        req.add(currentBodyBytes);
      } else if (currentBody != null) {
        final bytes = _encodeBody(currentBody, request.charset);
        req.contentLength = bytes.length;
        req.add(bytes);
        _applyBodyCharset(req, request.charset);
      } else if (_methodAllowsBody(currentMethod)) {
        req.contentLength = 0;
      }

      checkCancelled(req);
      // 请求体写完后即视为进入发送阶段：此后连接层再失败（如写请求体/读响应
      // 期间被重置）不得再触发 DoH 重放，避免 POST 等请求被提交两次。
      onSent();
      final res = await req.close();
      // close 返回期间若已超时，不再消费响应或写 CookieStore。
      checkCancelled(req);

      // 逐跳收集 Set-Cookie（含中间跳与最终响应）；仅书源开关为 true 时
      // 写入 CookieStore。false 不阻止附带 CookieStore 中已保存的 Cookie。
      final hopSetCookies = res.headers['set-cookie'] ?? const <String>[];
      if (hopSetCookies.isNotEmpty) {
        collectedSetCookies.addAll(hopSetCookies);
        if (request.enabledCookieJar) {
          cookieStore?.saveFromResponse(currentUrl, hopSetCookies);
        }
      }

      final location = res.headers.value(HttpHeaders.locationHeader)?.trim();
      if (request.followRedirects &&
          location != null &&
          location.isNotEmpty &&
          _isRedirectResponse(currentMethod, res.statusCode)) {
        checkCancelled(req);
        await res.drain<void>();
        if (followedRedirects >= _maxRedirects) {
          throw RedirectException(
            '重定向次数超过上限（$_maxRedirects 次）',
            const <RedirectInfo>[],
          );
        }
        followedRedirects++;

        final Uri nextUri;
        try {
          nextUri = currentUri.resolve(location);
        } on FormatException {
          throw RedirectException(
            '无法解析重定向地址: $location',
            const <RedirectInfo>[],
          );
        }
        if (!nextUri.isScheme('http') && !nextUri.isScheme('https')) {
          throw RedirectException(
            '不支持的重定向协议: ${nextUri.scheme}',
            const <RedirectInfo>[],
          );
        }

        final status = res.statusCode;
        final methodUpper = currentMethod.toUpperCase();
        if (status == HttpStatus.seeOther && methodUpper != 'HEAD') {
          currentMethod = 'GET';
        }
        // 301/302/303 不再重发请求体；307/308 保留方法与请求体。
        if (status != HttpStatus.temporaryRedirect &&
            status != HttpStatus.permanentRedirect) {
          currentBody = null;
          currentBodyBytes = null;
        }
        // 跨源重定向时剥离敏感请求头。
        if (!_sameOrigin(currentUri, nextUri)) {
          currentHeaders = <String, String>{
            for (final entry in currentHeaders.entries)
              if (!_sensitiveHeaders.contains(entry.key.toLowerCase()))
                entry.key: entry.value,
          };
        }

        checkCancelled(req);
        currentUri = nextUri;
        currentUrl = nextUri.toString();
        continue;
      }

      checkCancelled(req);
      final bytes = await _readLimitedBody(res, byteLimit);
      stopwatch.stop();

      final headers = <String, String>{};
      res.headers.forEach((name, values) {
        if (name.toLowerCase() == 'set-cookie') return;
        headers[name] = values.join(', ');
      });
      final contentType = res.headers.contentType?.toString();
      final decoded = CharsetDecoder.decode(
        bytes,
        explicitCharset: request.charset,
        contentType: contentType,
      );

      return SourceResponse(
        url: currentUrl,
        statusCode: res.statusCode,
        body: decoded.text,
        headers: headers,
        setCookieHeaders: collectedSetCookies,
        contentType: contentType,
        charset: decoded.charset,
        bodyBytes: bytes,
        duration: stopwatch.elapsed,
      );
    }
  }

  /// 解析请求级响应字节上限。
  ///
  /// `null` 表示不额外限制（保持既有默认行为）；非正值不是“放宽限制”的写法，
  /// 一律明确拒绝，避免 `0`/负数被当成无限制而静默失去上限。
  static int? _resolveByteLimit(int? raw) {
    if (raw == null) return null;
    if (raw <= 0) {
      throw ArgumentError.value(raw, 'maxResponseBytes', '必须是正整数；null 表示不额外限制');
    }
    return raw;
  }

  /// 流式累计响应字节；超过 [limit] 时立即取消订阅并报资源诊断。
  ///
  /// 不把完整响应先拼进内存再判断：一旦累计字节超过上限，立刻
  /// `cancel()` 底层订阅，丢弃已收数据并抛出 [SourceResponseLimitException]
  /// （诊断码沿用既有 `response_too_large`）。[limit] 为 null 时不设上限，
  /// 行为与改动前一致。
  static Future<Uint8List> _readLimitedBody(
    HttpClientResponse res,
    int? limit,
  ) {
    final completer = Completer<Uint8List>();
    final builder = BytesBuilder(copy: false);
    StreamSubscription<List<int>>? subscription;
    var receivedBytes = 0;

    void cancelSubscription() {
      final sub = subscription;
      if (sub != null) unawaited(sub.cancel());
    }

    void fail(Object error) {
      cancelSubscription();
      if (!completer.isCompleted) {
        // 超限后已收数据不再保留，避免内存继续增长。
        builder.clear();
        completer.completeError(error);
      }
    }

    subscription = res.listen(
      (chunk) {
        receivedBytes += chunk.length;
        if (limit != null && receivedBytes > limit) {
          fail(
            SourceResponseLimitException(
              limit: limit,
              receivedBytes: receivedBytes,
            ),
          );
          return;
        }
        builder.add(chunk);
      },
      onError: (Object error, StackTrace stackTrace) {
        cancelSubscription();
        if (!completer.isCompleted) {
          completer.completeError(error, stackTrace);
        }
      },
      onDone: () {
        if (!completer.isCompleted) {
          completer.complete(builder.takeBytes());
        }
      },
      cancelOnError: true,
    );
    return completer.future;
  }

  static void _safeAbort(HttpClientRequest? req) {
    if (req == null) return;
    try {
      // 迟到 open 被取消时 req 尚未 close，先消费 done 的异常再 abort。
      req.done.ignore();
      req.abort();
    } catch (_) {
      // 请求可能已结束，忽略
    }
  }

  static String? _mergeCookies(String? manual, String? fromStore) {
    final hasManual = manual != null && manual.isNotEmpty;
    final hasStore = fromStore != null && fromStore.isNotEmpty;
    if (hasManual && hasStore) return '$manual; $fromStore';
    if (hasManual) return manual;
    if (hasStore) return fromStore;
    return null;
  }

  /// 与 dart:io 自动重定向一致的可跟随判定：
  /// GET/HEAD 跟随 301/302/303/307/308；POST 仅跟随 303（转为 GET）。
  static bool _isRedirectResponse(String method, int statusCode) {
    final m = method.toUpperCase();
    if (m == 'GET' || m == 'HEAD') {
      return statusCode == HttpStatus.movedPermanently ||
          statusCode == HttpStatus.found ||
          statusCode == HttpStatus.seeOther ||
          statusCode == HttpStatus.temporaryRedirect ||
          statusCode == HttpStatus.permanentRedirect;
    }
    if (m == 'POST') {
      return statusCode == HttpStatus.seeOther;
    }
    return false;
  }

  static bool _sameOrigin(Uri a, Uri b) =>
      a.scheme == b.scheme && a.host == b.host && a.port == b.port;

  /// 将 `proxy` 解析为 `HttpClient.findProxy` 指令（如 `PROXY host:port`）。
  ///
  /// 支持 `http://host:port`、`host:port`（端口默认 80）及
  /// `http://user:password@host:port`；其他协议抛 [UnsupportedError]。
  static String? _buildProxyDirective(String? rawProxy) {
    final trimmed = rawProxy?.trim();
    if (trimmed == null || trimmed.isEmpty) return null;

    var text = trimmed;
    if (!text.contains('://')) {
      text = 'http://$text';
    }
    final uri = Uri.tryParse(text);
    if (uri == null || uri.host.isEmpty) {
      throw ArgumentError.value(rawProxy, 'proxy', '无法解析代理地址');
    }
    final scheme = uri.scheme.toLowerCase();
    if (scheme.startsWith('socks')) {
      throw UnsupportedError('不支持 SOCKS 代理（${uri.scheme}），请使用 HTTP 代理');
    }
    if (scheme == 'https') {
      throw UnsupportedError('不支持到代理服务器的 HTTPS（TLS）连接，请使用 HTTP 代理');
    }
    if (scheme != 'http') {
      throw UnsupportedError('不支持的代理协议: ${uri.scheme}');
    }
    final port = uri.hasPort ? uri.port : 80;
    final host = uri.host.contains(':') ? '[${uri.host}]' : uri.host;
    final userInfo = uri.userInfo;
    if (userInfo.isEmpty) {
      return 'PROXY $host:$port';
    }
    final colon = userInfo.indexOf(':');
    if (colon <= 0 || colon == userInfo.length - 1) {
      throw ArgumentError.value(rawProxy, 'proxy', '代理认证需要 user:password 格式');
    }
    return 'PROXY $userInfo@$host:$port';
  }

  static String? _normalizeDnsIp(String? raw) {
    final value = raw?.trim();
    if (value == null || value.isEmpty) return null;
    return value;
  }

  /// 归一化 `dnsIps`：去空白、去空项、去重（保持首次出现顺序）。
  ///
  /// 显式传入空名单直接拒绝，不静默退化成“交给系统 DNS 解析”。
  static List<String>? _normalizeDnsIps(List<String>? raw) {
    if (raw == null) return null;
    final seen = <String>{};
    final result = <String>[];
    for (final item in raw) {
      final value = item.trim();
      if (value.isEmpty) continue;
      if (seen.add(value)) result.add(value);
    }
    if (result.isEmpty) {
      throw ArgumentError.value(raw, 'dnsIps', '至少需要一个合法的 IP 地址');
    }
    return result;
  }

  static InternetAddress _parseIpLiteral(String value) {
    var text = value;
    if (text.startsWith('[') && text.endsWith(']')) {
      text = text.substring(1, text.length - 1);
    }
    final address = InternetAddress.tryParse(text);
    if (address == null) {
      throw ArgumentError.value(value, 'dnsIp/dnsIps', '需要合法的 IP 地址');
    }
    return address;
  }

  static bool _methodAllowsBody(String method) {
    final m = method.toUpperCase();
    return m == 'POST' || m == 'PUT' || m == 'PATCH';
  }

  static List<int> _encodeBody(String body, String? charset) {
    final name = charset?.trim().toLowerCase();
    if (name == null || name.isEmpty || name == 'utf-8' || name == 'utf8') {
      return utf8.encode(body);
    }
    try {
      final encoding = Charset.getByName(name);
      if (encoding != null) return encoding.encode(body);
    } catch (_) {
      // 回退 UTF-8
    }
    return utf8.encode(body);
  }

  static void _applyBodyCharset(HttpClientRequest req, String? charset) {
    if (charset == null || charset.trim().isEmpty) return;
    final contentType = req.headers.contentType;
    if (contentType == null) return;
    if (contentType.parameters.containsKey('charset')) return;
    req.headers.set(
      HttpHeaders.contentTypeHeader,
      '$contentType; charset=${charset.trim()}',
    );
  }
}

/// 响应体超过 [SourceRequest.maxResponseBytes] 时的资源诊断。
///
/// 诊断码沿用既有 JS 桥的 `response_too_large`，并实现
/// [JsHttpBridgeException] 的隐式接口：JsHttpBridge 中
/// `on JsHttpBridgeException rethrow` 分支会原样上抛本异常，诊断码不会被
/// 改写成 `transport_failed`。只暴露上限与已收字节数，不含 URL 或响应内容。
class SourceResponseLimitException implements JsHttpBridgeException {
  const SourceResponseLimitException({
    required this.limit,
    required this.receivedBytes,
  });

  @override
  final String code = 'response_too_large';

  /// 内部原因码：与 [code] 一致，供诊断去重与日志白名单显示。
  @override
  String get reasonCode => code;

  /// 对外诊断码：响应体超限按资源超限归类（不可重试）。
  @override
  String get diagnosticCode => JsHttpBridgeException.diagnosticCodeFor(code);

  /// 允许的最大响应字节数。
  final int limit;

  /// 已累计收到的字节数（触发时已严格大于 [limit]）。
  final int receivedBytes;

  @override
  String toString() =>
      'SourceResponseLimitException($code, limit=$limit, '
      'received=$receivedBytes)';
}

/// 成功 IP 亲和缓存：按 host 记录最近一次成功建立连接的 IP，下次连接同一
/// host 时优先尝试该 IP。
///
/// 安全边界：缓存只影响拨号排序，IP 必须出现在本次 DNS 解析并验证过的
/// [IpConnectionDialer.addresses] 名单里才会被使用；加载/记录时都校验 IP
/// 字面合法且为公网地址，私网/非法地址一律丢弃。持久化文件读写失败不影响
/// 连接（默认不持久化）。
class IpAffinityCache {
  IpAffinityCache({
    String? filePath,
    DateTime Function()? now,
    this.ttl = defaultTtl,
    this.maxEntries = defaultMaxEntries,
  }) : _store = filePath == null ? null : AtomicJsonStore(filePath),
       _now = now ?? DateTime.now;

  /// 亲和记录有效期。
  static const Duration defaultTtl = Duration(minutes: 30);

  /// 最多保留的 host 条数。
  static const int defaultMaxEntries = 32;

  final Duration ttl;
  final int maxEntries;
  final AtomicJsonStore? _store;
  final DateTime Function() _now;
  final Map<String, _IpAffinityEntry> _entries = <String, _IpAffinityEntry>{};
  bool _loaded = false;
  Future<void> _pendingWrite = Future<void>.value();

  /// 规范化 host：去空白、转小写、去掉末尾点。
  static String normalizeHost(String host) {
    var value = host.trim().toLowerCase();
    while (value.endsWith('.')) {
      value = value.substring(0, value.length - 1);
    }
    return value;
  }

  /// 从持久化文件加载（仅首次生效）；文件缺失/损坏/解析失败一律忽略。
  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    final store = _store;
    if (store == null) return;
    try {
      final stored = await store.read();
      final rawEntries = stored.value['entries'];
      if (rawEntries is! Map) return;
      final nowMs = _now().millisecondsSinceEpoch;
      final loaded = <String, _IpAffinityEntry>{};
      for (final entry in rawEntries.entries) {
        final key = entry.key;
        final value = entry.value;
        if (key is! String || value is! Map) continue;
        final host = normalizeHost(key);
        if (host.isEmpty) continue;
        final address = _parsePublicIp(value['ip']);
        final savedAtMs = value['savedAtMs'];
        if (address == null || savedAtMs is! int) continue;
        if (nowMs - savedAtMs > ttl.inMilliseconds) continue;
        loaded[host] = _IpAffinityEntry(
          ip: address.address,
          savedAtMs: savedAtMs,
        );
      }
      _entries
        ..clear()
        ..addAll(loaded);
      _trim();
    } catch (_) {
      // 读取/解析失败：丢弃缓存，不影响连接。
    }
  }

  /// 返回 host 的首选 IP 字面量；无记录、过期或非法/私网地址返回 null。
  String? preferredIp(String host) {
    final key = normalizeHost(host);
    if (key.isEmpty) return null;
    final entry = _entries[key];
    if (entry == null) return null;
    if (_isExpired(entry)) {
      _entries.remove(key);
      return null;
    }
    final address = _parsePublicIp(entry.ip);
    if (address == null) {
      _entries.remove(key);
      return null;
    }
    return address.address;
  }

  /// 记录 host 最近成功的 IP（仅接受合法公网地址字面量）。
  void recordSuccess(String host, String ip) {
    final key = normalizeHost(host);
    if (key.isEmpty) return;
    final address = _parsePublicIp(ip);
    if (address == null) return;
    _entries[key] = _IpAffinityEntry(
      ip: address.address,
      savedAtMs: _now().millisecondsSinceEpoch,
    );
    _trim();
    _schedulePersist();
  }

  /// 清除 host 的亲和记录（首选 IP 连接失败时调用）。
  void clear(String host) {
    final key = normalizeHost(host);
    if (_entries.remove(key) != null) _schedulePersist();
  }

  /// 等待挂起的持久化写入完成（测试/关闭时用）。
  Future<void> flush() => _pendingWrite;

  bool _isExpired(_IpAffinityEntry entry) =>
      _now().millisecondsSinceEpoch - entry.savedAtMs > ttl.inMilliseconds;

  void _trim() {
    if (_entries.length <= maxEntries) return;
    final sorted = _entries.entries.toList()
      ..sort((a, b) => a.value.savedAtMs.compareTo(b.value.savedAtMs));
    final removeCount = _entries.length - maxEntries;
    for (var i = 0; i < removeCount; i++) {
      _entries.remove(sorted[i].key);
    }
  }

  void _schedulePersist() {
    final store = _store;
    if (store == null) return;
    final snapshot = <String, Object?>{
      'version': 1,
      'entries': <String, Object?>{
        for (final entry in _entries.entries)
          entry.key: <String, Object?>{
            'ip': entry.value.ip,
            'savedAtMs': entry.value.savedAtMs,
          },
      },
    };
    _pendingWrite = _pendingWrite.then((_) async {
      try {
        await store.write(snapshot);
      } catch (_) {
        // 写入失败不影响连接。
      }
    });
  }

  static InternetAddress? _parsePublicIp(Object? raw) {
    if (raw is! String) return null;
    final address = InternetAddress.tryParse(raw.trim());
    if (address == null) return null;
    if (!_isPublicAddress(address)) return null;
    return address;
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

    if (allZero(0, 10) && bytes[10] == 0xff && bytes[11] == 0xff) {
      return _isPublicIpv4(bytes.sublist(12));
    }
    if (allZero(0, 12)) return false;
    if (bytes[0] == 0x00 &&
        bytes[1] == 0x64 &&
        bytes[2] == 0xff &&
        bytes[3] == 0x9b &&
        allZero(4, 12)) {
      return _isPublicIpv4(bytes.sublist(12));
    }
    if ((bytes[0] & 0xfe) == 0xfc) return false;
    if (bytes[0] == 0xfe && (bytes[1] & 0xc0) != 0) return false;
    if (bytes[0] == 0xff) return false;
    if (bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] <= 0x01) {
      return false;
    }
    if (bytes[0] == 0x20 &&
        bytes[1] == 0x01 &&
        bytes[2] == 0x0d &&
        bytes[3] == 0xb8) {
      return false;
    }
    if (bytes[0] == 0x20 && bytes[1] == 0x02) return false;
    return (bytes[0] & 0xe0) == 0x20;
  }
}

class _IpAffinityEntry {
  const _IpAffinityEntry({required this.ip, required this.savedAtMs});

  final String ip;
  final int savedAtMs;
}

/// 单次请求的代理 / PAC / DoH 诊断快照（仅固定枚举与计数）。
///
/// 不含代理主机、DoH 端点、URL、请求头等任何配置或敏感信息，可安全写入
/// 操作日志与 HTTP 日志的固定 metadata 字段。
class SourceRequestDiagnostics {
  const SourceRequestDiagnostics({
    required this.proxySource,
    required this.pacFallback,
    required this.dohFallback,
    required this.dohIps,
    this.proxyStatus,
  });

  /// 代理来源枚举：`explicit` / `system` / `none`。
  final String proxySource;

  /// 系统代理为 PAC 自动配置（不支持）并降级直连。
  final bool pacFallback;

  /// DoH 兜底状态枚举：`none` / `used` / `success` / `failed`。
  final String dohFallback;

  /// DoH 解析到的公网 IP 数量（未触发或解析为空时为 0）。
  final int dohIps;

  /// 系统代理读取状态枚举：`configured` / `unconfigured` / `unavailable` /
  /// `planned`；未读取系统代理的路径（显式代理、指定解析 IP）为 null。
  final String? proxyStatus;

  @override
  String toString() =>
      'SourceRequestDiagnostics(proxySource=$proxySource, '
      'pacFallback=$pacFallback, dohFallback=$dohFallback, dohIps=$dohIps, '
      'proxyStatus=$proxyStatus)';
}

/// 提供请求级诊断快照的书源 HTTP 客户端能力（供日志装饰器读取）。
abstract interface class SourceRequestDiagnosticsProvider
    implements SourceHttpClient {
  /// 读取 [request] 对应的诊断快照（不消费）。
  SourceRequestDiagnostics? diagnosticsFor(SourceRequest request);

  /// 取出并清除 [request] 对应的诊断快照。
  SourceRequestDiagnostics? takeDiagnostics(SourceRequest request);
}

/// 单次 `send` 的请求级诊断累积器；只在本次请求内部使用。
class _RequestDiagnosticsTracker {
  String proxySource = 'none';
  String? proxyDiagnostic;
  String dohFallback = 'none';
  int dohIps = 0;
  String? proxyStatus;

  SourceRequestDiagnostics snapshot() => SourceRequestDiagnostics(
    proxySource: proxySource,
    pacFallback: proxyDiagnostic == 'pac_unsupported_fallback_direct',
    dohFallback: dohFallback,
    dohIps: dohIps,
    proxyStatus: proxyStatus,
  );
}

/// 一次连接尝试的脱敏统计：目标 IP、耗时、错误类别与结果。
class ConnectionAttemptRecord {
  const ConnectionAttemptRecord({
    required this.address,
    required this.attempt,
    required this.duration,
    required this.succeeded,
    this.errorKind,
  });

  /// 本次拨号使用的 IP 字面量。
  final String address;

  /// 轮次（1 基，含退避等待之前的拨号）。
  final int attempt;

  /// 本次尝试耗时（含 TLS 握手）。
  final Duration duration;

  /// 是否成功（TCP + TLS 握手均完成）。
  final bool succeeded;

  /// 失败类别；成功时为 null。仅脱敏枚举，不含底层异常文本。
  final String? errorKind;

  @override
  String toString() =>
      'ConnectionAttemptRecord(#$attempt $address '
      '${succeeded ? 'ok' : (errorKind ?? 'failed')} '
      '${duration.inMilliseconds}ms)';
}

/// 单次连接拨号实现：连到指定 IP（HTTPS 时同时完成 TLS 握手）。
typedef IpConnectionTaskFactory = Future<ConnectionTask<Socket>> Function(
  InternetAddress address,
  Uri uri,
);

/// 多 IP 连接拨号器：按名单轮换拨号，失败后退避重试，受总尝试预算、
/// 超时与取消共同约束。
///
/// 安全边界：每次拨号只改变「连到哪个已验证 IP」，Host 头、TLS SNI 与
/// 证书校验始终使用 URL 原域名（[SecureSocket.secure] 的 host 参数），
/// 绝不放宽。
class IpConnectionDialer {
  IpConnectionDialer({
    required this.addresses,
    required this.maxAttempts,
    required this.timeout,
    required this.clock,
    required this.wait,
    required this.randomInt,
    required this.connector,
    required this.onAttempt,
    required this.onSuccessAttempt,
    this.attemptTimeout = defaultAttemptTimeout,
    this.affinity,
    this.elapsedProvider,
  }) : assert(attemptTimeout > Duration.zero, 'attemptTimeout 必须为正');

  /// 已验证的公网 IP 名单（去重、按优先级）。
  final List<InternetAddress> addresses;

  /// 单次请求的连接尝试总预算（≥1）。
  final int maxAttempts;

  /// 请求超时截止时间（与上层共用同一份预算）。
  final Duration timeout;

  /// 单个 IP 的 TCP + TLS 握手尝试超时上限：每次尝试实际限时
  /// min([attemptTimeout], 总剩余预算)。
  final Duration attemptTimeout;

  /// 单 IP 尝试的默认超时上限。
  static const Duration defaultAttemptTimeout = Duration(seconds: 3);

  /// 请求级单调计时器（与上层共用，不因重试重置）。
  final Stopwatch clock;

  /// 可注入的时间源：返回请求已消耗的时间；null 时读取 [clock].elapsed。
  ///
  /// 生产默认使用共享的真实 [clock]；测试可注入可控时间源，避免墙钟
  /// 调度抖动影响预算判定。
  final Duration Function()? elapsedProvider;

  final Future<void> Function(Duration duration) wait;
  final int? Function(int max) randomInt;

  /// 单次拨号实现；默认 [defaultConnector]。
  final IpConnectionTaskFactory connector;

  final void Function(ConnectionAttemptRecord record) onAttempt;
  final void Function(int attempt) onSuccessAttempt;

  /// 成功 IP 亲和缓存；null 时不启用亲和排序。
  final IpAffinityCache? affinity;

  /// 退避上限（不含抖动）。
  static const Duration backoffCap = Duration(seconds: 1);

  /// 退避基数：第 n 次重试等待 100ms × 2^n。
  static const Duration backoffBase = Duration(milliseconds: 100);

  bool _cancelled = false;
  final Completer<void> _cancelSignal = Completer<void>();

  /// 默认连接实现：直连指定 IP，HTTPS 目标在此完成 TLS 握手，
  /// SNI 与证书校验使用原域名。
  static Future<ConnectionTask<Socket>> defaultConnector(
    InternetAddress address,
    Uri uri,
  ) async {
    final task = await Socket.startConnect(address, uri.port);
    if (!uri.isScheme('https')) return task;
    final secure = task.socket.then<Socket>((socket) async {
      try {
        // 使用原域名做 SNI 与证书/主机名校验，绝不放宽。
        return await SecureSocket.secure(socket, host: uri.host);
      } catch (_) {
        // TLS 握手失败：立即销毁底层连接，避免半开 socket 泄漏。
        try {
          socket.destroy();
        } catch (_) {
          // 已销毁时忽略
        }
        rethrow;
      }
    });
    return ConnectionTask.fromSocket<Socket>(secure, task.cancel);
  }

  /// 取消：此后不再开始新的拨号，也不再等待退避。
  void cancel() {
    _cancelled = true;
    if (!_cancelSignal.isCompleted) _cancelSignal.complete();
  }

  /// 资源清理：中止尚未完成的拨号并释放连接。
  void close() {
    cancel();
  }

  /// 计算第 [retryIndex] 次重试（0 基）的退避时长：
  /// 100ms × 2^retryIndex，封顶 1s，再叠加 ±20% 抖动。
  Duration backoffFor(int retryIndex) {
    final rawMs = backoffBase.inMilliseconds * (1 << retryIndex);
    final cappedMs = rawMs > backoffCap.inMilliseconds
        ? backoffCap.inMilliseconds
        : rawMs;
    // 抖动：在 [0.8c, 1.2c] 之间均匀取样，保持毫秒精度。
    final lowMs = cappedMs * 0.8;
    final span = cappedMs * 0.4;
    final offset = randomInt(span.round() + 1) ?? 0;
    return Duration(milliseconds: (lowMs + offset).round());
  }

  Duration get _remaining =>
      timeout - (elapsedProvider?.call() ?? clock.elapsed);

  bool get _expired => _remaining <= Duration.zero;

  /// 建立连接：返回 [ConnectionTask]，其 `socket` 只有在 TCP（及 HTTPS 的
  /// TLS 握手）成功后才完成；失败时自动换下一个 IP 并退避重试。
  Future<ConnectionTask<Socket>> connect(Uri uri) async {
    final host = IpAffinityCache.normalizeHost(uri.host);
    final preferredIp = affinity?.preferredIp(host);
    final preferred = preferredIp == null
        ? null
        : InternetAddress.tryParse(preferredIp);
    final plan = _buildPlan(preferred);
    Object? lastError;
    StackTrace? lastStack;
    var index = 0;
    var deadlineHit = false;
    for (final address in plan) {
      if (_cancelled) break;
      if (_expired) {
        deadlineHit = true;
        break;
      }
      if (index > 0) {
        final delay = backoffFor(index - 1);
        if (delay > _remaining) {
          deadlineHit = true;
          break;
        }
        // 退避等待可被取消/超时立即打断，避免残留等待。
        await Future.any<void>(<Future<void>>[
          wait(delay),
          _cancelSignal.future,
        ]);
        if (_cancelled) break;
        if (_expired) {
          deadlineHit = true;
          break;
        }
      }
      index++;
      final attempt = index;
      final attemptClock = Stopwatch()..start();
      Socket? socket;
      ConnectionTask<Socket>? task;
      // 单次尝试限时：attemptTimeout 与总剩余预算取较小值，黑洞 IP（SYN 丢弃）
      // 只消耗这一段，超时后取消任务、销毁连接并换下一个 IP。
      final remaining = _remaining;
      final limit = attemptTimeout < remaining ? attemptTimeout : remaining;
      final settled = Completer<Socket>();
      var stopped = false;
      void settleError(Object error, StackTrace stack) {
        if (!settled.isCompleted) settled.completeError(error, stack);
      }

      void stopAttempt(Object error) {
        if (stopped) return;
        stopped = true;
        settleError(error, StackTrace.current);
      }

      final attemptTimer = Timer(limit, () {
        stopAttempt(TimeoutException('单 IP 连接尝试超时（${limit.inMilliseconds}ms）'));
      });
      unawaited(
        _cancelSignal.future.then(
          (_) => stopAttempt(TimeoutException('连接尝试已取消')),
        ),
      );
      unawaited(
        Future<ConnectionTask<Socket>>.sync(
          () => connector(address, uri),
        ).then<void>(
          (created) {
            task = created;
            if (stopped) {
              // 拨号迟于超时/取消返回：立即取消任务并释放半开连接。
              _disposeFailedAttempt(created, null, TimeoutException('连接尝试已中止'));
              return;
            }
            created.socket.then<void>(
              (value) {
                if (stopped || settled.isCompleted) {
                  try {
                    value.destroy();
                  } catch (_) {
                    // 已销毁时忽略
                  }
                  return;
                }
                socket = value;
                if (!settled.isCompleted) settled.complete(value);
              },
              onError: (Object error, StackTrace stack) {
                settleError(error, stack);
              },
            );
          },
          onError: (Object error, StackTrace stack) {
            settleError(error, stack);
          },
        ),
      );
      try {
        final connected = await settled.future;
        socket = connected;
        attemptTimer.cancel();
        attemptClock.stop();
        onAttempt(
          ConnectionAttemptRecord(
            address: address.address,
            attempt: attempt,
            duration: attemptClock.elapsed,
            succeeded: true,
          ),
        );
        onSuccessAttempt(attempt);
        affinity?.recordSuccess(host, address.address);
        return ConnectionTask.fromSocket<Socket>(
          Future<Socket>.value(connected),
          () {},
        );
      } catch (error, stack) {
        attemptTimer.cancel();
        stopped = true;
        attemptClock.stop();
        // 失败必须销毁已建立的连接，避免半开连接泄漏；同时取消连接任务。
        _disposeFailedAttempt(task, socket, error);
        onAttempt(
          ConnectionAttemptRecord(
            address: address.address,
            attempt: attempt,
            duration: attemptClock.elapsed,
            succeeded: false,
            errorKind: _classifyError(error),
          ),
        );
        lastError = error;
        lastStack = stack;
        if (preferred != null && address.address == preferred.address) {
          // 首选 IP 失败：清除该 host 的亲和记录，后续按正常顺序轮换。
          affinity?.clear(host);
        }
      }
    }
    if (deadlineHit && lastError == null) {
      // 预算或截止时间先耗尽：交由上层按超时语义处理（共享同一份截止时间）。
      throw TimeoutException('连接尝试预算已耗尽');
    }
    Error.throwWithStackTrace(
      lastError ?? const SocketException('连接尝试预算或超时已耗尽'),
      lastStack ?? StackTrace.current,
    );
  }

  /// 名单大于预算时随机轮转起点，否则保持给定顺序。
  ///
  /// [preferred] 命中名单时排到第一位先试（亲和排序），其余保持原顺序；
  /// 未命中名单（不在本次已验证的 dnsIps 中）时忽略，按原逻辑轮换。
  List<InternetAddress> _buildPlan(InternetAddress? preferred) {
    if (addresses.isEmpty) return const <InternetAddress>[];
    final budget = maxAttempts < 1 ? 1 : maxAttempts;
    if (preferred != null) {
      final preferredKey = preferred.address;
      InternetAddress? matched;
      for (final address in addresses) {
        if (address.address == preferredKey) {
          matched = address;
          break;
        }
      }
      if (matched != null) {
        final ordered = <InternetAddress>[
          matched,
          for (final address in addresses)
            if (address.address != preferredKey) address,
        ];
        return ordered.take(budget).toList(growable: false);
      }
    }
    if (addresses.length <= budget) {
      return addresses.take(budget).toList(growable: false);
    }
    final start = (randomInt(addresses.length) ?? 0) % addresses.length;
    return <InternetAddress>[
      for (var i = 0; i < budget; i++)
        addresses[(start + i) % addresses.length],
    ];
  }

  /// 错误类别归类（脱敏枚举）：只区分可辨识的类别，不回传异常文本。
  /// 失败收尾：先取消连接任务，再销毁可能已建立的半开连接。
  ///
  /// TLS 握手失败时 `task.socket` 可能已经交出了底层 TCP socket 才抛错，
  /// 因此还要监听一次失败结果取出并销毁该 socket，避免连接泄漏。
  static void _disposeFailedAttempt(
    ConnectionTask<Socket>? task,
    Socket? socket,
    Object error,
  ) {
    try {
      task?.cancel();
    } catch (_) {
      // 任务已完成/已取消时忽略
    }
    try {
      socket?.destroy();
    } catch (_) {
      // 已销毁/不可销毁时忽略
    }
    final pending = task?.socket;
    if (pending != null) {
      unawaited(
        pending.then<void>((lateSocket) {
          try {
            lateSocket.destroy();
          } catch (_) {
            // 已销毁时忽略
          }
        }, onError: (Object _, StackTrace _) {}),
      );
    }
  }

  static String _classifyError(Object error) {
    if (error is TimeoutException) return 'timeout';
    if (error is HandshakeException) return 'tls_handshake_failed';
    if (error is TlsException) return 'tls_error';
    if (error is SocketException) {
      final message = error.message.toLowerCase();
      if (message.contains('reset')) return 'connection_reset';
      if (message.contains('refused')) return 'connection_refused';
      if (message.contains('timed out')) return 'connect_timeout';
      return 'socket_error';
    }
    return 'unknown';
  }
}
