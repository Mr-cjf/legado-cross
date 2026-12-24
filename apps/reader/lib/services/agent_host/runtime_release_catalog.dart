import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'agent_host_errors.dart';

/// 官方 PyPI 发行包名。
const String _packageName = 'deepseek-harness-runtime-bin';

/// wheel 文件名前缀（PyPI 规范化后的包名）。
const String _wheelPrefix = 'deepseek_harness_runtime_bin';

/// 官方 wheel 的 python / ABI 标签。
const String _wheelPyAbiTag = 'py3-none';

/// 官方制品托管主机。
const String _artifactHost = 'files.pythonhosted.org';

/// 官方元数据托管主机。
const String _metadataHost = 'pypi.org';

const String _numPattern = r'(?:0|[1-9][0-9]{0,8})';

/// 版本号：`MAJOR.MINOR.PATCH`，可选上游 `rcN` 或 `-rc.N` 后缀。
final RegExp _anyVersionPattern = RegExp(
  '^($_numPattern)\\.($_numPattern)\\.($_numPattern)'
  '(?:-rc\\.($_numPattern)|rc($_numPattern))?\$',
);

/// PyPI 规范发行版本：`MAJOR.MINOR.PATCH` 或 `MAJOR.MINOR.PATCHrcN`。
final RegExp _distributionVersionPattern = RegExp(
  '^($_numPattern)\\.($_numPattern)\\.($_numPattern)(?:rc($_numPattern))?\$',
);

/// runtime 版本：`MAJOR.MINOR.PATCH` 或 `MAJOR.MINOR.PATCH-rc.N`。
final RegExp _runtimeVersionPattern = RegExp(
  '^($_numPattern)\\.($_numPattern)\\.($_numPattern)(?:-rc\\.($_numPattern))?\$',
);

final RegExp _sha256Pattern = RegExp(r'^[0-9a-f]{64}$');

/// Android JS runtime 的官方 npm registry 主机。
const String _npmRegistryHost = 'registry.npmjs.org';

/// Android JS runtime 的 npm 包路径前缀。
const String _npmPackagePath = '/@deepseek-ai/dsh/-/';

/// npm sha512 SRI 完整性值（`sha512-<base64>`）。
final RegExp _sha512IntegrityPattern = RegExp(r'^sha512-([A-Za-z0-9+/]+={0,2})$');

/// 校验 `sha512-<规范 base64（64 字节）>`：必须解码为 64 字节且重新编码完全一致。
bool _isCanonicalSha512Integrity(String value) {
  final match = _sha512IntegrityPattern.firstMatch(value);
  if (match == null) return false;
  final body = match.group(1)!;
  final List<int> bytes;
  try {
    bytes = base64Decode(body);
  } on FormatException {
    return false;
  }
  if (bytes.length != 64) return false;
  return base64Encode(bytes) == body;
}

final class _ParsedVersion implements Comparable<_ParsedVersion> {
  const _ParsedVersion(this.major, this.minor, this.patch, this.rc);

  final int major;
  final int minor;
  final int patch;

  /// `null` 表示稳定版；非空表示 rc 序号。
  final int? rc;

  bool get isPrerelease => rc != null;

  String get runtimeVersion =>
      rc == null ? '$major.$minor.$patch' : '$major.$minor.$patch-rc.$rc';

  String get distributionVersion =>
      rc == null ? '$major.$minor.$patch' : '$major.$minor.${patch}rc$rc';

  @override
  int compareTo(_ParsedVersion other) {
    if (major != other.major) return major.compareTo(other.major);
    if (minor != other.minor) return minor.compareTo(other.minor);
    if (patch != other.patch) return patch.compareTo(other.patch);
    final left = rc;
    final right = other.rc;
    if (left == null && right == null) return 0;
    // 同一数字三段下，稳定版高于任意 rc 预发布版。
    if (left == null) return 1;
    if (right == null) return -1;
    return left.compareTo(right);
  }
}

_ParsedVersion? _parseAnyVersion(String value) {
  final match = _anyVersionPattern.firstMatch(value);
  if (match == null) return null;
  final rcText = match.group(4) ?? match.group(5);
  return _ParsedVersion(
    int.parse(match.group(1)!),
    int.parse(match.group(2)!),
    int.parse(match.group(3)!),
    rcText == null ? null : int.parse(rcText),
  );
}

_ParsedVersion? _parseRuntimeVersion(String value) {
  final match = _runtimeVersionPattern.firstMatch(value);
  if (match == null) return null;
  final rcText = match.group(4);
  return _ParsedVersion(
    int.parse(match.group(1)!),
    int.parse(match.group(2)!),
    int.parse(match.group(3)!),
    rcText == null ? null : int.parse(rcText),
  );
}

_ParsedVersion? _parseDistributionVersion(String value) {
  final match = _distributionVersionPattern.firstMatch(value);
  if (match == null) return null;
  final rcText = match.group(4);
  return _ParsedVersion(
    int.parse(match.group(1)!),
    int.parse(match.group(2)!),
    int.parse(match.group(3)!),
    rcText == null ? null : int.parse(rcText),
  );
}

/// 平台/架构到官方 wheel 平台标签的映射。
///
/// 仅 `win/x64`、`linux/x64`、`linux/arm64` 有官方 wheel；`android` 等平台
/// 不映射到 Linux wheel（Linux manylinux wheel 仅可作为元数据引用，绝不
/// 当作 Android 原生可执行文件）。
String? _wheelTagFor(String platform, String arch) {
  if (platform == 'win' && arch == 'x64') return 'win_amd64';
  if (platform == 'linux' && arch == 'x64') return 'manylinux_2_28_x86_64';
  if (platform == 'linux' && arch == 'arm64') return 'manylinux_2_28_aarch64';
  return null;
}

/// 校验官方制品 URL：仅允许 `https://files.pythonhosted.org/.../<fileName>`，
/// 拒绝 userInfo、query、fragment、非默认端口、编码/反斜杠/穿越路径。
bool _isOfficialArtifactUri(Uri uri, String expectedFileName) {
  if (uri.scheme != 'https' || uri.host != _artifactHost) return false;
  if (uri.userInfo.isNotEmpty || uri.hasQuery || uri.hasFragment) return false;
  if (uri.port != 443) return false;
  final text = uri.toString();
  if (!text.startsWith('https://$_artifactHost/')) return false;
  if (text.contains('%') || text.contains(r'\') || text.contains('@')) {
    return false;
  }
  final path = uri.path;
  if (!path.startsWith('/') || path.contains('//')) return false;
  final segments = path.split('/');
  for (var i = 1; i < segments.length; i++) {
    final segment = segments[i];
    if (segment.isEmpty || segment == '.' || segment == '..') return false;
  }
  return segments.last == expectedFileName;
}

/// 比较两个 runtime 版本号。
///
/// 接受 `MAJOR.MINOR.PATCH`、上游 `MAJOR.MINOR.PATCHrcN` 与 runtime 形式
/// `MAJOR.MINOR.PATCH-rc.N`；按数字逐段比较（非字典序），同一数字三段下
/// 稳定版高于 rc，rc 序号按数字比较。返回负数 / 0 / 正数。格式非法抛
/// [FormatException]。
int compareRuntimeVersions(String a, String b) {
  final left = _parseAnyVersion(a);
  if (left == null) {
    throw FormatException('invalid runtime version: "$a"');
  }
  final right = _parseAnyVersion(b);
  if (right == null) {
    throw FormatException('invalid runtime version: "$b"');
  }
  return left.compareTo(right);
}

/// 单个官方发行版制品（wheel 或 Android npm tgz）的元数据（不包含下载内容）。
final class RuntimeRelease {
  const RuntimeRelease({
    required this.runtimeVersion,
    required this.distributionVersion,
    required this.platform,
    required this.arch,
    required this.uri,
    required this.sizeBytes,
    required this.sha256,
    this.unpackedBytes,
    this.npmIntegrity,
  });

  /// Android JS runtime 的 npm 发行包（`@deepseek-ai/dsh` tgz）。
  ///
  /// [version] 同时作为 runtimeVersion 与 distributionVersion，必须为规范
  /// `MAJOR.MINOR.PATCH[-rc.N]`；[integrity] 为 npm 的 sha512 SRI 值。
  /// [unpackedBytes] 为解包后预期大小，0 表示未知。npm 只提供 sha512 SRI，
  /// 因此 `sha256` 为空串、`sizeBytes` 为 0（压缩大小未知）。
  factory RuntimeRelease.androidNpm({
    required String version,
    required String integrity,
    int unpackedBytes = 0,
  }) {
    final fileName = 'dsh-$version.tgz';
    return RuntimeRelease(
      runtimeVersion: version,
      distributionVersion: version,
      platform: 'android',
      arch: 'js',
      uri: Uri.parse('https://$_npmRegistryHost$_npmPackagePath$fileName'),
      sizeBytes: 0,
      sha256: '',
      unpackedBytes: unpackedBytes,
      npmIntegrity: integrity,
    );
  }

  /// 单个制品大小硬上限（256 MiB）；实际发现策略可再收紧。
  static const int maxArtifactSizeBytes = 256 * 1024 * 1024;

  /// Android npm 包解包后预期大小硬上限（64 MiB）；0 表示未知。
  static const int maxUnpackedBytes = 64 * 1024 * 1024;

  final String runtimeVersion;
  final String distributionVersion;
  final String platform;
  final String arch;
  final Uri uri;

  /// wheel 为压缩制品大小；Android npm 包固定为 0（压缩大小未知）。
  final int sizeBytes;

  /// wheel 为 SHA-256；Android npm 包固定为空串（npm 仅有 sha512 SRI）。
  final String sha256;

  /// Android npm 包解包后预期大小；null 或 0 表示未知。仅 Android npm 使用。
  final int? unpackedBytes;

  /// Android npm 包的 sha512 SRI 完整性值。仅 Android npm 使用。
  final String? npmIntegrity;

  /// 是否为 Android JS npm 发行包。
  bool get isAndroidNpm => platform == 'android' && arch == 'js';

  /// 由字段推导的官方制品文件名。
  String get fileName {
    if (isAndroidNpm) return 'dsh-$distributionVersion.tgz';
    final tag = _wheelTagFor(platform, arch);
    if (tag == null) {
      throw FormatException(
        'unsupported runtime release platform/arch: $platform/$arch',
      );
    }
    return '$_wheelPrefix-$distributionVersion-$_wheelPyAbiTag-$tag.whl';
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'runtimeVersion': runtimeVersion,
        'distributionVersion': distributionVersion,
        'platform': platform,
        'arch': arch,
        'uri': uri.toString(),
        'sizeBytes': sizeBytes,
        'sha256': sha256,
        if (unpackedBytes != null) 'unpackedBytes': unpackedBytes,
        if (npmIntegrity != null) 'npmIntegrity': npmIntegrity,
      };

  factory RuntimeRelease.fromJson(Map<String, dynamic> json) {
    String requireString(String key) {
      final value = json[key];
      if (value is! String || value.isEmpty) {
        throw FormatException('RuntimeRelease.$key must be a non-empty string');
      }
      return value;
    }

    final rawUri = requireString('uri');
    final parsedUri = Uri.tryParse(rawUri);
    if (parsedUri == null) {
      throw FormatException('RuntimeRelease.uri is not a valid URI');
    }
    final rawSize = json['sizeBytes'];
    if (rawSize is! int) {
      throw FormatException('RuntimeRelease.sizeBytes must be an integer');
    }
    final rawSha256 = json['sha256'];
    if (rawSha256 is! String) {
      throw FormatException('RuntimeRelease.sha256 must be a string');
    }
    String? optionalString(String key) {
      if (!json.containsKey(key) || json[key] == null) return null;
      final value = json[key];
      if (value is! String) {
        throw FormatException('RuntimeRelease.$key must be a string');
      }
      return value;
    }

    int? optionalInt(String key) {
      if (!json.containsKey(key) || json[key] == null) return null;
      final value = json[key];
      if (value is! int) {
        throw FormatException('RuntimeRelease.$key must be an integer');
      }
      return value;
    }

    final release = RuntimeRelease(
      runtimeVersion: requireString('runtimeVersion'),
      distributionVersion: requireString('distributionVersion'),
      platform: requireString('platform'),
      arch: requireString('arch'),
      uri: parsedUri,
      sizeBytes: rawSize,
      sha256: rawSha256,
      unpackedBytes: optionalInt('unpackedBytes'),
      npmIntegrity: optionalString('npmIntegrity'),
    );
    release.validate();
    return release;
  }

  /// 校验字段语义；任何不合法抛 [FormatException]。
  void validate() {
    final runtime = _parseRuntimeVersion(runtimeVersion);
    if (runtime == null) {
      throw FormatException(
        'runtimeVersion must be MAJOR.MINOR.PATCH or '
        'MAJOR.MINOR.PATCH-rc.N: "$runtimeVersion"',
      );
    }
    if (isAndroidNpm) {
      _validateAndroidNpm(runtime);
      return;
    }
    final distribution = _parseDistributionVersion(distributionVersion);
    if (distribution == null) {
      throw FormatException(
        'distributionVersion must be MAJOR.MINOR.PATCH or '
        'MAJOR.MINOR.PATCHrcN: "$distributionVersion"',
      );
    }
    if (runtime.compareTo(distribution) != 0) {
      throw FormatException(
        'runtimeVersion "$runtimeVersion" does not match '
        'distributionVersion "$distributionVersion"',
      );
    }
    final tag = _wheelTagFor(platform, arch);
    if (tag == null) {
      throw FormatException(
        'unsupported runtime release platform/arch: $platform/$arch',
      );
    }
    if (npmIntegrity != null || unpackedBytes != null) {
      throw const FormatException(
        'npmIntegrity/unpackedBytes are only valid for android/js npm releases',
      );
    }
    if (!_sha256Pattern.hasMatch(sha256)) {
      throw const FormatException('sha256 must be 64 lowercase hex chars');
    }
    if (sizeBytes <= 0) {
      throw const FormatException('sizeBytes must be positive');
    }
    if (sizeBytes > maxArtifactSizeBytes) {
      throw const FormatException(
        'sizeBytes exceeds max artifact size $maxArtifactSizeBytes bytes',
      );
    }
    final expectedFileName =
        '$_wheelPrefix-$distributionVersion-$_wheelPyAbiTag-$tag.whl';
    if (!_isOfficialArtifactUri(uri, expectedFileName)) {
      throw FormatException(
        'uri must be an official https files.pythonhosted.org artifact URL '
        'ending with $expectedFileName',
      );
    }
  }

  void _validateAndroidNpm(_ParsedVersion runtime) {
    final distribution = _parseRuntimeVersion(distributionVersion);
    if (distribution == null || distribution.compareTo(runtime) != 0) {
      throw FormatException(
        'distributionVersion must equal canonical runtimeVersion '
        'MAJOR.MINOR.PATCH or MAJOR.MINOR.PATCH-rc.N: '
        '"$distributionVersion"',
      );
    }
    if (sha256.isNotEmpty) {
      throw const FormatException('sha256 must be empty for android npm release');
    }
    if (sizeBytes != 0) {
      throw const FormatException(
        'sizeBytes must be 0 (unknown) for android npm release',
      );
    }
    final integrity = npmIntegrity;
    if (integrity == null || !_isCanonicalSha512Integrity(integrity)) {
      throw const FormatException(
        'npmIntegrity must be sha512-<canonical base64 of 64 bytes>',
      );
    }
    final unpacked = unpackedBytes;
    if (unpacked == null || unpacked < 0 || unpacked > maxUnpackedBytes) {
      throw FormatException(
        'unpackedBytes must be 0 (unknown) or within 1..$maxUnpackedBytes bytes',
      );
    }
    final expectedFileName = 'dsh-$distributionVersion.tgz';
    final expectedUri =
        'https://$_npmRegistryHost$_npmPackagePath$expectedFileName';
    if (uri.scheme != 'https' ||
        uri.host != _npmRegistryHost ||
        uri.port != 443 ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        uri.toString() != expectedUri) {
      throw FormatException('uri must be exactly $expectedUri');
    }
  }

  @override
  bool operator ==(Object other) =>
      other is RuntimeRelease &&
      other.runtimeVersion == runtimeVersion &&
      other.distributionVersion == distributionVersion &&
      other.platform == platform &&
      other.arch == arch &&
      other.uri == uri &&
      other.sizeBytes == sizeBytes &&
      other.sha256 == sha256 &&
      other.unpackedBytes == unpackedBytes &&
      other.npmIntegrity == npmIntegrity;

  @override
  int get hashCode => Object.hash(
        runtimeVersion,
        distributionVersion,
        platform,
        arch,
        uri,
        sizeBytes,
        sha256,
        unpackedBytes,
        npmIntegrity,
      );
}

/// runtime 发行发现抽象。
abstract interface class RuntimeReleaseCatalog {
  /// 返回适配 [platform]/[arch] 且严格高于 [currentVersion] 的最新官方
  /// 发行版；当前没有可用更新（或没有适配资产）时返回 `null`。
  Future<RuntimeRelease?> latest({
    required String platform,
    required String arch,
    required String currentVersion,
  });
}

/// 发行发现失败（源异常）异常；与"当前没有可用更新"（返回 `null`）区分。
final class RuntimeReleaseCatalogException extends AgentHostException {
  RuntimeReleaseCatalogException(String message, {super.cause})
      : super(AgentHostErrorCode.runtimeDownloadFailed, message);

  @override
  String toString() => 'RuntimeReleaseCatalogException: $message';
}

/// 发行元数据获取抽象（测试可注入 fake；不得访问真实网络）。
abstract interface class RuntimeReleaseMetadataTransport {
  /// 获取 [uri] 的元数据文本。实现必须限制时间与响应大小、不携带任何
  /// 凭据、不跟随不可信重定向。
  Future<String> fetch(Uri uri);
}

/// 瞬时网络失败的重试退避：最多重试两次。
const List<Duration> _metadataRetryDelays = <Duration>[
  Duration(milliseconds: 150),
  Duration(milliseconds: 400),
];

/// Dart HTTP 解析器在连接中断（而非响应内容/协议非法）时使用的固定文案。
///
/// 只有这里明确列出的 [HttpException] 才被视为瞬时断连；`Invalid response
/// line`、非法 header、TLS/证书等来源或内容错误不在其中，绝不重试。
const Set<String> _transientDisconnectHttpMessages = <String>{
  'Connection closed while receiving data',
  'Connection closed before full header was received',
  'Connection closed before full body was received',
  'Connection closed before response was received',
  'Connection closed before data was received',
  'Connection closed while sending data',
  'Socket closed before request was sent',
};

/// HttpClient 可能把已建立连接上的底层 Socket 断连包装成带 OS 错误文案的
/// [HttpException]；这些仍属于瞬时断连。协议/响应内容错误（如 `Invalid
/// response line`、非法 header、chunk 溢出）不会匹配。
final RegExp _transientDisconnectHttpPattern = RegExp(
  r'^(?:Connection (?:closed|reset|refused|aborted|timed out|terminated)|'
  r'An existing connection was forcibly closed|'
  r'An established connection was aborted|'
  r'Broken pipe|Software caused connection abort|Socket closed)',
  caseSensitive: false,
);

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
  // HandshakeException / TlsException（含证书校验失败）以及其它内容/协议
  // 异常均不属于瞬时断连。
  return false;
}

/// 基于 `dart:io` [HttpClient] 的默认元数据获取器。
///
/// 默认只允许 `https://pypi.org` 默认端口；不自动跟随重定向，重定向目标
/// 必须仍通过同一白名单校验且不超跳数。响应总大小受 [maxBytes] 限制；
/// 总耗时（含重试与退避）受 [timeout] 限制，不会因重试延长。不写入
/// Authorization/Cookie 等任何密钥；每次请求独立 [HttpClient]，结束时强制
/// 关闭。
///
/// 仅当请求遇到瞬时 [SocketException] 或连接中断类 [HttpException] 时，
/// 在总 [timeout] 内按 150ms/400ms 退避最多重试 [maxRetries] 次（默认 2，
/// 传 0 关闭重试）。证书/TLS 错误、HTTP 非 200、非法重定向、超限以及
/// JSON/结构/校验错误都不重试。
final class HttpRuntimeReleaseMetadataTransport
    implements RuntimeReleaseMetadataTransport {
  HttpRuntimeReleaseMetadataTransport({
    this.timeout = const Duration(seconds: 15),
    this.maxBytes = 4 * 1024 * 1024,
    this.maxRedirects = 3,
    this.maxRetries = 2,
    Set<String> allowedHosts = const <String>{_metadataHost},
    Set<String> allowedSchemes = const <String>{'https'},
    this.allowNonDefaultPort = false,
  })  : allowedHosts = Set.unmodifiable(allowedHosts),
        allowedSchemes = Set.unmodifiable(allowedSchemes) {
    if (timeout <= Duration.zero) {
      throw ArgumentError.value(timeout, 'timeout', 'must be positive');
    }
    if (maxBytes <= 0) {
      throw ArgumentError.value(maxBytes, 'maxBytes', 'must be positive');
    }
    if (maxRedirects < 0) {
      throw ArgumentError.value(maxRedirects, 'maxRedirects', 'must be >= 0');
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

  final Duration timeout;
  final int maxBytes;
  final int maxRedirects;
  final int maxRetries;
  final Set<String> allowedHosts;
  final Set<String> allowedSchemes;

  /// 仅测试用于允许 loopback 非默认端口；默认必须为默认端口。
  final bool allowNonDefaultPort;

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

    RuntimeReleaseCatalogException buildTimeoutError() {
      final message = 'runtime release metadata request timed out after '
          '${timeout.inMilliseconds} ms';
      return RuntimeReleaseCatalogException(
        message,
        cause: TimeoutException(message),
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
        final client = HttpClient()..connectionTimeout = remaining;
        activeClient = client;
        try {
          final text = await _fetchWithClassification(client, uri);
          if (finished) return;
          succeed(text);
          return;
        } on RuntimeReleaseCatalogException catch (error) {
          if (finished) return;
          fail(error);
          return;
        } on _TransientMetadataNetworkFailure catch (failure) {
          if (finished) return;
          if (retries >= maxRetries) {
            fail(
              RuntimeReleaseCatalogException(
                'runtime release metadata request failed: ${failure.cause}',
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
            RuntimeReleaseCatalogException(
              'runtime release metadata request failed: $error',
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
    } on RuntimeReleaseCatalogException {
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
      throw RuntimeReleaseCatalogException('metadata URI must be absolute');
    }
    if (!allowedSchemes.contains(uri.scheme)) {
      throw RuntimeReleaseCatalogException(
        'metadata scheme not allowed: ${uri.scheme}',
      );
    }
    final host = uri.host.toLowerCase();
    if (host.isEmpty ||
        !allowedHosts.any((allowed) => allowed.toLowerCase() == host)) {
      throw RuntimeReleaseCatalogException('metadata host not allowed: ${uri.host}');
    }
    if (uri.userInfo.isNotEmpty) {
      throw RuntimeReleaseCatalogException('metadata URI must not contain userInfo');
    }
    if (uri.hasQuery || uri.hasFragment) {
      throw RuntimeReleaseCatalogException(
        'metadata URI must not contain query or fragment',
      );
    }
    if (!allowNonDefaultPort) {
      final defaultPort = uri.scheme == 'https' ? 443 : 80;
      if (uri.port != defaultPort) {
        throw RuntimeReleaseCatalogException(
          'metadata URI must use the default port',
        );
      }
    }
    final text = uri.toString();
    if (text.contains(r'\') || text.contains('@')) {
      throw RuntimeReleaseCatalogException('metadata URI contains unsafe characters');
    }
  }

  Future<String> _fetch(HttpClient client, Uri uri) async {
    var current = uri;
    var redirects = 0;
    while (true) {
      final request = await client.getUrl(current);
      request.followRedirects = false;
      request.maxRedirects = 0;
      request.persistentConnection = false;
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      request.headers.set(
        HttpHeaders.userAgentHeader,
        'legado-cross-runtime-release-catalog',
      );
      final response = await request.close();
      if (response.isRedirect) {
        final location = response.headers.value(HttpHeaders.locationHeader);
        await _discard(response);
        if (location == null || location.isEmpty) {
          throw RuntimeReleaseCatalogException(
            'runtime release metadata redirect missing Location',
          );
        }
        if (redirects >= maxRedirects) {
          throw RuntimeReleaseCatalogException(
            'runtime release metadata exceeded $maxRedirects redirects',
          );
        }
        final next = current.resolve(location);
        _validateTarget(next);
        redirects++;
        current = next;
        continue;
      }
      if (response.statusCode != HttpStatus.ok) {
        await _discard(response);
        throw RuntimeReleaseCatalogException(
          'runtime release metadata request failed with HTTP status '
          '${response.statusCode}',
        );
      }
      final declaredLength = response.contentLength;
      if (declaredLength > maxBytes) {
        await _discard(response);
        throw RuntimeReleaseCatalogException(
          'runtime release metadata exceeded $maxBytes bytes',
        );
      }
      final builder = BytesBuilder(copy: false);
      await for (final chunk in response) {
        if (builder.length + chunk.length > maxBytes) {
          throw RuntimeReleaseCatalogException(
            'runtime release metadata exceeded $maxBytes bytes',
          );
        }
        builder.add(chunk);
      }
      final bytes = builder.takeBytes();
      try {
        return utf8.decode(bytes);
      } on FormatException catch (error) {
        throw RuntimeReleaseCatalogException(
          'runtime release metadata is not valid UTF-8',
          cause: error,
        );
      }
    }
  }

  Future<void> _discard(HttpClientResponse response) async {
    try {
      final subscription = response.listen((_) {}, onError: (_) {});
      await subscription.cancel();
    } catch (_) {
      // 连接异常时忽略；调用方 finally 会强制关闭 HttpClient。
    }
  }
}

/// 从官方 PyPI JSON API 发现适配当前平台/架构的新版 runtime。
///
/// 元数据源固定为 `https://pypi.org/pypi/deepseek-harness-runtime-bin/json`；
/// [transport] 仅用于测试注入。默认仅接受：
/// - `win/x64` → `win_amd64`；`linux/x64` → `manylinux_2_28_x86_64`；
///   `linux/arm64` → `manylinux_2_28_aarch64`；
/// - 精确 `deepseek_harness_runtime_bin-<version>-py3-none-<tag>.whl` 文件名；
/// - `https://files.pythonhosted.org/...` 严格 URL、非 yanked、合法 SHA-256
///   与尺寸上限。
///
/// 返回 `null` 表示无可用更新（或没有适配/合法资产）；源异常（网络、超时、
/// 超限、非 JSON/结构错误）抛 [RuntimeReleaseCatalogException]。版本号非法
/// 抛 [FormatException]。
final class PyPiRuntimeReleaseCatalog implements RuntimeReleaseCatalog {
  PyPiRuntimeReleaseCatalog({
    RuntimeReleaseMetadataTransport? transport,
    this.metadataTimeout = const Duration(seconds: 20),
    this.maxMetadataBytes = 4 * 1024 * 1024,
    this.maxArtifactBytes = RuntimeRelease.maxArtifactSizeBytes,
    this.maxRedirects = 3,
    this.maxRetries = 2,
  }) : _transport = transport ??
            HttpRuntimeReleaseMetadataTransport(
              timeout: metadataTimeout,
              maxBytes: maxMetadataBytes,
              maxRedirects: maxRedirects,
              maxRetries: maxRetries,
            ) {
    if (metadataTimeout <= Duration.zero) {
      throw ArgumentError.value(
        metadataTimeout,
        'metadataTimeout',
        'must be positive',
      );
    }
    if (maxMetadataBytes <= 0) {
      throw ArgumentError.value(
        maxMetadataBytes,
        'maxMetadataBytes',
        'must be positive',
      );
    }
    if (maxArtifactBytes <= 0 ||
        maxArtifactBytes > RuntimeRelease.maxArtifactSizeBytes) {
      throw ArgumentError.value(
        maxArtifactBytes,
        'maxArtifactBytes',
        'must be in 1..${RuntimeRelease.maxArtifactSizeBytes}',
      );
    }
    if (maxRedirects < 0) {
      throw ArgumentError.value(maxRedirects, 'maxRedirects', 'must be >= 0');
    }
    if (maxRetries < 0 || maxRetries > _metadataRetryDelays.length) {
      throw ArgumentError.value(
        maxRetries,
        'maxRetries',
        'must be between 0 and ${_metadataRetryDelays.length}',
      );
    }
  }

  static final Uri metadataUri =
      Uri.parse('https://$_metadataHost/pypi/$_packageName/json');

  final RuntimeReleaseMetadataTransport _transport;
  final Duration metadataTimeout;
  final int maxMetadataBytes;
  final int maxArtifactBytes;
  final int maxRedirects;

  /// 仅作用于默认 HTTP transport；注入的 [transport] 不套用重试。
  final int maxRetries;

  @override
  Future<RuntimeRelease?> latest({
    required String platform,
    required String arch,
    required String currentVersion,
  }) async {
    final current = _parseAnyVersion(currentVersion);
    if (current == null) {
      throw FormatException('invalid current runtime version: "$currentVersion"');
    }
    final wheelTag = _wheelTagFor(platform, arch);
    if (wheelTag == null) return null;

    final text = await _fetchMetadata();
    final Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException catch (error) {
      throw RuntimeReleaseCatalogException(
        'runtime release metadata is not valid JSON',
        cause: error,
      );
    }
    if (decoded is! Map) {
      throw RuntimeReleaseCatalogException(
        'runtime release metadata must be a JSON object',
      );
    }
    final releases = decoded['releases'];
    if (releases is! Map) {
      throw RuntimeReleaseCatalogException(
        'runtime release metadata.releases must be an object',
      );
    }

    RuntimeRelease? best;
    _ParsedVersion? bestVersion;
    for (final entry in releases.entries) {
      final rawKey = entry.key;
      if (rawKey is! String) continue;
      final version = _parseAnyVersion(rawKey);
      if (version == null) continue;
      // 只允许升级：候选必须严格高于当前版本，绝不降级。
      if (version.compareTo(current) <= 0) continue;
      // 当前为稳定版时只跟随稳定版；当前为 rc 可跟随更高 rc 或稳定版。
      if (!current.isPrerelease && version.isPrerelease) continue;
      if (bestVersion != null && version.compareTo(bestVersion) <= 0) continue;
      final release = _selectRelease(
        version: version,
        files: entry.value,
        platform: platform,
        arch: arch,
        wheelTag: wheelTag,
      );
      if (release == null) continue;
      best = release;
      bestVersion = version;
    }
    return best;
  }

  Future<String> _fetchMetadata() async {
    final String text;
    try {
      text = await _transport.fetch(metadataUri).timeout(metadataTimeout);
    } on RuntimeReleaseCatalogException {
      rethrow;
    } on TimeoutException catch (error) {
      throw RuntimeReleaseCatalogException(
        'runtime release metadata request timed out after '
        '${metadataTimeout.inMilliseconds} ms',
        cause: error,
      );
    } catch (error) {
      throw RuntimeReleaseCatalogException(
        'runtime release metadata request failed: $error',
        cause: error,
      );
    }
    if (utf8.encode(text).length > maxMetadataBytes) {
      throw RuntimeReleaseCatalogException(
        'runtime release metadata exceeded $maxMetadataBytes bytes',
      );
    }
    return text;
  }

  RuntimeRelease? _selectRelease({
    required _ParsedVersion version,
    required Object? files,
    required String platform,
    required String arch,
    required String wheelTag,
  }) {
    if (files is! List) return null;
    final distributionVersion = version.distributionVersion;
    final expectedFileName =
        '$_wheelPrefix-$distributionVersion-$_wheelPyAbiTag-$wheelTag.whl';
    for (final rawFile in files) {
      if (rawFile is! Map) continue;
      final file = <String, Object?>{};
      var validKeys = true;
      for (final entry in rawFile.entries) {
        if (entry.key is! String) {
          validKeys = false;
          break;
        }
        file[entry.key as String] = entry.value;
      }
      if (!validKeys) continue;
      if (file['filename'] != expectedFileName) continue;
      if (_isYanked(file['yanked'])) continue;
      final rawUrl = file['url'];
      if (rawUrl is! String) continue;
      final uri = Uri.tryParse(rawUrl);
      if (uri == null || !_isOfficialArtifactUri(uri, expectedFileName)) {
        continue;
      }
      final rawDigests = file['digests'];
      if (rawDigests is! Map) continue;
      final rawSha256 = rawDigests['sha256'];
      if (rawSha256 is! String || !_sha256Pattern.hasMatch(rawSha256)) {
        continue;
      }
      final rawSize = file['size'];
      if (rawSize is! int || rawSize <= 0 || rawSize > maxArtifactBytes) {
        continue;
      }
      final release = RuntimeRelease(
        runtimeVersion: version.runtimeVersion,
        distributionVersion: distributionVersion,
        platform: platform,
        arch: arch,
        uri: uri,
        sizeBytes: rawSize,
        sha256: rawSha256,
      );
      try {
        release.validate();
      } on FormatException {
        continue;
      }
      return release;
    }
    return null;
  }
}

bool _isYanked(Object? raw) {
  if (raw == null) return false;
  if (raw is bool) return raw;
  if (raw is String) return raw.isNotEmpty;
  // 未知类型按不可信元数据丢弃。
  return true;
}
