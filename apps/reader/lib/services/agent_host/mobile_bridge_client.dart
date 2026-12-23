import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'agent_host_errors.dart';
import 'agent_host_layout.dart';
import 'agent_host_models.dart';
import 'agent_model_config.dart';
import 'agent_process_launcher.dart';

/// 手机端与已配对的本机伴侣之间的 TLS 回环桥接客户端。
///
/// 手机端不下载也不执行 runtime 二进制：[executablePath] 只产出供
/// `ResolvedRuntime` 使用的虚拟绝对路径；[launch] 把固定 SDK 启动参数、本 App
/// 私有目录下的固定补丁文件与白名单环境变量经 TLS 发给本机伴侣，由伴侣写独立
/// `DSH_HOME`、关闭遥测、改写 `initialize.cwd` 并启动真实 SDK 进程，随后在同一
/// 连接上把 `{ok:true}` 之后的字节作为双向 NDJSON stdio 透传。
///
/// 安全约束：
/// - 每次连接只连 IPv4 `127.0.0.1:<port>`，不经过代理；dart:io 的 BoringSSL
///   默认最低 TLS 1.2。
/// - 信任锚是配对码中的证书 DER SHA-256 pin：使用空根 [SecurityContext]，
///   `onBadCertificate` 仅在 pin 匹配时放行，连接建立后、写出令牌前再次用
///   `package:crypto` 复查 `peerCertificate.der`；不匹配立即拒绝。
/// - 令牌只保存在 App 私有的 `<rootDirectory>/mobile-pairing.v1.json`，
///   不写日志、不进异常消息、不回显服务端错误原文或路径。
final class MobileBridgeClient implements AgentProcessLauncher {
  MobileBridgeClient({required AgentHostLayout layout, int port = _defaultPort})
    : _port = _validatePort(port) {
    _layout = layout;
  }

  /// 本机伴侣默认监听的回环端口。
  static const int defaultPort = _defaultPort;

  late final AgentHostLayout _layout;
  final int _port;

  /// 供 `ResolvedRuntime` 使用的稳定虚拟绝对路径：`/legado-mobile/<版本>/dsh`。
  ///
  /// 只接受安全的版本号字符；该路径永远不会被真实执行。
  static String executablePath(String version) {
    if (!_isSafeVersion(version)) {
      throw AgentHostException(
        AgentHostErrorCode.invalidArgument,
        _msgExecutableVersionInvalid,
      );
    }
    return '$_virtualExecutablePrefix$version$_virtualExecutableSuffix';
  }

  /// 本机是否保存了格式有效的配对记录；只读本地私有配对文件，不访问网络、
  /// 不抛异常。
  ///
  /// `true` 仅表示本地存在配对记录（离线时也是 `true`，因此伴侣已停止时仍可
  /// 调用 [unpair] 清除本地配对），不代表本机伴侣可达或令牌仍有效；[pair] 与
  /// 真实 `status`/`stage`/`activate`/`rollback`/`launch` 请求仍会重新执行
  /// TLS、证书 pin 与令牌鉴权。仅当配对文件内容已完整读取且明确为非法
  /// JSON/结构损坏时才会删除记录并视为未配对；读取失败等不确定情况保留文件
  /// 并安全按未配对处理，任何损坏或不可读记录都不会被当作可用凭证发送。
  Future<bool> isPaired() async => (await _readPairing()) != null;

  /// 用配对码 `LD1.<证书DER SHA-256 pin>.<令牌>` 验证连接与令牌，成功后原子写入
  /// 配对文件；任何失败都保留旧配对。
  Future<void> pair(String pairingCode) async {
    final match = _pairingCodePattern.firstMatch(pairingCode);
    if (match == null) {
      throw AgentHostException(
        AgentHostErrorCode.invalidArgument,
        _msgPairingCodeInvalid,
      );
    }
    final pairing = _Pairing(pin: match.group(1)!, token: match.group(2)!);
    final channel = await _connect(pairing.pin);
    final Map<String, dynamic> response;
    try {
      channel.sendLine(_encodeRequestLine('status', pairing, const {}));
      final line = await channel.readFirstLine(_requestTimeout);
      response = _decodeResponseLine(line);
      if (channel.hasTrailingData) {
        throw _protocolException(_msgExtraData);
      }
    } on AgentHostException {
      channel.destroy();
      rethrow;
    } catch (_) {
      channel.destroy();
      throw _protocolException();
    } finally {
      channel.destroy();
    }
    if (response['ok'] != true) {
      throw AgentHostException(AgentHostErrorCode.rpcError, _msgPairRejected);
    }
    await _writePairing(pairing);
  }

  /// 删除本机配对（幂等）。
  Future<void> unpair() async {
    final target = File(_pairingPath);
    try {
      await _deleteQuietly(File('$_pairingPath.tmp'));
      await _deleteQuietly(File('$_pairingPath.bak'));
      if (await target.exists()) {
        await target.delete();
      }
    } catch (_) {
      throw AgentHostException(
        AgentHostErrorCode.storeFailure,
        _msgPairingStoreFailed,
      );
    }
  }

  /// 发起一次非 `launch` 操作并返回服务端原始 JSON 对象（含 `ok:true`）。
  ///
  /// 只允许 `status` / `stage` / `activate` / `rollback`；[fields] 里的
  /// `v` / `token` / `op` 永远不会覆盖客户端生成的固定字段。响应首行之后出现
  /// 任何多余字节都视为协议异常并断开连接。
  Future<Map<String, dynamic>> request(
    String op, {
    Map<String, dynamic> fields = const {},
  }) async {
    if (!_nonLaunchOps.contains(op)) {
      throw AgentHostException(
        AgentHostErrorCode.invalidArgument,
        _msgOpUnsupported,
      );
    }
    final pairing = await _readPairing();
    if (pairing == null) throw _notPairedException();
    final line = _encodeRequestLine(op, pairing, fields);
    final timeout = op == 'stage' ? _stageTimeout : _requestTimeout;
    final channel = await _connect(pairing.pin);
    try {
      channel.sendLine(line);
      final rawLine = await channel.readFirstLine(timeout);
      final response = _decodeResponseLine(rawLine);
      if (channel.hasTrailingData) {
        throw _protocolException(_msgExtraData);
      }
      if (response['ok'] != true) {
        throw AgentHostException(
          AgentHostErrorCode.rpcError,
          _msgRequestRejected,
        );
      }
      return response;
    } on AgentHostException {
      channel.destroy();
      rethrow;
    } catch (_) {
      channel.destroy();
      throw _protocolException();
    } finally {
      channel.destroy();
    }
  }

  /// 通过本机伴侣启动 SDK stdio 会话。
  ///
  /// 只接受 [executablePath] 产出的虚拟路径与固定 argv
  /// `['--profile','sdk','--patch', <layout.defaultPatchFile>]`；
  /// [workingDirectory] 不转发（由伴侣改写 `initialize.cwd`），[environment]
  /// 只保留 `DEEPSEEK_API_KEY` / `DEEPSEEK_BASE_URL` / `HTTP_PROXY` /
  /// `HTTPS_PROXY`，[spawnViaShell] 恒为 `false`。
  @override
  Future<AgentHostProcess> launch({
    required String executablePath,
    required List<String> arguments,
    String? workingDirectory,
    Map<String, String>? environment,
    bool spawnViaShell = false,
  }) async {
    final version = _versionFromExecutablePath(executablePath);
    if (version == null) {
      throw AgentHostException(
        AgentHostErrorCode.invalidConfig,
        _msgLaunchExecutableInvalid,
      );
    }
    if (arguments.length != 4 ||
        arguments[0] != '--profile' ||
        arguments[1] != 'sdk' ||
        arguments[2] != '--patch' ||
        arguments[3] != _layout.defaultPatchFile) {
      throw AgentHostException(
        AgentHostErrorCode.invalidConfig,
        _msgLaunchArgumentsInvalid,
      );
    }
    final launchEnvironment = _selectLaunchEnvironment(environment);
    final pairing = await _readPairing();
    if (pairing == null) throw _notPairedException();
    final patch = await _readPatchYaml();
    final fields = <String, dynamic>{
      'version': version,
      'patch': patch,
      'env': launchEnvironment,
    };
    final line = _encodeRequestLine('launch', pairing, fields);
    final channel = await _connect(pairing.pin);
    try {
      channel.sendLine(line);
      final rawLine = await channel.readFirstLine(_launchTimeout);
      final response = _decodeResponseLine(rawLine);
      if (response['ok'] != true) {
        throw AgentHostException(
          AgentHostErrorCode.rpcError,
          _msgLaunchRejected,
        );
      }
      return _MobileBridgeProcess(channel);
    } on AgentHostException {
      channel.destroy();
      rethrow;
    } catch (_) {
      channel.destroy();
      throw _protocolException();
    }
  }

  // ---------------------------------------------------------------------------
  // 传输与协议
  // ---------------------------------------------------------------------------

  Future<_BridgeChannel> _connect(String pin) async {
    // 空根安全上下文：系统信任链不参与放行，唯一信任锚是配对码中的证书 pin。
    final context = SecurityContext(withTrustedRoots: false);
    final SecureSocket socket;
    try {
      socket = await SecureSocket.connect(
        _loopbackHost,
        _port,
        context: context,
        onBadCertificate: (certificate) => _pinMatches(certificate, pin),
        timeout: _connectTimeout,
      );
    } on TimeoutException {
      throw AgentHostException(
        AgentHostErrorCode.rpcTimeout,
        _msgConnectTimeout,
      );
    } catch (_) {
      throw AgentHostException(
        AgentHostErrorCode.credentialsInvalid,
        _msgSecureConnectFailed,
      );
    }
    try {
      // 即使握手因系统信任或其他原因成功，也在写出令牌前独立复查 pin。
      final certificate = socket.peerCertificate;
      if (certificate == null || !_pinMatches(certificate, pin)) {
        socket.destroy();
        throw AgentHostException(
          AgentHostErrorCode.credentialsInvalid,
          _msgPinMismatch,
        );
      }
      return _BridgeChannel(socket);
    } catch (error) {
      socket.destroy();
      if (error is AgentHostException) rethrow;
      throw AgentHostException(
        AgentHostErrorCode.credentialsInvalid,
        _msgPinMismatch,
      );
    }
  }

  static bool _pinMatches(X509Certificate certificate, String pin) {
    try {
      final digest = sha256.convert(certificate.der).toString();
      return _constantTimeEquals(digest, pin);
    } catch (_) {
      return false;
    }
  }

  static bool _constantTimeEquals(String a, String b) {
    if (a.length != b.length) return false;
    var difference = 0;
    for (var i = 0; i < a.length; i++) {
      difference |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return difference == 0;
  }

  static String _encodeRequestLine(
    String op,
    _Pairing pairing,
    Map<String, dynamic> fields,
  ) {
    // 固定字段放在最后，fields 中的同名键无法覆盖 v / token / op。
    final message = <String, dynamic>{
      ...fields,
      'v': 1,
      'token': pairing.token,
      'op': op,
    };
    try {
      return jsonEncode(message);
    } catch (_) {
      throw AgentHostException(
        AgentHostErrorCode.invalidArgument,
        _msgRequestInvalid,
      );
    }
  }

  /// 解析并校验响应首行；不把服务端 `error` 文本放进异常消息。
  static Map<String, dynamic> _decodeResponseLine(String line) {
    final Object? decoded;
    try {
      decoded = jsonDecode(line);
    } catch (_) {
      throw _protocolException();
    }
    if (decoded is! Map) throw _protocolException();
    final response = <String, dynamic>{};
    for (final entry in decoded.entries) {
      final key = entry.key;
      if (key is! String) throw _protocolException();
      response[key] = entry.value;
    }
    if (response['ok'] is! bool) throw _protocolException();
    return response;
  }

  // ---------------------------------------------------------------------------
  // 虚拟路径 / launch 参数
  // ---------------------------------------------------------------------------

  static bool _isSafeVersion(String version) {
    if (version.isEmpty || version.length > _maxVersionLength) return false;
    return _versionPattern.hasMatch(version);
  }

  static String? _versionFromExecutablePath(String path) {
    if (!path.startsWith(_virtualExecutablePrefix) ||
        !path.endsWith(_virtualExecutableSuffix)) {
      return null;
    }
    final version = path.substring(
      _virtualExecutablePrefix.length,
      path.length - _virtualExecutableSuffix.length,
    );
    return _isSafeVersion(version) ? version : null;
  }

  /// 只放行 SDK 会写进子进程环境的 4 个键；其余父环境、`DSH_HOME`、遥测开关
  /// 全部由伴侣负责或丢弃。未带标准凭据却出现自定义凭据变量时明确报错。
  Map<String, String> _selectLaunchEnvironment(
    Map<String, String>? environment,
  ) {
    final source = environment ?? const <String, String>{};
    final selected = <String, String>{};
    for (final key in _forwardedLaunchEnvKeys) {
      final value = source[key];
      if (value == null || value.isEmpty) continue;
      if (!_isBridgeEnvironmentValue(value)) {
        throw AgentHostException(
          AgentHostErrorCode.invalidConfig,
          _msgLaunchEnvironmentInvalid,
        );
      }
      selected[key] = value;
    }
    if (!selected.containsKey(_apiKeyEnvKey)) {
      for (final key in source.keys) {
        final upper = key.toUpperCase();
        if (_knownLaunchEnvKeys.contains(upper)) continue;
        if (_credentialLikeKeyPattern.hasMatch(upper)) {
          throw AgentHostException(
            AgentHostErrorCode.credentialsInvalid,
            _msgCustomCredentialUnsupported,
          );
        }
      }
    }
    return selected;
  }

  /// 伴侣限定的环境变量值格式：无 NUL/CR/LF、UTF-8 不超过 8 KiB。
  static bool _isBridgeEnvironmentValue(String value) {
    if (value.contains('\u0000') ||
        value.contains('\r') ||
        value.contains('\n')) {
      return false;
    }
    return utf8.encode(value).length <= _maxEnvValueBytes;
  }

  Future<String> _readPatchYaml() async {
    try {
      final file = File(_layout.defaultPatchFile);
      if (!await file.exists()) {
        throw AgentHostException(
          AgentHostErrorCode.invalidConfig,
          _msgPatchFileUnavailable,
        );
      }
      final bytes = await file.readAsBytes();
      if (bytes.length > _maxPatchFileBytes) {
        throw AgentHostException(
          AgentHostErrorCode.invalidConfig,
          _msgPatchFileUnavailable,
        );
      }
      return utf8.decode(bytes, allowMalformed: false);
    } on AgentHostException {
      rethrow;
    } catch (_) {
      throw AgentHostException(
        AgentHostErrorCode.invalidConfig,
        _msgPatchFileUnavailable,
      );
    }
  }

  // ---------------------------------------------------------------------------
  // 配对文件（独立于 prefs 与模型凭据文件）
  // ---------------------------------------------------------------------------

  String get _pairingPath => _joinPath(_layout.rootDirectory, _pairingFileName);

  Future<_Pairing?> _readPairing() async {
    final file = File(_pairingPath);
    final List<int> bytes;
    try {
      bytes = await file.readAsBytes();
    } catch (_) {
      // 未取得完整内容（不存在、暂时 I/O 或权限故障）不是损坏证据：
      // 保留文件并安全按未配对处理。
      return null;
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(bytes));
    } on FormatException {
      // 内容已完整读取且明确不是合法 JSON：确认仍未被替换后清理。
      await _deleteCorruptPairing(file, bytes);
      return null;
    } catch (_) {
      // 不明异常不视为损坏证据，保留文件。
      return null;
    }
    final pairing = _Pairing.fromJson(decoded);
    if (pairing == null) {
      // 内容已完整读取且明确结构非法：确认仍未被替换后清理。
      await _deleteCorruptPairing(file, bytes);
      return null;
    }
    return pairing;
  }

  /// 仅在内容已完整读取且明确非法时清理；删除前复查文件内容仍与已读到的
  /// 非法内容一致，若已被并发替换为不同内容则保留；任何读取或删除失败都
  /// 保留文件并安全按未配对处理。
  static Future<void> _deleteCorruptPairing(
    File file,
    List<int> observed,
  ) async {
    try {
      final current = await file.readAsBytes();
      if (current.length != observed.length) return;
      for (var i = 0; i < current.length; i++) {
        if (current[i] != observed[i]) return;
      }
      await file.delete();
    } catch (_) {
      // 无法确认或删除失败时保留文件；损坏记录仍视为未配对。
    }
  }

  Future<void> _writePairing(_Pairing pairing) async {
    final target = File(_pairingPath);
    final temporary = File('$_pairingPath.tmp');
    final backup = File('$_pairingPath.bak');
    try {
      await target.parent.create(recursive: true);
      await temporary.writeAsString(jsonEncode(pairing.toJson()), flush: true);
    } catch (_) {
      await _deleteQuietly(temporary);
      throw AgentHostException(
        AgentHostErrorCode.storeFailure,
        _msgPairingStoreFailed,
      );
    }
    final hadOld = await _existsQuietly(target);
    try {
      if (await _existsQuietly(backup)) {
        await backup.delete();
      }
      if (hadOld) {
        await target.rename(backup.path);
      }
      try {
        await temporary.rename(target.path);
      } catch (_) {
        if (hadOld) {
          try {
            await backup.rename(target.path);
          } catch (_) {
            // 已尽力恢复旧配对；继续上报失败。
          }
        }
        rethrow;
      }
      await _deleteQuietly(backup);
    } catch (_) {
      await _deleteQuietly(temporary);
      throw AgentHostException(
        AgentHostErrorCode.storeFailure,
        _msgPairingStoreFailed,
      );
    }
  }

  static Future<bool> _existsQuietly(File file) async {
    try {
      return await file.exists();
    } catch (_) {
      return false;
    }
  }

  static Future<void> _deleteQuietly(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {
      // 清理失败不影响主流程。
    }
  }

  static String _joinPath(String rootDirectory, String child) {
    var base = rootDirectory.replaceAll('\\', '/');
    while (base.length > 1 && base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    if (base.isEmpty) return child;
    if (base == '/') return '/$child';
    return '$base/$child';
  }

  static int _validatePort(int port) {
    if (port < 1 || port > 65535) {
      throw RangeError.range(port, 1, 65535, 'port');
    }
    return port;
  }

  static AgentHostException _notPairedException() =>
      AgentHostException(AgentHostErrorCode.credentialsInvalid, _msgNotPaired);
}

/// 一次 TLS 连接上的首行握手与后续 stdio 字节流。
///
/// 首行以 LF 结束（上限 64 KiB）；LF 之后同一数据块中的剩余字节先暂存，
/// 进入流模式后与后续字节一起交给 [AgentStdoutLineSplitter]，避免同包
/// `{ok:true}` 与第一帧 stdout 一起到达时丢帧。
final class _BridgeChannel {
  _BridgeChannel(this._socket) {
    // 未被读取的首行错误不应成为未处理异步异常。
    unawaited(_firstLine.future.catchError((Object _) => ''));
    _subscription = _socket.listen(
      _onData,
      onError: _onError,
      onDone: _onDone,
      cancelOnError: false,
    );
  }

  final SecureSocket _socket;
  late final StreamSubscription<Uint8List> _subscription;

  final List<int> _lineBytes = <int>[];
  final Completer<String> _firstLine = Completer<String>();
  final List<int> _pendingAfterLine = <int>[];
  final StreamController<AgentStdoutFrame> _frames =
      StreamController<AgentStdoutFrame>();
  final Completer<int> _exitCode = Completer<int>();

  AgentStdoutLineSplitter? _splitter;
  bool _firstLineSeen = false;
  bool _streaming = false;
  bool _streamFinished = false;
  bool _socketClosed = false;
  bool _destroyed = false;
  bool _stdinClosed = false;

  Stream<AgentStdoutFrame> get stdoutFrames => _frames.stream;

  Future<int> get exitCode => _exitCode.future;

  /// 首行 LF 之后是否已出现多余字节（仅非流模式使用）。
  bool get hasTrailingData => _pendingAfterLine.isNotEmpty;

  Future<String> readFirstLine(Duration timeout) async {
    try {
      return await _firstLine.future.timeout(timeout);
    } on TimeoutException {
      destroy();
      throw AgentHostException(AgentHostErrorCode.rpcTimeout, _msgTimeout);
    }
  }

  void sendLine(String line) {
    if (line.contains('\n') || line.contains('\r')) {
      throw AgentHostException(
        AgentHostErrorCode.invalidArgument,
        _msgRequestInvalid,
      );
    }
    final payload = utf8.encode('$line\n');
    if (payload.length - 1 > _maxFirstLineBytes) {
      throw AgentHostException(
        AgentHostErrorCode.invalidArgument,
        _msgRequestTooLarge,
      );
    }
    if (_destroyed || _socketClosed || _stdinClosed) {
      throw AgentHostException(
        AgentHostErrorCode.hostNotStarted,
        _msgConnectionLost,
      );
    }
    try {
      _socket.add(payload);
      unawaited(_ignoreFlush(_socket.flush()));
    } catch (_) {
      throw AgentHostException(
        AgentHostErrorCode.hostNotStarted,
        _msgSendFailed,
      );
    }
  }

  /// 握手成功后进入 stdio 流模式；暂存的同包字节按顺序交给行切分器。
  void beginStreaming() {
    if (_streaming || _streamFinished) return;
    _streaming = true;
    final splitter = AgentStdoutLineSplitter(
      maxFrameBytes: AgentHostLimits.maxFrameBytes,
    );
    _splitter = splitter;
    if (_pendingAfterLine.isNotEmpty) {
      final pending = List<int>.of(_pendingAfterLine);
      _pendingAfterLine.clear();
      _emit(splitter.add(pending));
    }
    if (_socketClosed || _destroyed) {
      _finishStreaming();
    }
  }

  void writeLine(String line) {
    if (line.contains('\n') || line.contains('\r')) {
      throw StateError('line must not contain newline characters');
    }
    if (_stdinClosed || _destroyed || _socketClosed) {
      throw StateError('connection to the paired host is closed');
    }
    try {
      _socket.add(utf8.encode('$line\n'));
      unawaited(_ignoreFlush(_socket.flush()));
    } catch (_) {
      throw StateError('failed to write to the paired host connection');
    }
  }

  Future<void> closeStdin() async {
    if (_stdinClosed) return;
    _stdinClosed = true;
    if (_destroyed || _socketClosed) return;
    try {
      await _socket.close();
    } catch (_) {
      // 对端已断开：忽略，exitCode 由 socket 关闭完成。
    }
  }

  /// 关闭 socket（幂等）；不发送任何系统信号。
  void destroy() {
    if (_destroyed) return;
    _destroyed = true;
    _socketClosed = true;
    _stdinClosed = true;
    _failFirstLine(_connectionClosedException());
    try {
      _socket.destroy();
    } catch (_) {
      // 已关闭。
    }
    unawaited(_cancelSubscription());
    if (_streaming) {
      _finishStreaming();
    }
  }

  void _onData(Uint8List chunk) {
    if (chunk.isEmpty || _destroyed || _streamFinished) return;
    if (!_firstLineSeen) {
      for (var i = 0; i < chunk.length; i++) {
        final byte = chunk[i];
        if (byte == _lineFeed) {
          final lineBytes = Uint8List.fromList(_lineBytes);
          _lineBytes.clear();
          final String line;
          try {
            line = utf8.decode(lineBytes, allowMalformed: false);
          } catch (_) {
            _abortFirstLine(_protocolException());
            return;
          }
          _firstLineSeen = true;
          if (!_firstLine.isCompleted) {
            _firstLine.complete(line);
          }
          if (i + 1 < chunk.length) {
            _acceptAfterLine(Uint8List.sublistView(chunk, i + 1));
          }
          return;
        }
        if (_lineBytes.length >= _maxFirstLineBytes) {
          _abortFirstLine(_protocolException(_msgFrameTooLarge));
          return;
        }
        _lineBytes.add(byte);
      }
      return;
    }
    _acceptAfterLine(chunk);
  }

  void _acceptAfterLine(List<int> bytes) {
    if (bytes.isEmpty || _destroyed || _streamFinished) return;
    if (_streaming) {
      _emit(_splitter!.add(bytes));
      return;
    }
    if (_pendingAfterLine.length + bytes.length > _maxPendingAfterLineBytes) {
      destroy();
      return;
    }
    _pendingAfterLine.addAll(bytes);
  }

  void _onError(Object error, StackTrace stackTrace) {
    _socketClosed = true;
    _failFirstLine(_closedFirstLineException());
    if (_streaming) {
      _finishStreaming();
    }
  }

  void _onDone() {
    _socketClosed = true;
    _failFirstLine(_closedFirstLineException());
    if (_streaming) {
      _finishStreaming();
    }
  }

  /// 已收到不完整的首行时视为协议异常；完全未收到数据则是连接提前关闭。
  AgentHostException _closedFirstLineException() =>
      _lineBytes.isEmpty ? _connectionClosedException() : _protocolException();

  void _abortFirstLine(AgentHostException error) {
    _failFirstLine(error);
    destroy();
  }

  void _failFirstLine(AgentHostException error) {
    if (_firstLine.isCompleted) return;
    _firstLine.completeError(error);
  }

  void _emit(List<AgentStdoutFrame> frames) {
    for (final frame in frames) {
      if (!_frames.isClosed) _frames.add(frame);
    }
  }

  void _finishStreaming() {
    if (_streamFinished) return;
    _streamFinished = true;
    final splitter = _splitter;
    if (splitter != null) {
      _emit(splitter.flush());
    }
    if (!_frames.isClosed) {
      unawaited(_frames.close());
    }
    if (!_exitCode.isCompleted) {
      _exitCode.complete(0);
    }
  }

  Future<void> _cancelSubscription() async {
    try {
      await _subscription.cancel();
    } catch (_) {
      // 已取消。
    }
  }

  static Future<void> _ignoreFlush(Future<void> future) async {
    try {
      await future;
    } catch (_) {
      // 发送失败由对端关闭/读取超时体现。
    }
  }

  static const int _lineFeed = 0x0A;
}

/// 桥接连接的 `AgentHostProcess` 视图：pid=0、不经 shell、stderr 恒空；
/// `terminate` / `killTree` 仅关闭 socket，`exitCode` 在断线时可靠完成。
final class _MobileBridgeProcess implements AgentHostProcess {
  _MobileBridgeProcess(this._channel) {
    _channel.beginStreaming();
  }

  final _BridgeChannel _channel;

  @override
  int get pid => 0;

  @override
  bool get spawnViaShell => false;

  @override
  Stream<List<int>> get stderr => const Stream<List<int>>.empty();

  @override
  Stream<AgentStdoutFrame> get stdoutFrames => _channel.stdoutFrames;

  @override
  Stream<String> get stdoutLines =>
      _channel.stdoutFrames.map((frame) => frame.line);

  @override
  Future<int> get exitCode => _channel.exitCode;

  @override
  void writeLine(String line) => _channel.writeLine(line);

  @override
  Future<void> closeStdin() => _channel.closeStdin();

  @override
  void terminate() => _channel.destroy();

  @override
  Future<void> killTree() async => _channel.destroy();
}

final class _Pairing {
  const _Pairing({required this.pin, required this.token});

  final String pin;
  final String token;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'schemaVersion': _pairingSchemaVersion,
    'pin': pin,
    'token': token,
  };

  static _Pairing? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final version = raw['schemaVersion'];
    if (version is! int || version != _pairingSchemaVersion) return null;
    final pin = raw['pin'];
    final token = raw['token'];
    if (pin is! String || token is! String) return null;
    if (!_hex64Pattern.hasMatch(pin) || !_hex64Pattern.hasMatch(token)) {
      return null;
    }
    return _Pairing(pin: pin, token: token);
  }
}

// -----------------------------------------------------------------------------
// 常量与安全中文提示
// -----------------------------------------------------------------------------

const int _defaultPort = 17636;
const Duration _connectTimeout = Duration(seconds: 8);
const Duration _requestTimeout = Duration(seconds: 30);
const Duration _stageTimeout = Duration(minutes: 35);
const Duration _launchTimeout = Duration(seconds: 120);
const int _maxFirstLineBytes = 64 * 1024;
const int _maxPatchFileBytes = 48 * 1024;
const int _maxEnvValueBytes = 8 * 1024;
const int _maxPendingAfterLineBytes =
    AgentHostLimits.maxFrameBytes + _maxFirstLineBytes;
const int _maxVersionLength = 64;
const int _pairingSchemaVersion = 1;
const String _loopbackHost = '127.0.0.1';
const String _virtualExecutablePrefix = '/legado-mobile/';
const String _virtualExecutableSuffix = '/dsh';
const String _pairingFileName = 'mobile-pairing.v1.json';
const String _apiKeyEnvKey = 'DEEPSEEK_API_KEY';

const List<String> _forwardedLaunchEnvKeys = <String>[
  _apiKeyEnvKey,
  'DEEPSEEK_BASE_URL',
  'HTTP_PROXY',
  'HTTPS_PROXY',
];

const Set<String> _nonLaunchOps = <String>{
  'status',
  'stage',
  'activate',
  'rollback',
};

/// `AgentHostEnvironmentKeys.authoritativeKeys` + 默认凭据键（大写）。
final Set<String> _knownLaunchEnvKeys = <String>{
  ...AgentHostEnvironmentKeys.authoritativeKeys.map((key) => key.toUpperCase()),
  AgentModelConfig.defaultCredentialRef,
};

final RegExp _pairingCodePattern = RegExp(
  r'^LD1\.([0-9a-f]{64})\.([0-9a-f]{64})$',
);
final RegExp _hex64Pattern = RegExp(r'^[0-9a-f]{64}$');
final RegExp _versionPattern = RegExp(r'^[0-9A-Za-z]+(?:[._-][0-9A-Za-z]+)*$');
final RegExp _credentialLikeKeyPattern = RegExp(
  r'(?:^|_)(?:API_?KEY|KEY|TOKEN|SECRET|SECRETS|PASSWORD|CREDENTIAL|CREDENTIALS)$',
);

AgentHostException _protocolException([String message = _msgProtocol]) =>
    AgentHostException(AgentHostErrorCode.protocolError, message);

AgentHostException _connectionClosedException() =>
    AgentHostException(AgentHostErrorCode.hostExited, _msgConnectionClosed);

const String _msgPairingCodeInvalid = '配对码格式无效，请从本机伴侣重新复制完整的配对码';
const String _msgPairRejected = '本机伴侣未接受配对，请确认配对码仍然有效后重试';
const String _msgNotPaired = '尚未与本机伴侣配对，请先完成配对';
const String _msgPinMismatch = '本机伴侣身份校验失败，请重新配对';
const String _msgSecureConnectFailed = '无法安全连接本机伴侣，请确认伴侣正在运行并重新配对';
const String _msgConnectTimeout = '连接本机伴侣超时，请稍后重试';
const String _msgTimeout = '等待本机伴侣响应超时，请稍后重试';
const String _msgSendFailed = '向本机伴侣发送数据失败，请确认连接后重试';
const String _msgConnectionLost = '与本机伴侣的连接已断开，请重试';
const String _msgConnectionClosed = '本机伴侣提前关闭了连接，请重试';
const String _msgProtocol = '本机伴侣返回了无法识别的数据，请确认伴侣版本后重试';
const String _msgExtraData = '本机伴侣返回了多余数据，已断开连接';
const String _msgFrameTooLarge = '本机伴侣返回的数据过长，已断开连接';
const String _msgRequestInvalid = '请求内容无法安全发送，请检查后重试';
const String _msgRequestTooLarge = '请求内容过大，无法发送给本机伴侣';
const String _msgRequestRejected = '本机伴侣未接受本次请求，请重新配对或稍后重试';
const String _msgOpUnsupported = '不支持的本机伴侣操作';
const String _msgPairingStoreFailed = '保存配对信息失败，请重试';
const String _msgExecutableVersionInvalid = '运行时版本号无效，无法生成运行时路径';
const String _msgLaunchExecutableInvalid = '手机端 Agent 运行时路径无效，请重新获取运行时';
const String _msgLaunchArgumentsInvalid = '手机端 Agent 启动参数无效，已拒绝启动';
const String _msgLaunchRejected = '本机伴侣未能启动 Agent 运行时，请稍后重试';
const String _msgPatchFileUnavailable = '读取 Agent 补丁文件失败，请重试或重新安装应用';
const String _msgLaunchEnvironmentInvalid = '模型连接配置格式无效，无法发送给本机伴侣，请检查后重试';
const String _msgCustomCredentialUnsupported =
    '当前使用的是自定义凭据变量，手机端伴侣无法安全传输，请在模型设置中改用标准 DEEPSEEK_API_KEY 凭据';
