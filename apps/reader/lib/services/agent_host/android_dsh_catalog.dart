import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'agent_host_errors.dart';
import 'runtime_release_catalog.dart' show compareRuntimeVersions;

/// 官方 npm 包名。
const String _packageName = '@deepseek-ai/dsh';

/// 官方 npm registry 主机。
const String _registryHost = 'registry.npmjs.org';

/// 官方包元数据路径（scope 的 `/` 保持为 `%2F`，registry 只接受该规范形式）。
const String _packagePath = '/@deepseek-ai%2Fdsh';

/// dsh 子包元数据路径前缀（`/@deepseek-ai%2Fdsh-<name>/<version>`）。
const String _subpackagePathPrefix = '/@deepseek-ai%2Fdsh-';

/// 子包名主体允许的字符（与升级解析器 `_dshSubpackagePattern` 一致）。
final RegExp _subpackageNamePattern = RegExp(r'^[a-z0-9][a-z0-9._-]*$');

/// 官方 tarball 路径前缀。
const String _tarballPathPrefix = '/@deepseek-ai/dsh/-/dsh-';

/// Android 单 APK 内嵌的 Node 版本（`24.24.0`）。
const String androidEmbeddedNodeVersion = '24.24.0';

/// 规范版本号：`MAJOR.MINOR.PATCH` 或 `MAJOR.MINOR.PATCH-rc.N`。
///
/// 只接受 stable 与 rc；alpha/beta 等其它预发布与带前导零/构建元数据的
/// 非规范写法一律拒绝。
final RegExp _canonicalVersionPattern = RegExp(
  r'^(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})'
  r'(?:-rc\.(0|[1-9][0-9]{0,8}))?$',
);

final RegExp _canonicalNodeVersionPattern = RegExp(
  r'^(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})$',
);

/// npm SRI `sha512-<base64>`：SHA-512 摘要 64 字节，标准 Base64 为 86 字符 + `==`。
final RegExp _sha512IntegrityPattern =
    RegExp(r'^sha512-([A-Za-z0-9+/]{86}==)$');

final RegExp _semVerPattern = RegExp(
  r'^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)'
  r'(?:-([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?'
  r'(?:\+[0-9A-Za-z.-]+)?$',
);

final RegExp _prereleaseIdentifierPattern =
    RegExp(r'^[0-9A-Za-z-]+(\.[0-9A-Za-z-]+)*$');

final RegExp _rangeNumberPattern = RegExp(r'^(0|[1-9][0-9]*)$');

const List<String> _comparatorOperators = <String>[
  '>=',
  '<=',
  '>',
  '<',
  '=',
  '^',
  '~',
];

/// dsh 元数据发现/源错误（网络、超时、超限、非 JSON、策略拒绝）。
final class AndroidDshCatalogException extends AgentHostException {
  AndroidDshCatalogException(String message, {super.cause})
      : super(AgentHostErrorCode.runtimeDownloadFailed, message);

  @override
  String toString() => 'AndroidDshCatalogException: $message';
}

/// dsh tarball 内容与 `dist.integrity` 不匹配（安装前校验失败）。
final class AndroidDshIntegrityException extends AgentHostException {
  AndroidDshIntegrityException(String message, {super.cause})
      : super(AgentHostErrorCode.runtimeVerificationFailed, message);

  @override
  String toString() => 'AndroidDshIntegrityException: $message';
}

/// 瞬时网络失败的重试退避：最多重试两次。
const List<Duration> _metadataRetryDelays = <Duration>[
  Duration(milliseconds: 150),
  Duration(milliseconds: 400),
];

/// Dart HTTP 解析器在连接中断（而非响应内容/协议非法）时使用的固定文案。
const Set<String> _transientDisconnectHttpMessages = <String>{
  'Connection closed while receiving data',
  'Connection closed before full header was received',
  'Connection closed before full body was received',
  'Connection closed before response was received',
  'Connection closed before data was received',
  'Connection closed while sending data',
  'Socket closed before request was sent',
};

/// 已建立连接上的底层 Socket 断连被包装成带 OS 错误文案的 [HttpException]。
final RegExp _transientDisconnectHttpPattern = RegExp(
  r'^(?:Connection (?:closed|reset|refused|aborted|timed out|terminated)|'
  r'An existing connection was forcibly closed|'
  r'An established connection was aborted|'
  r'Broken pipe|Software caused connection abort|Socket closed)',
  caseSensitive: false,
);

/// TLS 握手阶段连接被对端切断时的固定文案。
///
/// Dart 的 `SecureSocket` 在握手过程中连接被切断时抛出
/// `HandshakeException('Connection terminated during handshake')`：这是连接层
/// 的瞬时中断，与证书校验失败等 TLS 错误性质不同，可按既有退避策略重试。
const String _handshakeTerminatedMessage =
    'Connection terminated during handshake';

/// 类型明确的瞬时网络失败包装；重试循环只捕获本类型。
final class _TransientMetadataNetworkFailure implements Exception {
  _TransientMetadataNetworkFailure(this.cause);

  final Object cause;

  @override
  String toString() => 'Transient metadata network failure: $cause';
}

bool _isTransientMetadataNetworkError(Object error) {
  if (error is SocketException) return true;
  if (error is HttpException) {
    final message = error.message.trim();
    return _transientDisconnectHttpMessages.contains(message) ||
        _transientDisconnectHttpPattern.hasMatch(message);
  }
  // CertificateException 是 HandshakeException 的子类：证书校验失败一律不重试，
  // 且不放宽信任链（不引入 badCertificateCallback / 自定义 SecurityContext）。
  if (error is CertificateException) return false;
  if (error is HandshakeException) {
    // 仅「握手期间连接被切断」算瞬时断连；证书校验失败与其它握手/TLS 错误
    // （文案不同）一律不重试，也不改变信任链与端点。
    return error.message.trim() == _handshakeTerminatedMessage;
  }
  // TLS/证书错误与其它内容/协议异常不重试。
  return false;
}

/// dsh npm 元数据获取抽象（测试可注入 fake；默认实现只访问官方 registry）。
abstract interface class AndroidDshMetadataTransport {
  /// 获取 [uri] 的元数据文本。实现必须限制时间与响应大小、不携带任何
  /// 凭据、不跟随重定向。
  Future<String> fetch(Uri uri);
}

/// 基于 `dart:io` [HttpClient] 的默认 dsh 元数据获取器。
///
/// 默认只允许 `https://registry.npmjs.org` 默认端口与官方包路径
/// （`/@deepseek-ai%2Fdsh`、`/@deepseek-ai%2Fdsh/<规范版本>`，或升级解析器
/// 实际使用的子包版本路径 `/@deepseek-ai%2Fdsh-<合法子包名>/<规范版本>`）；不跟随
/// 重定向（任何 3xx 直接失败）；响应字节受 [maxBytes] 限制；总耗时（连接、
/// 响应头与响应体，含重试与退避）受 [timeout] 限制，超时强制关闭连接。不写入
/// Authorization/Cookie 等任何密钥。
///
/// 仅当请求遇到瞬时 [SocketException]、连接中断类 [HttpException] 或握手期间
/// 连接被切断（[HandshakeException]）时，在总 [timeout] 内按 150ms/400ms 退避最多
/// 重试 [maxRetries] 次（默认 2，传 0 关闭重试）。证书校验失败等其它 TLS/握手错误、
/// HTTP 非 200、重定向、超限以及 JSON/结构/校验错误都不重试。
final class HttpAndroidDshMetadataTransport
    implements AndroidDshMetadataTransport {
  HttpAndroidDshMetadataTransport({
    this.timeout = const Duration(seconds: 20),
    this.maxBytes = 4 * 1024 * 1024,
    Set<String> allowedHosts = const <String>{_registryHost},
    Set<String> allowedSchemes = const <String>{'https'},
    this.allowNonDefaultPort = false,
    this.maxRetries = 2,
    HttpClient Function()? clientFactory,
  })  : allowedHosts = Set<String>.unmodifiable(allowedHosts),
        allowedSchemes = Set<String>.unmodifiable(allowedSchemes),
        _clientFactory = clientFactory ?? HttpClient.new {
    if (timeout <= Duration.zero) {
      throw ArgumentError.value(timeout, 'timeout', 'must be positive');
    }
    if (maxBytes <= 0) {
      throw ArgumentError.value(maxBytes, 'maxBytes', 'must be positive');
    }
    if (maxRetries < 0 || maxRetries > _metadataRetryDelays.length) {
      throw ArgumentError.value(
        maxRetries,
        'maxRetries',
        'must be between 0 and ${_metadataRetryDelays.length}',
      );
    }
    if (this.allowedHosts.isEmpty) {
      throw ArgumentError.value(allowedHosts, 'allowedHosts', 'must not be empty');
    }
    if (this.allowedSchemes.isEmpty ||
        !this.allowedSchemes.every((s) => s == 'http' || s == 'https')) {
      throw ArgumentError.value(
        allowedSchemes,
        'allowedSchemes',
        'must be a non-empty subset of http/https',
      );
    }
  }

  static const String userAgent = 'legado-cross-android-dsh-catalog';

  final Duration timeout;
  final int maxBytes;
  final Set<String> allowedHosts;
  final Set<String> allowedSchemes;

  /// 仅测试用于允许 loopback 非默认端口；默认必须为默认端口。
  final bool allowNonDefaultPort;

  /// 瞬时断连（[SocketException] / 连接中断类 [HttpException]）的最大重试次数。
  ///
  /// 仅作用于本 transport；总耗时仍受 [timeout] 限制，不会因重试延长。
  final int maxRetries;

  /// 创建每次请求使用的 [HttpClient]（仅测试注入 fake；默认 [HttpClient.new]）。
  final HttpClient Function() _clientFactory;

  @override
  Future<String> fetch(Uri uri) async {
    _validateTarget(uri);
    final completer = Completer<String>();
    final stopwatch = Stopwatch()..start();
    var finished = false;
    HttpClient? activeClient;
    Timer? deadlineTimer;
    Timer? retryTimer;
    Completer<void>? retryWait;

    AndroidDshCatalogException buildTimeoutError() {
      final message = 'dsh metadata request timed out after '
          '${timeout.inMilliseconds} ms';
      return AndroidDshCatalogException(
        message,
        cause: TimeoutException(message, timeout),
      );
    }

    void releaseResources() {
      deadlineTimer?.cancel();
      deadlineTimer = null;
      retryTimer?.cancel();
      retryTimer = null;
      final waiting = retryWait;
      retryWait = null;
      if (waiting != null && !waiting.isCompleted) waiting.complete();
      final client = activeClient;
      activeClient = null;
      client?.close(force: true);
    }

    void succeed(String value) {
      if (finished) return;
      finished = true;
      releaseResources();
      completer.complete(value);
    }

    void fail(Object error) {
      if (finished) return;
      finished = true;
      releaseResources();
      completer.completeError(error);
    }

    Future<void> runAttempts() async {
      var retries = 0;
      while (!finished) {
        final remaining = timeout - stopwatch.elapsed;
        if (remaining <= Duration.zero) {
          fail(buildTimeoutError());
          return;
        }
        final client = _clientFactory()..connectionTimeout = remaining;
        activeClient = client;
        try {
          final text = await _fetchWithClassification(client, uri);
          if (finished) return;
          succeed(text);
          return;
        } on AndroidDshCatalogException catch (error) {
          if (finished) return;
          fail(error);
          return;
        } on _TransientMetadataNetworkFailure catch (failure) {
          if (finished) return;
          if (retries >= maxRetries) {
            fail(
              AndroidDshCatalogException(
                'dsh metadata request failed: ${failure.cause}',
                cause: failure.cause,
              ),
            );
            return;
          }
          final delay = _metadataRetryDelays[retries];
          retries++;
          if (identical(activeClient, client)) activeClient = null;
          client.close(force: true);
          final wait = Completer<void>();
          retryWait = wait;
          retryTimer = Timer(delay, () {
            if (!wait.isCompleted) wait.complete();
          });
          await wait.future;
          retryWait = null;
          retryTimer = null;
          if (finished) return;
        } catch (error) {
          if (finished) return;
          fail(
            AndroidDshCatalogException(
              'dsh metadata request failed: $error',
              cause: error,
            ),
          );
          return;
        } finally {
          if (identical(activeClient, client)) activeClient = null;
          client.close(force: true);
        }
      }
    }

    deadlineTimer = Timer(timeout, () => fail(buildTimeoutError()));
    unawaited(runAttempts());
    return completer.future;
  }

  Future<String> _fetchWithClassification(HttpClient client, Uri uri) async {
    try {
      return await _fetch(client, uri);
    } on AndroidDshCatalogException {
      rethrow;
    } on _TransientMetadataNetworkFailure {
      rethrow;
    } catch (error) {
      if (_isTransientMetadataNetworkError(error)) {
        throw _TransientMetadataNetworkFailure(error);
      }
      rethrow;
    }
  }

  void _validateTarget(Uri uri) {
    if (!uri.isAbsolute) {
      throw AndroidDshCatalogException('metadata URI must be absolute');
    }
    if (!allowedSchemes.contains(uri.scheme)) {
      throw AndroidDshCatalogException(
        'metadata scheme not allowed: ${uri.scheme}',
      );
    }
    final host = uri.host.toLowerCase();
    if (host.isEmpty ||
        !allowedHosts.any((allowed) => allowed.toLowerCase() == host)) {
      throw AndroidDshCatalogException('metadata host not allowed: ${uri.host}');
    }
    if (uri.userInfo.isNotEmpty) {
      throw AndroidDshCatalogException('metadata URI must not contain userInfo');
    }
    if (uri.hasQuery || uri.hasFragment) {
      throw AndroidDshCatalogException(
        'metadata URI must not contain query or fragment',
      );
    }
    if (!allowNonDefaultPort) {
      final defaultPort = uri.scheme == 'https' ? 443 : 80;
      if (uri.port != defaultPort) {
        throw AndroidDshCatalogException(
          'metadata URI must use the default port',
        );
      }
    }
    final text = uri.toString();
    if (text.contains(r'\') || text.contains(' ')) {
      throw AndroidDshCatalogException(
        'metadata URI contains unsafe characters',
      );
    }
    final path = uri.path;
    if (path != _packagePath) {
      if (path.startsWith('$_packagePath/')) {
        final version = path.substring(_packagePath.length + 1);
        if (_parseCanonicalVersion(version) == null) {
          throw AndroidDshCatalogException('metadata path not allowed: $path');
        }
      } else if (!_isAllowedSubpackageMetadataPath(path)) {
        throw AndroidDshCatalogException('metadata path not allowed: $path');
      }
    }
  }

  Future<String> _fetch(HttpClient client, Uri uri) async {
    final request = await client.getUrl(uri);
    request.followRedirects = false;
    request.maxRedirects = 0;
    // 保持 HTTP/1.1 持久连接（不发送 Connection: close）：部分网络/CDN 会在
    // 大响应（如 registry packument）发完 body 前断开 Connection: close 的连接，
    // 导致读体阶段抛出 HttpException。连接仍由本次请求独占，完整读体或异常后
    // 由调用方强制关闭 HttpClient。
    request.persistentConnection = true;
    request.headers.set(HttpHeaders.acceptHeader, 'application/json');
    request.headers.set(HttpHeaders.userAgentHeader, userAgent);
    final response = await request.close();
    final status = response.statusCode;
    if (response.isRedirect || (status >= 300 && status < 400)) {
      await _discard(response);
      throw AndroidDshCatalogException(
        'dsh metadata redirect not allowed (HTTP $status)',
      );
    }
    if (status != HttpStatus.ok) {
      await _discard(response);
      throw AndroidDshCatalogException(
        'dsh metadata request failed with HTTP status $status',
      );
    }
    final declaredLength = response.contentLength;
    if (declaredLength > maxBytes) {
      await _discard(response);
      throw AndroidDshCatalogException(
        'dsh metadata exceeded $maxBytes bytes',
      );
    }
    final builder = BytesBuilder(copy: false);
    await for (final chunk in response) {
      if (builder.length + chunk.length > maxBytes) {
        throw AndroidDshCatalogException(
          'dsh metadata exceeded $maxBytes bytes',
        );
      }
      builder.add(chunk);
    }
    final bytes = builder.takeBytes();
    try {
      return utf8.decode(bytes);
    } on FormatException catch (error) {
      throw AndroidDshCatalogException(
        'dsh metadata is not valid UTF-8',
        cause: error,
      );
    }
  }

  Future<void> _discard(HttpClientResponse response) async {
    try {
      final subscription = response.listen((_) {}, onError: (_) {});
      await subscription.cancel();
    } catch (_) {
      // 连接异常时忽略；调用方会强制关闭 HttpClient。
    }
  }
}

/// 已核对（或待安装前核对）的官方 `@deepseek-ai/dsh` npm 包元数据。
///
/// 只描述真实 npm 元数据与 SHA-512 SRI `integrity`：npm registry 不提供
/// 官方 SHA-256，本类型不伪造摘要，也不转换为 `RuntimeRelease`。
final class AndroidDshPackage {
  AndroidDshPackage({
    required this.version,
    required this.uri,
    required this.integrity,
    required Map<String, String> dependencies,
    Map<String, String> optionalDependencies = const <String, String>{},
    required Map<String, String> bin,
    required this.enginesNode,
    this.unpackedSize,
    this.fileCount,
    required Map<String, Object?> metadata,
  })  : dependencies = Map<String, String>.unmodifiable(dependencies),
        optionalDependencies =
            Map<String, String>.unmodifiable(optionalDependencies),
        bin = Map<String, String>.unmodifiable(bin),
        metadata = Map<String, Object?>.unmodifiable(metadata);

  /// npm integrity 使用的算法（registry 仅提供 SHA-512）。
  static const String integrityAlgorithm = 'sha512';

  /// SHA-512 摘要的原始字节数。
  static const int integrityDigestLengthBytes = 64;

  /// 规范 stable/rc 版本号，例如 `0.3.0-rc.4` 或 `0.3.0`。
  final String version;

  /// 官方 tarball URL：`https://registry.npmjs.org/@deepseek-ai/dsh/-/dsh-<version>.tgz`。
  final Uri uri;

  /// npm SRI integrity：`sha512-<base64>`（64 字节摘要）。
  final String integrity;

  /// 上游 `dependencies`（含精确 pin 到 [version] 的 `@deepseek-ai/dsh-*` 内部包）。
  final Map<String, String> dependencies;

  /// 上游 `optionalDependencies`（官方当前为空）。
  final Map<String, String> optionalDependencies;

  /// 上游 `bin` 入口映射（官方为 `{"dsh": "lib/bin.js"}`）。
  final Map<String, String> bin;

  /// 上游 `engines.node` 原始范围表达式。
  final String enginesNode;

  /// 上游 `dist.unpackedSize`（解包后大小，非 tarball 大小）。
  final int? unpackedSize;

  /// 上游 `dist.fileCount`。
  final int? fileCount;

  /// 已核对的完整上游 version manifest（只读顶层视图）。
  final Map<String, Object?> metadata;

  /// 官方 tarball 文件名：`dsh-<version>.tgz`。
  String get tarballFileName => 'dsh-$version.tgz';

  /// `dsh` 入口相对路径（`bin['dsh']`）。
  String? get entryPoint => bin['dsh'];

  /// 去掉 `sha512-` 前缀后的 Base64 摘要文本。
  String get integrityDigestBase64 => integrity.substring('sha512-'.length);

  /// 是否为规范 `sha512-<base64>` SRI（摘要 64 字节、Base64 规范填充）。
  static bool isValidIntegrity(String value) {
    final match = _sha512IntegrityPattern.firstMatch(value);
    if (match == null) return false;
    final digestText = match.group(1)!;
    final List<int> bytes;
    try {
      bytes = base64.decode(digestText);
    } on FormatException {
      return false;
    }
    if (bytes.length != integrityDigestLengthBytes) return false;
    // 拒绝非规范 Base64（填充位必须为零）。
    return base64.encode(bytes) == digestText;
  }

  /// 计算字节内容的 npm 风格 integrity：`sha512-<base64>`。
  static String computeIntegrity(List<int> bytes) =>
      'sha512-${base64.encode(sha512.convert(bytes).bytes)}';

  /// 安装前校验：下载到的 tarball 字节的 SHA-512 必须与 [integrity] 一致，
  /// 否则抛 [AndroidDshIntegrityException]。
  void verifyTarballBytes(List<int> bytes) {
    if (!isValidIntegrity(integrity)) {
      throw AndroidDshIntegrityException(
        'dsh $version integrity is not canonical sha512 SRI: "$integrity"',
      );
    }
    final expected = base64.decode(integrityDigestBase64);
    final actual = sha512.convert(bytes).bytes;
    if (!_constantTimeEquals(expected, actual)) {
      throw AndroidDshIntegrityException(
        'dsh $version tarball sha512 mismatch: expected $integrity, '
        'actual ${computeIntegrity(bytes)}',
      );
    }
  }

  /// 校验字段语义；任何不合法抛 [FormatException]。
  void validate() {
    if (_parseCanonicalVersion(version) == null) {
      throw FormatException(
        'version must be MAJOR.MINOR.PATCH or MAJOR.MINOR.PATCH-rc.N: '
        '"$version"',
      );
    }
    final expectedUri = _officialTarballUrl(version);
    if (uri.toString() != expectedUri) {
      throw FormatException(
        'uri must be the official tarball URL $expectedUri',
      );
    }
    if (!isValidIntegrity(integrity)) {
      throw const FormatException(
        'integrity must be canonical sha512 SRI (64-byte digest)',
      );
    }
    if (dependencies.isEmpty) {
      throw const FormatException('dependencies must not be empty');
    }
    if (bin.isEmpty) {
      throw const FormatException('bin must not be empty');
    }
    for (final entry in <String, String>{
      ...dependencies,
      ...optionalDependencies,
      ...bin,
    }.entries) {
      if (entry.key.isEmpty || entry.value.isEmpty) {
        throw const FormatException(
          'dependency and bin entries must be non-empty',
        );
      }
    }
    if (enginesNode.isEmpty) {
      throw const FormatException('enginesNode must not be empty');
    }
    if (unpackedSize != null && unpackedSize! <= 0) {
      throw const FormatException('unpackedSize must be positive');
    }
    if (fileCount != null && fileCount! <= 0) {
      throw const FormatException('fileCount must be positive');
    }
  }
}

/// Android 内置 dsh 独立更新策略：只在入口与依赖闭包已知兼容时提供更新。
///
/// [knownDependencyVersions] 是 APK 内置（首装 pin）的第三方依赖闭包版本；
/// 候选版本声明的非 `@deepseek-ai/dsh-*` 依赖必须都在闭包中且被该版本满足。
/// `@deepseek-ai/dsh-*` 内部包必须精确 pin 到候选版本自身。
final class AndroidDshUpdatePolicy {
  AndroidDshUpdatePolicy({
    required Map<String, String> knownDependencyVersions,
    this.binName = 'dsh',
    this.binEntry = 'lib/bin.js',
    this.profileBootEntry = './lib/profile-boot.js',
  }) : knownDependencyVersions =
            Map<String, String>.unmodifiable(knownDependencyVersions) {
    if (this.knownDependencyVersions.isEmpty) {
      throw ArgumentError.value(
        knownDependencyVersions,
        'knownDependencyVersions',
        'must not be empty',
      );
    }
    for (final entry in this.knownDependencyVersions.entries) {
      if (entry.key.isEmpty ||
          entry.key.trim() != entry.key ||
          _parseSemVer(entry.value) == null ||
          entry.value.contains('+')) {
        throw ArgumentError.value(
          knownDependencyVersions,
          'knownDependencyVersions',
          'invalid entry "${entry.key}": "${entry.value}"',
        );
      }
    }
  }

  /// 官方 `0.3.0-rc.3` / `0.3.0-rc.4` 元数据核对得到的内置闭包
  /// （8 个非 `@deepseek-ai/dsh-*` 直接依赖；其余 90 个内部包精确 pin 自身版本）。
  static final AndroidDshUpdatePolicy known = AndroidDshUpdatePolicy(
    knownDependencyVersions: const <String, String>{
      'js-yaml': '4.3.2',
      'commander': '15.0.0',
      '@deepseek-ai/cordis': '4.2.1',
      '@deepseek-ai/schemastery': '3.20.1',
      'node-addon-require-builtin': '0.1.10',
      '@deepseek-ai/cordis-plugin-timer': '1.3.1',
      '@deepseek-ai/cordis-plugin-loader': '1.2.1',
      '@deepseek-ai/cordis-plugin-include': '1.2.1',
    },
  );

  /// 内置依赖闭包的精确版本（依赖名 → 版本）。
  final Map<String, String> knownDependencyVersions;

  /// 唯一允许的 bin 名称。
  final String binName;

  /// [binName] 指向的入口相对路径。
  final String binEntry;

  /// `exports["./profile-boot"].default` 的已知入口路径。
  final String profileBootEntry;
}

/// 官方 `@deepseek-ai/dsh` npm 元数据发现与校验。
///
/// 仅请求 `https://registry.npmjs.org/@deepseek-ai%2Fdsh`（完整 packument）
/// 与必要时的 `/@deepseek-ai%2Fdsh/<version>`；只接受 MIT、官方精确 tarball、
/// 规范 SHA-512 SRI、未 deprecated、仅规范 stable/rc、Node 24.24.0 兼容且
/// 入口/依赖闭包已知兼容的版本。不访问任何密钥、不执行任何 npm 包。
final class AndroidDshCatalog {
  AndroidDshCatalog({
    AndroidDshMetadataTransport? transport,
    this.timeout = const Duration(seconds: 20),
    this.maxMetadataBytes = 4 * 1024 * 1024,
    AndroidDshUpdatePolicy? policy,
    this.nodeVersion = androidEmbeddedNodeVersion,
  })  : _transport = transport ??
            HttpAndroidDshMetadataTransport(
              timeout: timeout,
              maxBytes: maxMetadataBytes,
            ),
        policy = policy ?? AndroidDshUpdatePolicy.known {
    if (timeout <= Duration.zero) {
      throw ArgumentError.value(timeout, 'timeout', 'must be positive');
    }
    if (maxMetadataBytes <= 0) {
      throw ArgumentError.value(
        maxMetadataBytes,
        'maxMetadataBytes',
        'must be positive',
      );
    }
    if (!_canonicalNodeVersionPattern.hasMatch(nodeVersion)) {
      throw ArgumentError.value(
        nodeVersion,
        'nodeVersion',
        'must be MAJOR.MINOR.PATCH',
      );
    }
  }

  /// 官方完整 packument 元数据 URI。
  static final Uri metadataUri =
      Uri.parse('https://$_registryHost$_packagePath');

  /// 单个版本的官方元数据 URI（`/@deepseek-ai%2Fdsh/<version>`）。
  static Uri versionMetadataUri(String version) {
    if (_parseCanonicalVersion(version) == null) {
      throw FormatException('invalid dsh version: "$version"');
    }
    return Uri.parse('https://$_registryHost$_packagePath/$version');
  }

  final AndroidDshMetadataTransport _transport;
  final Duration timeout;
  final int maxMetadataBytes;
  final AndroidDshUpdatePolicy policy;

  /// 内嵌 Node 版本（默认 [androidEmbeddedNodeVersion]）。
  final String nodeVersion;

  /// 返回严格高于 [currentVersion] 的最新兼容官方版本；没有可用更新返回 `null`。
  ///
  /// 以官方 `dist-tags.latest` 为上限：只选择不高于 latest 的候选，避免把仅
  /// 属于 next/alpha 等频道的版本（如仅 next 的 rc）推给用户。`dist-tags`
  /// 缺失/非对象、`latest` 缺失/非字符串/非规范 stable-rc，或 `latest` 指向
  /// 未发布版本（不在 `versions` 中）时停止本次检查并抛
  /// [AndroidDshCatalogException]（不推荐 next 等非默认渠道）。
  /// 当前为稳定版时只跟随稳定版（不自动转 rc）；当前为 rc 时可跟随更高 rc
  /// 或稳定版。alpha/beta 等非规范预发布永不选择；不合法、deprecated、
  /// 入口/依赖闭包不兼容或 Node 不兼容的候选会被跳过。
  /// [currentVersion] 非规范 stable/rc 抛 [FormatException]；源/协议错误抛
  /// [AndroidDshCatalogException]。
  Future<AndroidDshPackage?> check(String currentVersion) async {
    if (_parseCanonicalVersion(currentVersion) == null) {
      throw FormatException(
        'invalid current dsh version: "$currentVersion"',
      );
    }
    final currentIsRc = _isRcVersion(currentVersion);
    final text = await _fetchText(metadataUri);
    final Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException catch (error) {
      throw AndroidDshCatalogException(
        'dsh metadata is not valid JSON',
        cause: error,
      );
    }
    if (decoded is! Map) {
      throw AndroidDshCatalogException(
        'dsh metadata must be a JSON object',
      );
    }
    final packument = <String, Object?>{};
    for (final entry in decoded.entries) {
      if (entry.key is! String) {
        throw AndroidDshCatalogException(
          'dsh metadata keys must be strings',
        );
      }
      packument[entry.key as String] = entry.value;
    }
    if (packument['name'] != _packageName) {
      throw AndroidDshCatalogException(
        'dsh metadata name must be $_packageName',
      );
    }
    final versions = packument['versions'];
    if (versions is! Map) {
      throw AndroidDshCatalogException(
        'dsh metadata.versions must be an object',
      );
    }

    // 官方默认推荐渠道：dist-tags.latest 必须存在、为规范 stable/rc 且
    // 指向已发布版本；否则停止本次检查，不回退去追 next 等非默认频道。
    final rawDistTags = packument['dist-tags'];
    if (rawDistTags is! Map) {
      throw AndroidDshCatalogException(
        'dsh metadata.dist-tags must be an object with latest',
      );
    }
    final rawLatest = rawDistTags['latest'];
    final latestTag =
        rawLatest is String ? _parseCanonicalVersion(rawLatest) : null;
    if (latestTag == null) {
      throw AndroidDshCatalogException(
        'dsh metadata.dist-tags.latest must be a canonical stable/rc version',
      );
    }
    if (!versions.containsKey(latestTag)) {
      throw AndroidDshCatalogException(
        'dsh metadata.dist-tags.latest "$latestTag" is not a published version',
      );
    }

    AndroidDshPackage? best;
    for (final entry in versions.entries) {
      final rawVersion = entry.key;
      if (rawVersion is! String) continue;
      final version = _parseCanonicalVersion(rawVersion);
      // 非规范版本（alpha/beta 等）永不选择。
      if (version == null) continue;
      // 只允许升级：候选必须严格高于当前版本。
      if (compareRuntimeVersions(version, currentVersion) <= 0) continue;
      // 不越过官方 latest 频道上限（如仅 next 的更高 rc）。
      if (compareRuntimeVersions(version, latestTag) > 0) continue;
      // 当前为稳定版时只跟随稳定版，不自动转 rc。
      if (!currentIsRc && _isRcVersion(version)) continue;
      if (best != null &&
          compareRuntimeVersions(version, best.version) <= 0) {
        continue;
      }
      final AndroidDshPackage candidate;
      try {
        candidate = _parseVerifiedManifest(
          raw: entry.value,
          expectedVersion: version,
          policy: policy,
          nodeVersion: nodeVersion,
        );
      } on AndroidDshCatalogException {
        // 不合法/不兼容的候选跳过，继续寻找更低的兼容版本。
        continue;
      }
      best = candidate;
    }
    return best;
  }

  /// 获取并校验指定规范版本（`MAJOR.MINOR.PATCH` 或 `MAJOR.MINOR.PATCH-rc.N`）。
  ///
  /// 请求 `/@deepseek-ai%2Fdsh/<version>`；版本号非规范抛 [FormatException]，
  /// 元数据不合法/不兼容抛 [AndroidDshCatalogException]。
  Future<AndroidDshPackage> getVersion(String version) async {
    final canonical = _parseCanonicalVersion(version);
    if (canonical == null) {
      throw FormatException('invalid dsh version: "$version"');
    }
    final text = await _fetchText(versionMetadataUri(canonical));
    final Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException catch (error) {
      throw AndroidDshCatalogException(
        'dsh metadata is not valid JSON',
        cause: error,
      );
    }
    return _parseVerifiedManifest(
      raw: decoded,
      expectedVersion: canonical,
      policy: policy,
      nodeVersion: nodeVersion,
    );
  }

  Future<String> _fetchText(Uri uri) async {
    final String text;
    try {
      text = await _transport.fetch(uri).timeout(
        timeout,
        onTimeout: () {
          throw AndroidDshCatalogException(
            'dsh metadata request timed out after ${timeout.inMilliseconds} ms',
            cause: TimeoutException('dsh metadata request timed out', timeout),
          );
        },
      );
    } on AndroidDshCatalogException {
      rethrow;
    } on TimeoutException catch (error) {
      throw AndroidDshCatalogException(
        'dsh metadata request timed out after ${timeout.inMilliseconds} ms',
        cause: error,
      );
    } catch (error) {
      throw AndroidDshCatalogException(
        'dsh metadata request failed: $error',
        cause: error,
      );
    }
    if (utf8.encode(text).length > maxMetadataBytes) {
      throw AndroidDshCatalogException(
        'dsh metadata exceeded $maxMetadataBytes bytes',
      );
    }
    return text;
  }

  AndroidDshPackage _parseVerifiedManifest({
    required Object? raw,
    required String expectedVersion,
    required AndroidDshUpdatePolicy policy,
    required String nodeVersion,
  }) {
    AndroidDshCatalogException reject(String reason) =>
        AndroidDshCatalogException('dsh $expectedVersion rejected: $reason');

    if (raw is! Map) throw reject('manifest must be a JSON object');
    final manifest = <String, Object?>{};
    for (final entry in raw.entries) {
      final key = entry.key;
      if (key is! String) throw reject('manifest keys must be strings');
      manifest[key] = entry.value;
    }
    if (manifest['name'] != _packageName) {
      throw reject('name must be $_packageName');
    }
    if (manifest['version'] != expectedVersion) {
      throw reject('version must be $expectedVersion');
    }
    if (manifest['license'] != 'MIT') throw reject('license must be MIT');
    final deprecated = manifest['deprecated'];
    if (deprecated != null && !(deprecated is String && deprecated.isEmpty)) {
      throw reject('deprecated versions are not accepted');
    }
    if (manifest['type'] != 'module') throw reject('type must be module');

    // 已知入口：bin 只有 dsh -> lib/bin.js；exports 含已知入口映射。
    final rawBin = manifest['bin'];
    if (rawBin is! Map) throw reject('bin must be an object');
    final bin = _stringMap(rawBin);
    if (bin == null ||
        bin.length != 1 ||
        bin[policy.binName] != policy.binEntry) {
      throw reject(
        'bin must be exactly {"${policy.binName}": "${policy.binEntry}"}',
      );
    }
    final rawExports = manifest['exports'];
    if (rawExports is! Map) throw reject('exports must be an object');
    if (rawExports['./lib/*'] != './lib/*') {
      throw reject('exports must map "./lib/*"');
    }
    if (rawExports['./package.json'] != './package.json') {
      throw reject('exports must map "./package.json"');
    }
    final profileBoot = rawExports['./profile-boot'];
    if (profileBoot is! Map ||
        profileBoot['default'] != policy.profileBootEntry) {
      throw reject(
        'exports "./profile-boot" default must be "${policy.profileBootEntry}"',
      );
    }

    // Node 兼容：engines.node 必须被内嵌 Node 版本满足。
    final rawEngines = manifest['engines'];
    if (rawEngines is! Map) throw reject('engines must be an object');
    final enginesNode = rawEngines['node'];
    if (enginesNode is! String || enginesNode.isEmpty) {
      throw reject('engines.node must be a non-empty string');
    }
    if (!_satisfiesRange(nodeVersion, enginesNode)) {
      throw reject(
        'engines.node "$enginesNode" is not satisfied by embedded Node '
        '$nodeVersion',
      );
    }

    // 平台限制：Android 无 npm os/cpu 声明，任何非空限制都拒绝。
    for (final key in const <String>['os', 'cpu']) {
      final value = manifest[key];
      if (value == null) continue;
      if (value is! List || value.isNotEmpty) {
        throw reject('$key restrictions are not supported');
      }
    }

    // 官方精确 tarball 与规范 SHA-512 integrity。
    final rawDist = manifest['dist'];
    if (rawDist is! Map) throw reject('dist must be an object');
    final tarball = rawDist['tarball'];
    final expectedTarball = _officialTarballUrl(expectedVersion);
    if (tarball is! String || tarball != expectedTarball) {
      throw reject('dist.tarball must be $expectedTarball');
    }
    final tarballUri = Uri.parse(tarball);
    if (tarballUri.scheme != 'https' ||
        tarballUri.host != _registryHost ||
        tarballUri.port != 443 ||
        tarballUri.userInfo.isNotEmpty ||
        tarballUri.hasQuery ||
        tarballUri.hasFragment) {
      throw reject(
        'dist.tarball must be an official https tarball URL without query/auth',
      );
    }
    final integrity = rawDist['integrity'];
    if (integrity is! String || !AndroidDshPackage.isValidIntegrity(integrity)) {
      throw reject('dist.integrity must be canonical sha512 SRI');
    }
    final rawFileCount = rawDist['fileCount'];
    if (rawFileCount != null && (rawFileCount is! int || rawFileCount <= 0)) {
      throw reject('dist.fileCount must be a positive integer');
    }
    final rawUnpackedSize = rawDist['unpackedSize'];
    if (rawUnpackedSize != null &&
        (rawUnpackedSize is! int || rawUnpackedSize <= 0)) {
      throw reject('dist.unpackedSize must be a positive integer');
    }

    // 依赖闭包：内部包精确 pin 自身版本；第三方依赖必须在内置闭包中且被满足。
    final rawDependencies = manifest['dependencies'];
    final dependencies =
        rawDependencies is Map ? _stringMap(rawDependencies) : null;
    if (dependencies == null || dependencies.isEmpty) {
      throw reject('dependencies must be a non-empty string map');
    }
    _checkDependencyClosure(dependencies, expectedVersion, policy, reject);

    var optionalDependencies = const <String, String>{};
    final rawOptional = manifest['optionalDependencies'];
    if (rawOptional != null) {
      final parsed = rawOptional is Map ? _stringMap(rawOptional) : null;
      if (parsed == null) {
        throw reject('optionalDependencies must be a string map');
      }
      _checkDependencyClosure(parsed, expectedVersion, policy, reject);
      optionalDependencies = parsed;
    }

    final rawPeer = manifest['peerDependencies'];
    if (rawPeer != null) {
      if (rawPeer is! Map) throw reject('peerDependencies must be an object');
      if (rawPeer.isNotEmpty) {
        throw reject('peerDependencies are not supported by the built-in closure');
      }
    }

    return AndroidDshPackage(
      version: expectedVersion,
      uri: tarballUri,
      integrity: integrity,
      dependencies: dependencies,
      optionalDependencies: optionalDependencies,
      bin: bin,
      enginesNode: enginesNode,
      unpackedSize: rawUnpackedSize as int?,
      fileCount: rawFileCount as int?,
      metadata: manifest,
    );
  }
}

/// 仅允许升级解析器实际使用的子包版本元数据路径：
/// `/@deepseek-ai%2Fdsh-<合法子包名>/<规范版本>`。
///
/// 子包名规则与 `android_dsh_upgrade.dart` 的 `_isDshSubpackageName` 保持一致：
/// 小写字母/数字开头，后续仅小写字母、数字、`.`、`_`、`-`，不以 `.` 结尾、
/// 不含 `..`，完整包名不超过 214 字符；版本只接受规范 stable/rc。
bool _isAllowedSubpackageMetadataPath(String path) {
  if (!path.startsWith(_subpackagePathPrefix)) return false;
  final rest = path.substring(_subpackagePathPrefix.length);
  final slash = rest.indexOf('/');
  if (slash <= 0 || slash != rest.lastIndexOf('/')) return false;
  final name = rest.substring(0, slash);
  final version = rest.substring(slash + 1);
  if (!_subpackageNamePattern.hasMatch(name)) return false;
  if (name.endsWith('.') || name.contains('..')) return false;
  if ('@deepseek-ai/dsh-$name'.length > 214) return false;
  return _parseCanonicalVersion(version) != null;
}

String _officialTarballUrl(String version) =>
    'https://$_registryHost$_tarballPathPrefix$version.tgz';

bool _isRcVersion(String canonicalVersion) =>
    canonicalVersion.contains('-rc.');

/// 严格解析规范 stable/rc 版本；不合法返回 `null`。
String? _parseCanonicalVersion(String value) =>
    _canonicalVersionPattern.hasMatch(value) ? value : null;

Map<String, String>? _stringMap(Map<dynamic, dynamic> raw) {
  final result = <String, String>{};
  for (final entry in raw.entries) {
    final key = entry.key;
    final value = entry.value;
    if (key is! String || key.isEmpty || value is! String || value.isEmpty) {
      return null;
    }
    result[key] = value;
  }
  return result;
}

void _checkDependencyClosure(
  Map<String, String> dependencies,
  String version,
  AndroidDshUpdatePolicy policy,
  AndroidDshCatalogException Function(String reason) reject,
) {
  for (final entry in dependencies.entries) {
    final name = entry.key;
    final range = entry.value;
    if (name.startsWith('@deepseek-ai/dsh-')) {
      if (range != version) {
        throw reject('dependency $name must be pinned to $version (got "$range")');
      }
      continue;
    }
    final known = policy.knownDependencyVersions[name];
    if (known == null) {
      throw reject('dependency $name is not in the built-in dependency closure');
    }
    if (!_satisfiesRange(known, range)) {
      throw reject(
        'dependency $name range "$range" is not satisfied by built-in $known',
      );
    }
  }
}

bool _constantTimeEquals(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  var difference = 0;
  for (var i = 0; i < a.length; i++) {
    difference |= a[i] ^ b[i];
  }
  return difference == 0;
}

final class _SemVer implements Comparable<_SemVer> {
  const _SemVer(this.major, this.minor, this.patch, [this.prerelease = '']);

  final int major;
  final int minor;
  final int patch;

  /// 空串表示稳定版；否则为 `-` 之后的预发布标识（如 `rc.3`）。
  final String prerelease;

  @override
  int compareTo(_SemVer other) {
    if (major != other.major) return major.compareTo(other.major);
    if (minor != other.minor) return minor.compareTo(other.minor);
    if (patch != other.patch) return patch.compareTo(other.patch);
    if (prerelease == other.prerelease) return 0;
    // 同一数字三段下，稳定版高于任意预发布版。
    if (prerelease.isEmpty) return 1;
    if (other.prerelease.isEmpty) return -1;
    final left = prerelease.split('.');
    final right = other.prerelease.split('.');
    final length = left.length < right.length ? left.length : right.length;
    for (var i = 0; i < length; i++) {
      final a = int.tryParse(left[i]);
      final b = int.tryParse(right[i]);
      final int order;
      if (a != null && b != null) {
        order = a.compareTo(b);
      } else if (a != null) {
        order = -1;
      } else if (b != null) {
        order = 1;
      } else {
        order = left[i].compareTo(right[i]);
      }
      if (order != 0) return order;
    }
    return left.length.compareTo(right.length);
  }
}

_SemVer? _parseSemVer(String value) {
  final match = _semVerPattern.firstMatch(value);
  if (match == null) return null;
  final major = int.tryParse(match.group(1)!);
  final minor = int.tryParse(match.group(2)!);
  final patch = int.tryParse(match.group(3)!);
  if (major == null || minor == null || patch == null) return null;
  return _SemVer(major, minor, patch, match.group(4) ?? '');
}

final class _PartialVersion {
  const _PartialVersion(this.major, this.minor, this.patch, this.prerelease);

  final int? major;
  final int? minor;
  final int? patch;
  final String prerelease;

  bool get isAny => major == null;

  bool get isComplete => major != null && minor != null && patch != null;

  _SemVer get lower => _SemVer(major ?? 0, minor ?? 0, patch ?? 0, prerelease);

  /// 部分版本（`=1.2`、`>1.2`、`<=1.2`）的排他上界。
  _SemVer get nextUpper {
    final majorValue = major!;
    if (minor == null) return _SemVer(majorValue + 1, 0, 0);
    if (patch == null) return _SemVer(majorValue, minor! + 1, 0);
    return _SemVer(majorValue, minor!, patch! + 1);
  }

  _SemVer get caretUpper {
    final majorValue = major!;
    if (majorValue > 0) return _SemVer(majorValue + 1, 0, 0);
    final minorValue = minor;
    if (minorValue == null) return const _SemVer(1, 0, 0);
    if (minorValue > 0) return _SemVer(0, minorValue + 1, 0);
    final patchValue = patch;
    if (patchValue == null) return const _SemVer(0, 1, 0);
    return _SemVer(0, 0, patchValue + 1);
  }

  _SemVer get tildeUpper {
    final majorValue = major!;
    if (minor == null) return _SemVer(majorValue + 1, 0, 0);
    return _SemVer(majorValue, minor! + 1, 0);
  }
}

_PartialVersion? _parsePartialVersion(String value) {
  var text = value;
  final buildIndex = text.indexOf('+');
  if (buildIndex >= 0) text = text.substring(0, buildIndex);
  var prerelease = '';
  final dashIndex = text.indexOf('-');
  if (dashIndex >= 0) {
    prerelease = text.substring(dashIndex + 1);
    text = text.substring(0, dashIndex);
    if (!_prereleaseIdentifierPattern.hasMatch(prerelease)) return null;
  }
  final parts = text.split('.');
  if (parts.isEmpty || parts.length > 3) return null;
  final numbers = <int?>[];
  var seenWildcard = false;
  for (final part in parts) {
    if (part == 'x' || part == 'X' || part == '*') {
      seenWildcard = true;
      numbers.add(null);
      continue;
    }
    if (seenWildcard || !_rangeNumberPattern.hasMatch(part)) return null;
    final parsed = int.tryParse(part);
    if (parsed == null) return null;
    numbers.add(parsed);
  }
  final major = numbers[0];
  final minor = numbers.length > 1 ? numbers[1] : null;
  final patch = numbers.length > 2 ? numbers[2] : null;
  if (prerelease.isNotEmpty && (major == null || minor == null || patch == null)) {
    return null;
  }
  return _PartialVersion(major, minor, patch, prerelease);
}

/// 判断具体版本是否满足 npm 风格范围（`||`、空白 AND、`^`、`~`、比较符）。
///
/// 只用于评估具体稳定版本（内嵌 Node 与内置闭包版本）；非法范围返回 `false`。
bool _satisfiesRange(String version, String range) {
  final target = _parseSemVer(version);
  if (target == null) return false;
  for (final alternative in range.split('||')) {
    if (_satisfiesAlternative(target, alternative.trim())) return true;
  }
  return false;
}

bool _satisfiesAlternative(_SemVer target, String alternative) {
  if (alternative.isEmpty) return false;
  final rawTokens = alternative.split(RegExp(r'\s+'));
  final tokens = <String>[];
  for (var i = 0; i < rawTokens.length; i++) {
    final token = rawTokens[i];
    if (token.isEmpty) continue;
    if (_comparatorOperators.contains(token)) {
      if (i + 1 >= rawTokens.length) return false;
      i++;
      tokens.add('$token${rawTokens[i]}');
    } else {
      tokens.add(token);
    }
  }
  if (tokens.isEmpty) return false;
  for (final token in tokens) {
    if (!_satisfiesComparator(target, token)) return false;
  }
  return true;
}

bool _satisfiesComparator(_SemVer target, String token) {
  if (token == '*' || token == 'x' || token == 'X') return true;
  var operator = '';
  for (final candidate in _comparatorOperators) {
    if (token.startsWith(candidate)) {
      operator = candidate;
      break;
    }
  }
  final partial = _parsePartialVersion(token.substring(operator.length));
  if (partial == null) return false;
  if (partial.isAny) {
    return operator.isEmpty ||
        operator == '=' ||
        operator == '^' ||
        operator == '~';
  }
  final lower = partial.lower;
  switch (operator) {
    case '':
    case '=':
      if (partial.isComplete) return target.compareTo(lower) == 0;
      return target.compareTo(lower) >= 0 &&
          target.compareTo(partial.nextUpper) < 0;
    case '>=':
      return target.compareTo(lower) >= 0;
    case '<':
      return target.compareTo(lower) < 0;
    case '>':
      if (partial.isComplete) return target.compareTo(lower) > 0;
      return target.compareTo(partial.nextUpper) >= 0;
    case '<=':
      if (partial.isComplete) return target.compareTo(lower) <= 0;
      return target.compareTo(partial.nextUpper) < 0;
    case '^':
      return target.compareTo(lower) >= 0 &&
          target.compareTo(partial.caretUpper) < 0;
    case '~':
      return target.compareTo(lower) >= 0 &&
          target.compareTo(partial.tildeUpper) < 0;
  }
  return false;
}
