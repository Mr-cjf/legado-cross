import 'dart:async';

import '../platform/platform_capabilities.dart';
import '../platform/platform_id.dart';
import 'system_proxy/linux_system_proxy_reader.dart';
import 'system_proxy/macos_system_proxy_reader.dart';
import 'system_proxy/system_proxy_reader.dart';
import 'system_proxy/system_proxy_types.dart';
import 'system_proxy/windows_system_proxy_reader.dart';

export 'system_proxy/system_proxy_reader.dart';
export 'system_proxy/system_proxy_types.dart';

/// 系统代理读取的默认总超时。
const Duration kSystemProxyProviderReadTimeout = Duration(seconds: 8);

/// 系统代理提供者：TTL 缓存 + 超时/异常降级 + 并发合并，具体读取交给
/// [SystemProxyReader]。
///
/// 平台差异不再由本类判定：装配根经 [createSystemProxyReader] 按能力矩阵
/// 选择读取器注入；默认 [NoopProxyReader] 恒返回 unsupported，不访问通道/进程
/// （测试安全）。结果缓存 [cacheTtl]（默认 30 秒），避免每个请求都跨平台读取；
/// 并发的 [read] 共享同一次读取（in-flight 合并）。读取失败（超时/异常）按
/// [SystemProxyReadStatus.unconfigured] 降级且不缓存，避免把瞬时故障固化一个
/// TTL；[readTimeout]（默认 8 秒）是单次读取的总超时。
///
/// 语义保持：PAC 非空时 [SystemProxyInfo.directiveForHost] 仍返回 `DIRECT`
/// （由下游降级直连并记录诊断），排除列表匹配与 `SourceRequest.proxy` 优先级
/// 均不在本类改变。
class SystemProxyProvider {
  SystemProxyProvider({
    SystemProxyReader? reader,
    DateTime Function()? now,
    this.cacheTtl = const Duration(seconds: 30),
    this.readTimeout = kSystemProxyProviderReadTimeout,
  }) : _reader = reader ?? const NoopProxyReader(),
       _now = now ?? DateTime.now;

  final SystemProxyReader _reader;
  final DateTime Function() _now;

  /// 结果缓存有效期；不大于零表示不缓存。
  final Duration cacheTtl;

  /// 单次读取的总超时；超时按未配置（直连）降级且不缓存。
  final Duration readTimeout;

  SystemProxyReadResult? _cachedResult;
  DateTime? _cachedAt;
  Future<SystemProxyReadResult>? _inFlight;

  /// 读取系统代理配置（三态），带 [cacheTtl] 缓存、并发合并与失败降级，
  /// 不向上抛异常。
  ///
  /// 命中缓存直接返回；并发调用共享同一个进行中的读取，只调用一次读取器。
  /// 读取器超时（[readTimeout]）或抛异常时，兜底按
  /// [SystemProxyReadStatus.unconfigured] 降级（与原 `getProxy()` 捕获异常返回
  /// null、按无代理直连处理的语义一致），不把异常抛到请求路径或 UI；该降级
  /// 结果不缓存，下次调用重新探测。读取器正常返回的三态按 [cacheTtl] 缓存，
  /// 避免不支持平台每个请求都重复判定。
  Future<SystemProxyReadResult> read() {
    final cachedAt = _cachedAt;
    final cached = _cachedResult;
    if (cached != null && cachedAt != null && cacheTtl > Duration.zero) {
      final elapsed = _now().difference(cachedAt);
      if (!elapsed.isNegative && elapsed < cacheTtl) {
        return Future<SystemProxyReadResult>.value(cached);
      }
    }
    final pending = _inFlight;
    if (pending != null) return pending;
    final future = _load();
    _inFlight = future;
    unawaited(
      future.then<void>(
        (_) => _clearInFlight(future),
        onError: (Object error, StackTrace stackTrace) =>
            _clearInFlight(future),
      ),
    );
    return future;
  }

  /// 执行一次实际读取并处理缓存；超时/异常统一降级为未配置且不缓存。
  Future<SystemProxyReadResult> _load() async {
    SystemProxyReadResult result;
    var failed = false;
    try {
      result = await _reader.read().timeout(readTimeout);
    } catch (_) {
      // 读取器超时或抛出异常：不向上抛，按未配置（直连）降级。
      result = const SystemProxyReadResult.unconfigured();
      failed = true;
    }
    if (!failed && cacheTtl > Duration.zero) {
      _cachedResult = result;
      _cachedAt = _now();
    } else {
      // 失败降级结果不缓存：下次读取重新探测，避免把瞬时故障固化一个 TTL。
      _cachedResult = null;
      _cachedAt = null;
    }
    return result;
  }

  /// 读取完成（成功或失败）后清理进行中的合并槽。
  void _clearInFlight(Future<SystemProxyReadResult> future) {
    if (identical(_inFlight, future)) _inFlight = null;
  }

  /// 获取当前系统代理配置；仅 configured 返回 [SystemProxyInfo]，其余返回 null。
  ///
  /// 兼容旧调用方：等价于 `read()` 后取 `isConfigured ? info : null`。
  Future<SystemProxyInfo?> getProxy() async {
    final result = await read();
    return result.isConfigured ? result.info : null;
  }

  /// 清除缓存（测试或主动刷新时用）；进行中的合并读取不受影响。
  void invalidateCache() {
    _cachedResult = null;
    _cachedAt = null;
  }
}

/// 按平台能力矩阵选择系统代理读取器（不缓存，由调用方持有）。
///
/// - android → [AndroidChannelProxyReader]（原生通道）；
/// - windows → [WindowsSystemProxyReader]（`reg query`）；
/// - macos → [MacosSystemProxyReader]（`scutil --proxy`）；
/// - linux → [LinuxSystemProxyReader]（环境变量 + GNOME `gsettings`）；
/// - ios / ohos / unknown 或 `systemProxyRead` 不可用 → [NoopProxyReader]
///   （恒 unsupported，不访问通道/进程）。
SystemProxyReader createSystemProxyReader(PlatformCapabilities caps) {
  if (!caps.systemProxyRead.isAvailable) return const NoopProxyReader();
  return switch (caps.platform) {
    PlatformId.android => const AndroidChannelProxyReader(),
    PlatformId.windows => const WindowsSystemProxyReader(),
    PlatformId.macos => const MacosSystemProxyReader(),
    PlatformId.linux => const LinuxSystemProxyReader(),
    PlatformId.ios ||
    PlatformId.ohos ||
    PlatformId.unknown => const NoopProxyReader(),
  };
}
