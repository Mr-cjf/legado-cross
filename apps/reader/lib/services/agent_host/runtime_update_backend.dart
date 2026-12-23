import 'agent_host.dart';
import 'runtime_release_catalog.dart';

export 'runtime_release_catalog.dart' show RuntimeRelease;

/// 有副作用的 runtime 切换（activate/rollback）应答丢失，且一次只读回查
/// 仍无法确认结果时抛出。
///
/// 保持 [AgentHostErrorCode.runtimeUnavailable] 与原有中文提示、脱敏语义；
/// 调用方用 `is RuntimeStateUnconfirmedException` 判断，不应把它当作普通失败
/// 直接重试或误判为已恢复。
final class RuntimeStateUnconfirmedException extends AgentHostException {
  RuntimeStateUnconfirmedException(
    String message, {
    AgentHostErrorCode code = AgentHostErrorCode.runtimeUnavailable,
    super.cause,
  }) : super(code, message);
}

/// runtime 更新策略（由上层设置/持久化，backend 不读取）。
enum RuntimeUpdatePolicy { manual, notify, automatic }

/// 各平台共享的 runtime 更新后端契约。
///
/// 继承 [AgentRuntimeLocator] 的 `locate()`：解析当前应使用的 runtime。
///
/// 通用语义：
/// - [check]：只查询可更新版本（经 [RuntimeReleaseCatalog.latest]），
///   **不下载、不改变本地状态**；无可用更新或来源不受 App 管理时返回 null。
/// - [stage]：下载并校验 [release]，返回已安装且通过校验的 candidate；
///   **不切换 active 版本**。
/// - [activate]：上层用 candidate 做 SDK initialize 成功后调用；仅激活
///   已 stage 且再次校验通过的 candidate，失败不改变 active 版本。
/// - [previous]：返回上一版本（不激活）；无上一版返回 null。
/// - [rollback]：激活上一版本并返回；无上一版返回 null。
abstract interface class RuntimeUpdateBackend implements AgentRuntimeLocator {
  bool get isMobile;

  Future<RuntimeRelease?> check(ResolvedRuntime current);

  Future<ResolvedRuntime> stage(
    RuntimeRelease release, {
    void Function(AgentRuntimeInstallProgress progress)? onProgress,
  });

  Future<void> activate(ResolvedRuntime candidate);

  Future<ResolvedRuntime?> previous();

  Future<ResolvedRuntime?> rollback();
}

/// 移动端（配对主机管理 runtime）的更新后端契约。
abstract interface class MobileRuntimeBackend implements RuntimeUpdateBackend {
  /// 本地是否保存了配对记录。
  ///
  /// 该值只反映本地配对记录是否存在：本机伴侣离线时仍可能为 `true`，
  /// 不能据此判断当前可连接或配对仍被伴侣接受。需要确认连接与安装状态时请
  /// 调用 [locate] 等操作，无法连接时会返回可操作的中文提示。
  Future<bool> isPaired();

  Future<void> pair(String pairingCode);

  Future<void> unpair();
}
