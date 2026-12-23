import 'agent_host.dart';
import 'mobile_bridge_client.dart';
import 'runtime_release_catalog.dart';
import 'runtime_update_backend.dart';

/// 移动端后端实际使用的配对主机桥接操作集合。
///
/// 生产实现由 [MobileBridgeClient] 适配（见 [_MobileBridgeClientAdapter]）；
/// 测试可注入内存 fake，不访问网络。
abstract interface class MobileRuntimeBridge {
  /// 本地是否保存了配对记录；离线时仍可为 true，不代表当前可连接。
  Future<bool> isPaired();

  Future<void> pair(String pairingCode);

  Future<void> unpair();

  Future<Map<String, dynamic>> request(
    String op, {
    Map<String, dynamic> fields = const {},
  });
}

final class _MobileBridgeClientAdapter implements MobileRuntimeBridge {
  _MobileBridgeClientAdapter(this._client);

  final MobileBridgeClient _client;

  @override
  Future<bool> isPaired() => _client.isPaired();

  @override
  Future<void> pair(String pairingCode) => _client.pair(pairingCode);

  @override
  Future<void> unpair() => _client.unpair();

  @override
  Future<Map<String, dynamic>> request(
    String op, {
    Map<String, dynamic> fields = const {},
  }) => _client.request(op, fields: fields);
}

final RegExp _runtimeVersionPattern = RegExp(
  r'^(?:0|[1-9][0-9]{0,8})\.(?:0|[1-9][0-9]{0,8})\.(?:0|[1-9][0-9]{0,8})'
  r'(?:-rc\.(?:0|[1-9][0-9]{0,8}))?$',
);

final RegExp _rcRuntimeVersionPattern = RegExp(r'^(\d+\.\d+\.\d+)-rc\.(\d+)$');

/// 已保存配对但无法连接本机伴侣时的可操作提示（不误称未配对）。
const String _msgCompanionRunningHint = '请确认本机伴侣正在运行并保持前台（不要被系统挂起或锁屏），然后重试';
const String _msgCompanionUnreachable =
    '已保存与本机伴侣的配对，但暂时无法连接本机伴侣。$_msgCompanionRunningHint';

/// 首次安装指引：必须说明执行位置是运行本机伴侣的同一个 Ubuntu 容器
/// （不是 Termux 本身）；始终在脚本目录执行，`--root` 是数据目录参数而非脚本目录。
const String _installGuide =
    '请在本机伴侣正在运行的同一个 Ubuntu 容器内（不是 Termux 本身）操作：'
    '始终先进入脚本目录 `cd /opt/legado-dsh-mobile`，再运行 '
    '`python3 mobile_runtime.py install`。'
    '若启动本机伴侣时自定义了 `--root`，请改为运行 '
    '`python3 mobile_runtime.py install --root <数据目录>`，'
    '并将 `<数据目录>` 替换为与伴侣相同的数据目录路径'
    '（例如 `--root /home/ubuntu/.legado-dsh-mobile`，尖括号占位符不要原样输入）；'
    '不要 cd 到数据目录运行脚本';

final class _HostStatus {
  const _HostStatus({
    required this.arch,
    required this.current,
    required this.previous,
  });

  final String arch;
  final String? current;
  final String? previous;
}

/// Android 手机端 runtime 更新后端。
///
/// 手机端不下载、不执行 runtime 二进制：真正下载/校验/激活/回退都由已配对
/// 的桌面主机（伴侣进程）完成。本后端只做协议映射与本地校验：
/// - runtime 平台固定为 `linux`（主机侧运行时），架构为 `x64` 或 `arm64`；
/// - 产出的 [ResolvedRuntime] 恒为 `source: downloaded`、
///   `verification: verified`、`platform: linux`，路径为
///   [MobileBridgeClient.executablePath]，仅代表受信任伴侣主机内运行时，
///   App 绝不执行该路径；
/// - [check] 经 [RuntimeReleaseCatalog.latest] 查询，不修改任何状态；
/// - [stage] 让主机下载并校验（不激活），先校验平台/架构/来源/升级；
/// - [activate] 只激活本实例已 stage 且与主机确认一致的 runtime；
/// - [previous] / [rollback] 映射主机 `status` / `rollback`；
/// - 主机响应不合法、架构不匹配或版本无效时一律抛脱敏错误。
final class AndroidMobileRuntimeBackend implements MobileRuntimeBackend {
  AndroidMobileRuntimeBackend({
    MobileBridgeClient? client,
    MobileRuntimeBridge? bridge,
    RuntimeReleaseCatalog? catalog,
  }) : assert(
         client != null || bridge != null,
         'either client or bridge must be provided',
       ),
       _bridge =
           bridge ??
           _MobileBridgeClientAdapter(
             (client ?? (throw ArgumentError.notNull('client'))),
           ),
       _catalog = catalog ?? PyPiRuntimeReleaseCatalog();

  static const String supportedPlatform = 'linux';
  static const Set<String> supportedArches = <String>{'x64', 'arm64'};

  final MobileRuntimeBridge _bridge;
  final RuntimeReleaseCatalog _catalog;

  String? _stagedVersion;
  String? _stagedArch;

  /// 串行队列：配对/重配对与 stage/activate/rollback/check 等流程不交错，
  /// 避免一个流程的先前 status 与后续请求落到不同伴侣或不同版本。
  Future<void> _queue = Future<void>.value();

  Future<T> _serial<T>(Future<T> Function() action) {
    final result = _queue.then((_) => action());
    _queue = result.then<void>(
      (_) {},
      onError: (Object error, StackTrace stack) {},
    );
    return result;
  }

  @override
  bool get isMobile => true;

  @override
  Future<ResolvedRuntime?> locate() => _serial(_locate);

  Future<ResolvedRuntime?> _locate() async {
    if (!await _isPaired()) {
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeUnavailable,
        '尚未与本机伴侣配对，请先通过配对码完成配对',
      );
    }
    final status = await _status();
    final current = status.current;
    if (current == null) {
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeUnavailable,
        '本机伴侣上尚未安装 runtime。$_installGuide；安装完成后重试',
      );
    }
    return _resolvedRuntime(status.arch, current);
  }

  @override
  Future<RuntimeRelease?> check(ResolvedRuntime current) =>
      _serial(() => _check(current));

  Future<RuntimeRelease?> _check(ResolvedRuntime current) async {
    if (!_isManaged(current)) return null;
    final status = await _status(expectedArch: current.arch);
    if (status.current != current.version) {
      // 主机上的 current 已与调用方持有的 runtime 不一致：既不能继续推荐，
      // 也不能静默返回 null 造成"无更新"的误导，需提示刷新状态。
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeUnavailable,
        '本机伴侣上的当前 runtime 版本（${status.current ?? '未安装'}）'
        '与本机正在使用的版本（${current.version}）不一致；'
        '请刷新 runtime 状态后重试',
      );
    }
    final release = await _catalog.latest(
      platform: supportedPlatform,
      arch: status.arch,
      currentVersion: current.version,
    );
    if (release == null) return null;
    _validateRelease(release, expectedArch: status.arch);
    if (compareRuntimeVersions(release.runtimeVersion, current.version) <= 0) {
      return null;
    }
    return release;
  }

  @override
  Future<ResolvedRuntime> stage(
    RuntimeRelease release, {
    void Function(AgentRuntimeInstallProgress progress)? onProgress,
  }) => _serial(() => _stage(release, onProgress: onProgress));

  Future<ResolvedRuntime> _stage(
    RuntimeRelease release, {
    void Function(AgentRuntimeInstallProgress progress)? onProgress,
  }) async {
    if (release.platform != supportedPlatform ||
        !supportedArches.contains(release.arch)) {
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeInstallFailed,
        '不支持的 runtime 发布平台或架构：${release.platform}/${release.arch}',
      );
    }
    _validateRelease(release, expectedArch: release.arch);

    final before = await _status();
    if (before.arch != release.arch) {
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeInstallFailed,
        '目标 runtime 架构 ${release.arch} 与本机伴侣架构 ${before.arch} 不一致，已取消更新',
      );
    }
    final current = before.current;
    if (current == null) {
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeInstallFailed,
        '本机伴侣上尚未安装当前 runtime，无法直接更新。$_installGuide；安装完成后再重试',
      );
    }
    if (compareRuntimeVersions(release.runtimeVersion, current) <= 0) {
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeInstallFailed,
        '目标版本 ${release.runtimeVersion} 不高于当前版本 $current，无需更新',
      );
    }

    onProgress?.call(
      const AgentRuntimeInstallProgress(
        phase: AgentRuntimeInstallPhase.downloading,
        message: '正在请求本机伴侣下载并校验 runtime',
      ),
    );
    final response = await _request(
      'stage',
      fields: <String, dynamic>{
        'release': <String, dynamic>{
          'runtimeVersion': release.runtimeVersion,
          'distributionVersion': release.distributionVersion,
          'platform': supportedPlatform,
          'arch': release.arch,
          'uri': release.uri.toString(),
          'sizeBytes': release.sizeBytes,
          'sha256': release.sha256,
        },
      },
    );
    final after = _parseStatus(
      response,
      expectedArch: release.arch,
      op: 'stage',
    );
    final staged = response['staged'];
    if (staged is! String || !_runtimeVersionPattern.hasMatch(staged)) {
      throw _protocolError('本机伴侣返回了无法识别的暂存版本');
    }
    if (staged != release.runtimeVersion) {
      throw _protocolError('本机伴侣暂存的版本与请求的版本不一致');
    }
    if (after.current != current) {
      throw _protocolError('本机伴侣在暂存期间改变了当前生效的 runtime');
    }
    _stagedVersion = staged;
    _stagedArch = release.arch;
    onProgress?.call(
      AgentRuntimeInstallProgress(
        phase: AgentRuntimeInstallPhase.completed,
        message: 'runtime ${release.runtimeVersion} 已暂存到本机伴侣',
      ),
    );
    return _resolvedRuntime(
      release.arch,
      staged,
      distributionVersion: release.distributionVersion,
    );
  }

  @override
  Future<void> activate(ResolvedRuntime candidate) =>
      _serial(() => _activate(candidate));

  Future<void> _activate(ResolvedRuntime candidate) async {
    if (!_isManaged(candidate)) {
      throw AgentHostException(
        AgentHostErrorCode.invalidArgument,
        '目标 runtime 不是本机伴侣托管的可信 runtime',
      );
    }
    final staged = _stagedVersion;
    final stagedArch = _stagedArch;
    if (staged == null || stagedArch == null) {
      throw AgentHostException(
        AgentHostErrorCode.invalidArgument,
        '没有已暂存的 runtime，请先下载并暂存更新',
      );
    }
    if (candidate.version != staged || candidate.arch != stagedArch) {
      throw AgentHostException(
        AgentHostErrorCode.invalidArgument,
        '目标 runtime 与已暂存的版本 $staged 不一致',
      );
    }
    Map<String, dynamic> response;
    try {
      response = await _request(
        'activate',
        fields: <String, dynamic>{'version': candidate.version},
      );
    } on AgentHostException catch (error) {
      if (_isDefinitiveRejection(error)) rethrow;
      // 响应断连/超时：伴侣可能已经写入成功。只读回查 status 一次，
      // 不重发有副作用的 activate 请求。
      final status = await _readStatusAfterInterrupted(candidate.arch);
      if (status != null && status.current == candidate.version) {
        _clearStage();
        return;
      }
      throw _unconfirmedState('activate');
    }
    final after = _parseStatus(
      response,
      expectedArch: candidate.arch,
      op: 'activate',
    );
    if (after.current != candidate.version) {
      throw _protocolError('本机伴侣未确认切换到版本 ${candidate.version}');
    }
    _clearStage();
  }

  @override
  Future<ResolvedRuntime?> previous() => _serial(_previous);

  Future<ResolvedRuntime?> _previous() async {
    final status = await _status();
    final previous = status.previous;
    if (previous == null) return null;
    return _resolvedRuntime(status.arch, previous);
  }

  @override
  Future<ResolvedRuntime?> rollback() => _serial(_rollback);

  Future<ResolvedRuntime?> _rollback() async {
    final before = await _status();
    final target = before.previous;
    if (target == null) return null;
    Map<String, dynamic> response;
    try {
      response = await _request('rollback');
    } on AgentHostException catch (error) {
      if (_isDefinitiveRejection(error)) rethrow;
      // 响应断连/超时：伴侣可能已经完成回退。只读回查 status 一次，
      // 不重发有副作用的 rollback 请求。
      final status = await _readStatusAfterInterrupted(before.arch);
      if (status != null && status.current == target) {
        _clearStage();
        return _resolvedRuntime(status.arch, target);
      }
      throw _unconfirmedState('rollback');
    }
    final after = _parseStatus(
      response,
      expectedArch: before.arch,
      op: 'rollback',
    );
    if (after.current != target) {
      throw _protocolError('本机伴侣未确认回退到版本 $target');
    }
    _clearStage();
    return _resolvedRuntime(after.arch, target);
  }

  /// 本地是否保存了配对记录；离线时仍可为 true，不代表当前可连接。
  @override
  Future<bool> isPaired() => _isPaired();

  @override
  Future<void> pair(String pairingCode) => _serial(() => _pair(pairingCode));

  Future<void> _pair(String pairingCode) async {
    try {
      await _bridge.pair(pairingCode);
    } on AgentHostException {
      rethrow;
    } catch (error) {
      throw AgentHostException(
        AgentHostErrorCode.runtimeUnavailable,
        '与本机伴侣配对失败，请确认本机伴侣正在运行并检查配对码后重试',
        cause: error,
      );
    }
    // 重新配对可能是另一个伴侣：旧伴侣的 staged 不再可用。
    _clearStage();
  }

  @override
  Future<void> unpair() => _serial(_unpair);

  Future<void> _unpair() async {
    try {
      await _bridge.unpair();
    } on AgentHostException {
      rethrow;
    } catch (error) {
      throw AgentHostException(
        AgentHostErrorCode.runtimeUnavailable,
        '断开与本机伴侣的配对失败，请稍后重试',
        cause: error,
      );
    }
    _clearStage();
  }

  Future<bool> _isPaired() async {
    try {
      return await _bridge.isPaired();
    } on AgentHostException {
      rethrow;
    } catch (error) {
      throw AgentHostException(
        AgentHostErrorCode.runtimeUnavailable,
        '无法读取与本机伴侣的配对状态，请稍后重试',
        cause: error,
      );
    }
  }

  Future<Map<String, dynamic>> _request(
    String op, {
    Map<String, dynamic> fields = const {},
  }) async {
    try {
      return await _bridge.request(op, fields: fields);
    } on AgentHostException {
      rethrow;
    } catch (error) {
      throw AgentHostException(
        AgentHostErrorCode.protocolError,
        '与本机伴侣的通信失败。$_msgCompanionRunningHint',
        cause: error,
      );
    }
  }

  Future<_HostStatus> _status({String? expectedArch}) async {
    final Map<String, dynamic> response;
    try {
      response = await _request('status');
    } on AgentHostException catch (error) {
      if (_isConnectionFailure(error)) {
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeUnavailable,
          _msgCompanionUnreachable,
          cause: error,
        );
      }
      rethrow;
    }
    return _parseStatus(response, expectedArch: expectedArch, op: 'status');
  }

  /// 本机伴侣离线或连接中断类错误（不是主机明确拒绝，也不是协议数据非法）。
  static bool _isConnectionFailure(AgentHostException error) =>
      error.code == AgentHostErrorCode.credentialsInvalid ||
      error.code == AgentHostErrorCode.hostNotStarted ||
      error.code == AgentHostErrorCode.hostExited ||
      error.code == AgentHostErrorCode.rpcTimeout;

  /// 明确的主机拒绝（请求未生效或已被主机显式拒绝）：不做状态回查。
  static bool _isDefinitiveRejection(AgentHostException error) =>
      error.code == AgentHostErrorCode.rpcError ||
      error.code == AgentHostErrorCode.invalidArgument;

  /// 副作用请求响应丢失后，仅做一次只读 `status` 核对；任何失败视为无法确认。
  Future<_HostStatus?> _readStatusAfterInterrupted(String expectedArch) async {
    try {
      final response = await _request('status');
      return _parseStatus(response, expectedArch: expectedArch, op: 'status');
    } catch (_) {
      return null;
    }
  }

  /// 无法确认副作用请求是否生效：不宣称已恢复，提示用户重连刷新。
  static RuntimeStateUnconfirmedException _unconfirmedState(String op) {
    final action = op == 'activate' ? '激活' : '回退';
    return RuntimeStateUnconfirmedException(
      '无法确认 runtime 是否已$action（与本机伴侣的连接可能已中断）；'
      '请重新连接本机伴侣并刷新状态',
    );
  }

  _HostStatus _parseStatus(
    Map<String, dynamic> response, {
    String? expectedArch,
    required String op,
  }) {
    if (response['ok'] != true) {
      throw _protocolError('本机伴侣未接受本次操作（$op）');
    }
    final arch = response['arch'];
    if (arch is! String || !supportedArches.contains(arch)) {
      throw _protocolError('本机伴侣返回了无法识别的架构（$op）');
    }
    if (expectedArch != null && arch != expectedArch) {
      throw _protocolError('本机伴侣的架构与本机预期不一致（$op）');
    }
    return _HostStatus(
      arch: arch,
      current: _optionalVersion(response['current'], 'current', op),
      previous: _optionalVersion(response['previous'], 'previous', op),
    );
  }

  String? _optionalVersion(Object? raw, String field, String op) {
    if (raw == null) return null;
    if (raw is! String || !_runtimeVersionPattern.hasMatch(raw)) {
      throw _protocolError('本机伴侣返回了无效的版本信息（$op）');
    }
    return raw;
  }

  void _validateRelease(
    RuntimeRelease release, {
    required String expectedArch,
  }) {
    if (release.platform != supportedPlatform || release.arch != expectedArch) {
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeInstallFailed,
        '不支持的 runtime 发布平台或架构：${release.platform}/${release.arch}',
      );
    }
    try {
      release.validate();
    } on FormatException catch (error) {
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeVerificationFailed,
        'runtime 发布包校验失败：${error.message}',
        cause: error,
      );
    }
  }

  ResolvedRuntime _resolvedRuntime(
    String arch,
    String version, {
    String? distributionVersion,
  }) {
    return ResolvedRuntime(
      source: AgentRuntimeSource.downloaded,
      platform: supportedPlatform,
      arch: arch,
      executablePath: MobileBridgeClient.executablePath(version),
      version: version,
      distributionVersion:
          distributionVersion ?? _distributionVersionOf(version),
      verification: AgentRuntimeVerification.verified,
    );
  }

  static bool _isManaged(ResolvedRuntime runtime) =>
      runtime.source == AgentRuntimeSource.downloaded &&
      runtime.verification == AgentRuntimeVerification.verified &&
      runtime.platform == supportedPlatform &&
      supportedArches.contains(runtime.arch) &&
      _runtimeVersionPattern.hasMatch(runtime.version);

  void _clearStage() {
    _stagedVersion = null;
    _stagedArch = null;
  }

  static AgentHostException _protocolError(String message) =>
      AgentHostException(AgentHostErrorCode.protocolError, message);

  static String _distributionVersionOf(String runtimeVersion) {
    final match = _rcRuntimeVersionPattern.firstMatch(runtimeVersion);
    if (match == null) return runtimeVersion;
    return '${match.group(1)}rc${match.group(2)}';
  }
}
