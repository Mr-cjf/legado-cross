/// Agent 接入控制器：三态模式（关闭 / 外接 dsh / 内嵌 dsh）持久化、本地服务启停、
/// 内嵌 Agent 宿主生命周期、令牌轮换与书源草案确认。
///
/// - 模式持久化到 [ReaderStorage] 的 `reader.agent.v2`（[AgentModeSettings]，兼容迁移
///   旧 `reader.agent.v1`）；令牌以 `tokens.v1.json`（[AgentCredentialsStore]）为唯一
///   事实来源，不写入本存储；
/// - 默认关闭、不监听端口；外接/内嵌模式都会启动 [AgentHostControl]（MCP 1236 /
///   调试 WS 1235），内嵌模式额外定位/安装运行时并启动 [EmbeddedAgentHost]；
/// - 草案的确认保存只在本机 UI 发起（[confirmDraft]）。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show ChangeNotifier, debugPrint;

import '../../../app/agent_credentials.dart';
import '../../../app/embedded_agent_host.dart';
import '../../../app/service_host.dart';
import '../../../core/legado_core.dart';
import '../../../core/persistence/atomic_json_store.dart';
import '../../../core/platform/platform_capabilities.dart';
import '../../../core/platform/platform_id.dart';
import '../../../services/agent/source_draft_service.dart';
import '../../../services/agent_host/agent_host.dart';
import '../../../services/agent_host/file_agent_host_config_store.dart';
import '../../../services/agent_host/file_agent_session_store.dart';
import '../../../services/agent_host/file_model_credentials_store.dart';
import '../../../services/agent_host/runtime_log.dart';
import '../../../services/agent_host/runtime_update_backend.dart';
import '../../../services/debug_ws/debug_ws.dart';
import '../../../services/mcp/mcp.dart';
import '../data/reader_storage.dart';
import 'agent_chat_controller.dart';
import 'agent_settings_gateway_impl.dart';

part 'agent_runtime_update.dart';

/// 本地服务宿主的可测试抽象：真实实现为 [ServiceHostAgentHost]，
/// 测试注入 fake 以避免真正监听端口。
abstract interface class AgentHostControl {
  bool get mcpRunning;

  bool get debugWsRunning;

  Object? get mcpError;

  Object? get debugWsError;

  String get mcpEndpoint;

  String get debugWsEndpoint;

  McpServerConfig get mcpConfig;

  DebugWsConfig get debugWsConfig;

  /// MCP 服务实际监听端口（未启动时为配置端口）。
  int get mcpPort;

  Future<void> start();

  Future<void> stop();

  /// 更新配置；服务运行中调用抛 [StateError]（只替换配置，不自动启停）。
  void updateConfigs({
    McpServerConfig? mcpConfig,
    DebugWsConfig? debugWsConfig,
  });
}

/// [ServiceHost] 的 [AgentHostControl] 适配器。
class ServiceHostAgentHost implements AgentHostControl {
  ServiceHostAgentHost(this.host);

  final ServiceHost host;

  @override
  bool get mcpRunning => host.mcpRunning;

  @override
  bool get debugWsRunning => host.debugWsRunning;

  @override
  Object? get mcpError => host.mcpError;

  @override
  Object? get debugWsError => host.debugWsError;

  @override
  String get mcpEndpoint => host.mcpEndpoint;

  @override
  String get debugWsEndpoint {
    final config = host.debugWsConfig;
    return 'ws://${config.host}:${host.debugWsPort ?? config.port}';
  }

  @override
  McpServerConfig get mcpConfig => host.mcpConfig;

  @override
  DebugWsConfig get debugWsConfig => host.debugWsConfig;

  @override
  int get mcpPort => host.mcpPort;

  @override
  Future<void> start() => host.start();

  @override
  Future<void> stop() => host.stop();

  @override
  void updateConfigs({
    McpServerConfig? mcpConfig,
    DebugWsConfig? debugWsConfig,
  }) => host.updateConfigs(mcpConfig: mcpConfig, debugWsConfig: debugWsConfig);
}

/// 内嵌 Agent 运行时「安装条件」状态（只读查询结果，不含下载副作用）。
enum AgentInstallStatus {
  /// 已安装并通过校验，可直接启动或检查更新。
  installed,

  /// 未安装但满足安装条件：经用户确认后可执行「下载并安装」。
  installable,

  /// 当前平台没有可用的内嵌运行时（能力见
  /// `PlatformCapabilities.embeddedAgentRuntime`），或清单与当前平台/架构不匹配。
  unsupportedPlatform,

  /// 缺少清单/安装器，或只读检查本身失败（原因见 [AgentInstallCondition.reason]）。
  unavailable,
}

/// 内嵌 Agent 运行时安装条件的只读快照：读取本机能力/已有版本，不触发下载。
final class AgentInstallCondition {
  const AgentInstallCondition({
    required this.status,
    this.reason,
    this.installedVersion,
    this.targetVersion,
    this.targetPlatform,
    this.targetArch,
    this.downloadBytes,
  });

  final AgentInstallStatus status;

  /// 不可安装的原因或状态说明（可为 null）。
  final String? reason;

  /// 已安装的运行版本（仅 [AgentInstallStatus.installed] 有值）。
  final String? installedVersion;

  /// 目标安装版本（未安装时取运行时清单版本）。
  final String? targetVersion;

  final String? targetPlatform;

  final String? targetArch;

  /// 已知体积（清单提供时），未知总量时为 null。
  final int? downloadBytes;

  bool get installed => status == AgentInstallStatus.installed;

  /// 是否可经用户确认「下载并安装」。
  bool get canInstall => status == AgentInstallStatus.installable;

  @override
  String toString() =>
      'AgentInstallCondition(status: ${status.name}, reason: $reason, '
      'installedVersion: $installedVersion, targetVersion: $targetVersion)';
}

/// 内嵌 Agent 宿主最近一次退出的可观测信息（供状态卡与诊断展示）。
final class EmbeddedHostExitInfo {
  const EmbeddedHostExitInfo({
    required this.exitCode,
    this.signal,
    required this.unexpected,
    required this.at,
  });

  /// 进程退出码；拿不到时为 null。
  final int? exitCode;

  /// 终止信号（平台提供时，如 `SIGKILL`）。
  final String? signal;

  /// 是否非预期退出（预期停止 / 切换模式 / 关闭时为 false）。
  final bool unexpected;

  /// 退出事件时间。
  final DateTime at;

  @override
  String toString() =>
      'EmbeddedHostExitInfo(exitCode: $exitCode, signal: $signal, '
      'unexpected: $unexpected, at: $at)';
}

/// 书源草案与 Agent 接入的界面状态控制器。
class AgentIntegrationController extends ChangeNotifier {
  AgentIntegrationController({
    required this.host,
    required this.credentials,
    required this.draftService,
    required this.repository,
    required this.storage,
    this.onSourcesChanged,
    this.rotateRestartDelay,
    EmbeddedAgentHost? embeddedAgentHost,
    this.runtimeManifest,
    this.runtimeLocator,
    this.runtimeInstaller,
    AgentSessionStore? agentSessionStore,
    AgentHostConfigStore? agentHostConfigStore,
    ModelCredentialsStore? modelCredentialsStore,
    AgentHostLayout? agentHostLayout,
    this.chatControllerFactory,
    this.embeddedRestartDelay = defaultEmbeddedRestartDelay,
    this.embeddedRestartWindow = defaultEmbeddedRestartWindow,
    this.embeddedRestartMaxAttempts = defaultEmbeddedRestartMaxAttempts,
    String? operatingSystem,
  }) : embeddedAgentHost = embeddedAgentHost ?? EmbeddedAgentHost(),
       _ownsEmbeddedHost = embeddedAgentHost == null,
       _layout = agentHostLayout,
       _agentSessionStore =
           agentSessionStore ??
           (agentHostLayout == null
               ? null
               : FileAgentSessionStore(layout: agentHostLayout)),
       _agentHostConfigStore =
           agentHostConfigStore ??
           (agentHostLayout == null
               ? null
               : FileAgentHostConfigStore(
                   store: AtomicJsonStore(agentHostLayout.configFile),
                   legacyStore: AtomicJsonStore(
                     agentHostLayout.legacyConfigFile,
                   ),
                 )),
       _modelCredentialsStore =
           modelCredentialsStore ??
           (agentHostLayout == null
               ? null
               : FileModelCredentialsStore(
                   store: AtomicJsonStore(agentHostLayout.modelCredentialsFile),
                 )),
       _platformId = operatingSystem == null
           ? platformIdForCurrent()
           : platformIdForOperatingSystem(operatingSystem) {
    _embeddedHostSubscription = this.embeddedAgentHost.events.listen(
      _onEmbeddedHostEvent,
      // 错误详情可能含带令牌的地址；启动失败仍由原有启动流程负责呈现。
      onError: (Object error, StackTrace stack) {},
    );
    _embeddedRuntimeLogSubscription = this.embeddedAgentHost.runtimeLogEntries
        .listen(
          (_) => _scheduleRuntimeLogNotify(),
          onError: (Object error, StackTrace stack) {},
        );
  }

  /// 模式持久化键（v2）；兼容迁移旧 `reader.agent.v1`。
  static const String storageKey = AgentModeSettings.v2Key;

  /// 内嵌宿主意外退出后自动重启的等待间隔（默认 8 秒）。
  static const Duration defaultEmbeddedRestartDelay = Duration(seconds: 8);

  /// 自动重启次数的统计窗口（默认 10 分钟）。
  static const Duration defaultEmbeddedRestartWindow = Duration(minutes: 10);

  /// 单个统计窗口内最多自动重启的次数（默认 2 次），达上限后等待手动重试。
  static const int defaultEmbeddedRestartMaxAttempts = 2;

  final AgentHostControl host;
  final AgentCredentialsStore credentials;
  final SourceDraftService draftService;
  final BookSourceRepository repository;
  final ReaderStorage storage;
  final Future<void> Function()? onSourcesChanged;
  final Duration? rotateRestartDelay;

  /// 内嵌宿主意外退出后自动重启的等待间隔（测试可注入更短间隔）。
  final Duration embeddedRestartDelay;

  /// 自动重启次数的统计窗口。
  final Duration embeddedRestartWindow;

  /// 单个统计窗口内最多自动重启的次数。
  final int embeddedRestartMaxAttempts;

  /// 稳定身份的内嵌 Agent 宿主代理。
  final EmbeddedAgentHost embeddedAgentHost;
  final bool _ownsEmbeddedHost;

  /// 内嵌 Agent 运行时清单/定位器/安装器（生产由 [AppRuntime] 注入）。
  final AgentRuntimeManifest? runtimeManifest;
  final AgentRuntimeLocator? runtimeLocator;
  final AgentRuntimeInstaller? runtimeInstaller;

  /// 归一化后的平台标识（仅用于桌面运行时清单的平台判定与能力矩阵查询）；
  /// 默认取 [platformIdForCurrent]，测试可经 `operatingSystem` 注入以在任意
  /// 宿主机验证平台映射。
  final PlatformId _platformId;

  /// 当前端能力矩阵：未注入 `operatingSystem` 时即
  /// `PlatformCapabilities.current`；注入时按注入平台构造，保证测试在任意
  /// 宿主机上判定与文案一致。
  PlatformCapabilities get _capabilities =>
      PlatformCapabilities.forPlatform(_platformId);

  /// 测试可注入聊天控制器工厂；默认创建真实 [AgentChatController]。
  final AgentChatController Function(AgentIntegrationController controller)?
  chatControllerFactory;

  final AgentHostLayout? _layout;
  final AgentSessionStore? _agentSessionStore;
  final AgentHostConfigStore? _agentHostConfigStore;
  final ModelCredentialsStore? _modelCredentialsStore;

  AgentMode _mode = AgentMode.off;
  // 最近一次请求的目标模式（setMode/_applyMode 同步记录）：安装/启动中途被
  // 切到 off/external 时据此放弃继续启动宿主，不覆盖随后的关停。
  AgentMode? _requestedMode;
  bool _initialized = false;
  bool _busy = false;
  String? _actionError;
  String? _lastSuccessMessage;
  int _successSeq = 0;
  bool _modeExplicitlySet = false;
  int _refreshSeq = 0;
  List<SourceDraft> _drafts = const <SourceDraft>[];
  bool _disposed = false;

  // 内嵌模式状态
  static const String _embeddedHostExitedMessage = '内嵌 AI 助手连接已中断，请重试启动';
  StreamSubscription<AgentHostEvent>? _embeddedHostSubscription;
  StreamSubscription<RuntimeLogEntry>? _embeddedRuntimeLogSubscription;

  /// 运行时日志通知的最小合并间隔（≥100ms），避免逐行日志触发整棵界面重建。
  static const Duration runtimeLogNotifyInterval = Duration(milliseconds: 100);
  Timer? _runtimeLogNotifyTimer;
  String? _embeddedError;
  // 上次退出信息与自动重启状态（仅内嵌模式、宿主意外退出时推进）。
  EmbeddedHostExitInfo? _embeddedLastExit;
  int _embeddedRestartAttempts = 0;
  DateTime? _embeddedNextRetryAt;
  bool _embeddedAutoRestartExhausted = false;
  Timer? _embeddedRestartTimer;
  final List<DateTime> _embeddedRestartScheduledAt = <DateTime>[];
  AgentRuntimeInstallProgress? _runtimeInstallProgress;
  bool _installingRuntime = false;
  // 只读安装条件快照，以及「已检查但未安装、需用户确认」标记：进入设置或
  // 切换模式只读不下载，首装必须由 [confirmEmbeddedInstall] 发起。
  AgentInstallCondition? _installCondition;
  bool _installNeedsConfirmation = false;
  // 仅 [confirmEmbeddedInstall] 执行期间为 true：允许真正下载安装运行时。
  bool _installAuthorized = false;
  AgentChatController? _chatController;

  // 运行时更新 / 手机配对状态（仅 runtimeLocator 实现 RuntimeUpdateBackend 时启用）
  bool _updateBusy = false;
  bool _runtimeUpdateAvailable = false;
  bool _runtimeRollbackAvailable = false;
  RuntimeUpdatePolicy _runtimeUpdatePolicy = RuntimeUpdatePolicy.notify;
  String? _currentRuntimeVersion;
  String? _availableRuntimeVersion;
  String? _runtimeUpdateMessage;
  int? _runtimeDownloadBytes;
  AgentRuntimeInstallProgress? _updateProgress;
  bool _mobilePaired = false;
  RuntimeRelease? _availableRelease;
  final Map<String, String> _suppressedAutoVersions = <String, String>{};
  DateTime? _runtimeLastChecked;
  DateTime? _rollbackProbedAt;
  int _runtimeOpSeq = 0;
  Completer<bool>? _autoWaitCancel;
  bool _autoApplyPending = false;
  bool _mobileUnpairing = false;
  ResolvedRuntime? _pendingCandidate;
  // 有副作用的运行时切换结果无法确认（如 activate/rollback 应答丢失）：
  // 需通过 retry/重连重新定位并同步实际宿主后才能继续更新操作。
  bool _runtimeStateUnconfirmed = false;

  // 模式切换串行队列：并发 setMode/重试/重启按调用顺序排队。
  Future<void> _modeQueue = Future<void>.value();

  // 退出开始后立即封锁新启动；最终关闭由宿主所有者负责。
  bool _webShutdownRequested = false;
  Future<void>? _webShutdownFuture;

  RuntimeUpdateBackend? get _updateBackend {
    final locator = runtimeLocator;
    return locator is RuntimeUpdateBackend ? locator : null;
  }

  MobileRuntimeBackend? get _mobileBackend {
    final backend = _updateBackend;
    return backend is MobileRuntimeBackend ? backend : null;
  }

  EmbeddedAndroidRuntime? get _embeddedAndroidBackend {
    final backend = _updateBackend;
    return backend is EmbeddedAndroidRuntime ? backend : null;
  }

  // -------------------------------------------------------------------------
  // 只读状态
  // -------------------------------------------------------------------------

  /// 当前接入模式（默认关闭）。
  AgentMode get mode => _mode;

  /// 兼容旧语义：非关闭模式视为「已启用」。
  bool get enabled => _mode != AgentMode.off;

  /// 是否已完成 [init]。
  bool get initialized => _initialized;

  /// 是否有动作正在进行（界面据此禁用按钮）。
  bool get busy => _busy;

  /// 最近一次动作的错误说明（可清除）。
  String? get actionError => _actionError;

  /// 最近一次成功动作的提示文本（供界面 SnackBar 使用）。
  String? get lastSuccessMessage => _lastSuccessMessage;

  /// 成功提示的单调递增计数：每次写入 [lastSuccessMessage] 自增，
  /// 界面据此判断本次动作是否产生新成功（同文案连续成功也能再次提示）。
  int get successSeq => _successSeq;

  bool get mcpRunning => host.mcpRunning;

  bool get debugWsRunning => host.debugWsRunning;

  /// MCP 服务启动错误的可读说明。
  String? get mcpError => _describeError(host.mcpError);

  /// 调试 WebSocket 启动错误的可读说明。
  String? get debugWsError => _describeError(host.debugWsError);

  String get mcpEndpoint => host.mcpEndpoint;

  String get debugWsEndpoint => host.debugWsEndpoint;

  String get mcpToken => credentials.current.mcpToken;

  String get wsToken => credentials.current.wsToken;

  /// 内嵌 Agent 最近一次启动/安装错误（可清除/重试）。
  String? get embeddedError => _embeddedError;

  /// 内嵌宿主最近一次退出的可观测信息；尚未退出时为 null。
  EmbeddedHostExitInfo? get embeddedLastExit => _embeddedLastExit;

  /// 当前统计窗口内已安排的自动重启次数。
  int get embeddedRestartAttempts => _embeddedRestartAttempts;

  /// 下一次自动重启的时间；未安排自动重启时为 null。
  DateTime? get embeddedNextRetryAt => _embeddedNextRetryAt;

  /// 是否已达自动重启上限（已停止自动重启，等待手动重试）。
  bool get embeddedAutoRestartExhausted => _embeddedAutoRestartExhausted;

  /// 运行时安装进度；未在安装时为 null。
  AgentRuntimeInstallProgress? get runtimeInstallProgress =>
      _runtimeInstallProgress;

  /// 是否正在安装内嵌 Agent 运行时。
  bool get installingRuntime => _installingRuntime;

  /// 内嵌宿主当前状态。
  AgentHostState get embeddedHostState => embeddedAgentHost.state;

  /// 内嵌宿主是否已就绪（无错误且内部实例 ready）。
  bool get embeddedReady =>
      _embeddedError == null && embeddedAgentHost.state == AgentHostState.ready;

  /// 内嵌 Web 视图（当前 tab）应加载的地址：仅内嵌模式且宿主就绪时返回，
  /// 其它状态（关闭/外接/未就绪/出错）返回 null，视图据此卸载并停止加载。
  Uri? get embeddedWebUri =>
      !_webShutdownRequested && _mode == AgentMode.embedded && embeddedReady
      ? embeddedAgentHost.webUri
      : null;

  /// 内嵌 DSH 最近保留的运行时日志（stdout / stderr，已脱敏、跨重启保留）。
  List<RuntimeLogEntry> get runtimeLogs => embeddedAgentHost.runtimeLogs;

  /// 当前保留运行时日志的 UTF-8 总字节数（读取缓冲计数，不复制不重新编码）。
  int get runtimeLogByteCount => embeddedAgentHost.runtimeLogBytes;

  /// 清空本机保留的运行时日志（只清内存中的环形缓冲，不影响宿主进程）。
  void clearRuntimeLogs() {
    if (_disposed) return;
    _runtimeLogNotifyTimer?.cancel();
    _runtimeLogNotifyTimer = null;
    embeddedAgentHost.clearRuntimeLogs();
    _notify();
  }

  /// 是否已开始退出前停止内嵌 Web 宿主；为 true 后不得再启动新宿主。
  bool get webShutdownRequested => _webShutdownRequested;

  /// 同步阻止新启动及在途安装完成后的续启；不关闭外部所有者的宿主。
  /// 正式退出随后直接等待 AppRuntime.close()，避免 stop/close 双重关停。
  void prepareForShutdown() {
    _webShutdownRequested = true;
    // 关闭/退出开始后不得再自动重启内嵌宿主。
    _embeddedRestartTimer?.cancel();
    _embeddedRestartTimer = null;
    _embeddedNextRetryAt = null;
  }

  /// 冒烟入口兼容：阻止续启并等待统一宿主停止（不进入终态）。
  /// 正式应用退出使用 [prepareForShutdown] 后由 AppRuntime 统一关闭。
  Future<void> closeWebHosts() {
    prepareForShutdown();
    return _webShutdownFuture ??= embeddedAgentHost.stop();
  }

  /// 内嵌会话存储（未注入且无目录布局时为 null）。
  AgentSessionStore? get agentSessionStore => _agentSessionStore;

  /// 内嵌 Agent 模型配置存储（未注入且无目录布局时为 null）。
  AgentHostConfigStore? get agentHostConfigStore => _agentHostConfigStore;

  /// 模型 API Key 存储（未注入且无目录布局时为 null）。
  ModelCredentialsStore? get modelCredentialsStore => _modelCredentialsStore;

  /// 内嵌会话控制器；尚未创建时为 null。
  AgentChatController? get chatController => _chatController;

  // -------------------------------------------------------------------------
  // 运行时更新 / 手机配对（公共 API）
  // -------------------------------------------------------------------------

  /// 当前运行时定位器是否支持独立更新控制。
  bool get runtimeUpdatesSupported => _updateBackend != null;

  /// 当前是否为旧手机伴侣运行时（仅 [MobileRuntimeBackend]，需要配对）。
  ///
  /// Android 单 APK 内嵌运行时不是手机伴侣，此值为 false。
  bool get mobileRuntime => _mobileBackend != null;

  /// 当前运行时是否由 Android 单 APK 内嵌后端提供（无需配对）。
  bool get embeddedAndroid => _embeddedAndroidBackend != null;

  /// 手机伴侣是否已配对。
  bool get mobilePaired => _mobilePaired;

  /// 是否有更新 / 配对操作正在进行。
  bool get updateBusy => _updateBusy;

  bool get runtimeUpdateAvailable => _runtimeUpdateAvailable;

  bool get runtimeRollbackAvailable => _runtimeRollbackAvailable;

  /// 运行时切换结果是否处于无法确认状态（需重试/重新连接同步）。
  bool get runtimeStateUnconfirmed => _runtimeStateUnconfirmed;

  /// 最近一次只读检查得到的运行时安装条件（未检查时为 null）。
  AgentInstallCondition? get installCondition => _installCondition;

  /// 已检查出可安装但尚未经用户确认首装。
  bool get installNeedsConfirmation => _installNeedsConfirmation;

  RuntimeUpdatePolicy get runtimeUpdatePolicy => _runtimeUpdatePolicy;

  String? get currentRuntimeVersion => _currentRuntimeVersion;

  String? get availableRuntimeVersion => _availableRuntimeVersion;

  String? get runtimeUpdateMessage => _runtimeUpdateMessage;

  int? get runtimeDownloadBytes => _runtimeDownloadBytes;

  AgentRuntimeInstallProgress? get updateProgress => _updateProgress;

  Future<void> setRuntimeUpdatePolicy(RuntimeUpdatePolicy policy) =>
      _runtimeSetPolicy(this, policy);

  Future<void> checkRuntimeUpdate() => _runtimeCheck(this);

  Future<void> applyRuntimeUpdate() => _runtimeApply(this);

  Future<void> rollbackRuntimeUpdate() => _runtimeRollback(this);

  Future<void> pairMobileRuntime(String code) => _runtimePairMobile(this, code);

  Future<void> unpairMobileRuntime() => _runtimeUnpairMobile(this);

  /// 当前草案列表（按服务返回顺序）。
  List<SourceDraft> get drafts => List<SourceDraft>.unmodifiable(_drafts);

  /// 待处理（未应用）草案数量。
  int get pendingCount => _drafts.where((d) => !d.applied).length;

  /// 该草案是否可确认保存。
  bool isConfirmEnabled(SourceDraft draft) =>
      !draft.applied &&
      draft.status != DraftStatus.applied &&
      draft.status == DraftStatus.verified &&
      (draft.verification?.verified ?? false);

  /// 确认按钮不可用的原因（可用时返回 null）。
  String? confirmDisabledReason(SourceDraft draft) {
    if (draft.applied || draft.status == DraftStatus.applied) return '已确认保存';
    final verified = draft.verification?.verified ?? false;
    switch (draft.status) {
      case DraftStatus.verified:
        return verified ? null : '请先完成调试验证';
      case DraftStatus.unverified:
        return '请先完成调试验证';
      case DraftStatus.failed:
        return '最近验证失败，请重新调试';
      case DraftStatus.stale:
        return '需重新调试';
      case DraftStatus.applied:
        return '已确认保存';
    }
  }

  // -------------------------------------------------------------------------
  // 初始化与模式
  // -------------------------------------------------------------------------

  /// 读取持久化模式；非关闭模式则启动本地服务（内嵌模式额外执行内嵌启动流程），
  /// 随后刷新草案列表。旧 v1 值会升级写入 v2。
  Future<void> init() async {
    String? v2;
    String? v1;
    try {
      v2 = await storage.readString(AgentModeSettings.v2Key);
      v1 = await storage.readString(AgentModeSettings.legacyV1Key);
    } catch (_) {
      v2 = null;
      v1 = null;
    }
    final stored = AgentModeSettings.decode(v2Value: v2, legacyV1Value: v1);
    // 读取期间若用户已显式切换模式，不被磁盘旧值覆盖。
    if (!_modeExplicitlySet) {
      _mode = stored;
    }
    _initialized = true;
    _notify();
    // 独立更新设置（策略/上次检查/抑制版本）与手机配对状态，仅在支持更新的后端启用。
    if (_updateBackend != null) {
      await _runtimeUpdateInit(this);
    }
    // 旧版迁移：v2 缺失而 v1 存在时升级写入 v2（并移除 v1）。
    if (v2 == null && v1 != null) {
      await _persistMode(_mode);
    }
    if (_mode != AgentMode.off) {
      await _enqueueMode(() async {
        _busy = true;
        try {
          await _applyMode(_mode, persist: false);
        } finally {
          _busy = false;
          _notify();
        }
      });
    } else {
      _notify();
    }
    await refreshDrafts();
  }

  /// 设置接入模式：先持久化，再启动/停止本地服务；内嵌模式额外执行运行时
  /// 定位/安装与宿主启动流程。并发调用按调用顺序串行执行，重复设置幂等。
  Future<void> setMode(AgentMode mode) {
    _modeExplicitlySet = true;
    _requestedMode = mode;
    return _enqueueMode(() async {
      if (_disposed) return;
      _busy = true;
      try {
        await _applyMode(mode, persist: true);
      } finally {
        _busy = false;
        _notify();
      }
    });
  }

  /// 兼容旧接口：true → 外接 dsh，false → 关闭。
  Future<void> setEnabled(bool value) =>
      setMode(value ? AgentMode.external : AgentMode.off);

  /// 只读检查内嵌 Agent 运行时的安装条件：不下载、不安装、不启动宿主。
  ///
  /// 结果写入 [installCondition]；可安装但未安装时置 [installNeedsConfirmation]。
  Future<AgentInstallCondition> checkInstallCondition() async {
    final condition = await _readInstallCondition();
    if (_disposed) return condition;
    _installCondition = condition;
    _installNeedsConfirmation = condition.canInstall;
    _notify();
    return condition;
  }

  /// 用户确认后的首装入口：下载并安装内嵌 Agent 运行时，成功后继续启动内嵌宿主。
  ///
  /// 仅内嵌模式下有效，复用模式串行队列；安装/启动期间持有操作锁，
  /// 重复确认与重试会被忽略，失败后再次调用可重试。
  Future<void> confirmEmbeddedInstall() {
    if (_disposed || _webShutdownRequested || _busy || _installingRuntime) {
      return Future<void>.value();
    }
    return _enqueueMode(() async {
      if (_disposed || _mode != AgentMode.embedded) return;
      _busy = true;
      _embeddedError = null;
      _actionError = null;
      _installNeedsConfirmation = false;
      _installAuthorized = true;
      // 用户确认安装/重装属于手动启动：重置自动重启计数。
      _resetEmbeddedAutoRestart();
      _notify();
      try {
        await _startEmbedded(
          restartIfReady: embeddedAgentHost.state == AgentHostState.ready,
        );
      } finally {
        _installAuthorized = false;
        _busy = false;
        _notify();
      }
    });
  }

  /// 启动失败后的重试：仅在非关闭模式下重新启动。
  ///
  /// 与 [setMode]/[retryEmbedded] 共用模式队列，保证与并发模式切换串行且不丢失；
  /// 内嵌模式下重跑内嵌启动流程（而非只重启本地服务）。队列内的操作直接调内部
  /// 启动方法，避免重入同一队列造成死锁。
  Future<void> retry() {
    // 首装/启动进行中忽略重复重试，避免排队后重复启宿主。
    if (_disposed || _busy || _installingRuntime) return Future<void>.value();
    return _enqueueMode(() async {
      if (_disposed || _mode == AgentMode.off) return;
      _busy = true;
      _actionError = null;
      _notify();
      try {
        if (_mode == AgentMode.embedded) {
          // 用户手动重试：重置自动重启计数。
          _resetEmbeddedAutoRestart();
          await _startEmbedded(
            restartIfReady: embeddedAgentHost.state == AgentHostState.ready,
          );
        } else {
          await _startHost(busyAlreadySet: true);
        }
      } finally {
        _busy = false;
        _notify();
      }
    });
  }

  /// 重新执行内嵌 Agent 启动流程（仅内嵌模式下有效）。
  Future<void> retryEmbedded() {
    if (_disposed || _mode != AgentMode.embedded) return Future<void>.value();
    // 首装/启动进行中忽略重复重试，避免排队后再次重启刚就绪的宿主。
    if (_installingRuntime || _busy) return Future<void>.value();
    return _enqueueMode(() async {
      if (_disposed || _mode != AgentMode.embedded) return;
      _busy = true;
      _embeddedError = null;
      // 用户手动重试启动：重置自动重启计数并取消等待中的自动重启。
      _resetEmbeddedAutoRestart();
      _notify();
      try {
        final restart = embeddedAgentHost.state == AgentHostState.ready;
        await _startEmbedded(restartIfReady: restart);
      } finally {
        _busy = false;
        _notify();
      }
    });
  }

  /// 串行执行模式切换相关操作；单次失败不毒化队列。
  Future<void> _enqueueMode(Future<void> Function() action) {
    final result = _modeQueue.then((_) async {
      if (_disposed || _webShutdownRequested) return;
      await action();
    });
    _modeQueue = result.then<void>(
      (_) {},
      onError: (Object error, StackTrace stack) {},
    );
    return result;
  }

  Future<void> _applyMode(AgentMode mode, {required bool persist}) async {
    _actionError = null;
    final previous = _mode;
    _mode = mode;
    _requestedMode = mode;
    _notify();
    if (persist) {
      await _persistMode(mode);
    }
    // 持久化期间控制器可能已被释放：释放后不再启动/重配任何本地进程。
    if (_disposed || _webShutdownRequested) return;
    switch (mode) {
      case AgentMode.off:
        if (previous == AgentMode.off) {
          _notify();
          return;
        }
        await _leaveEmbedded();
        try {
          await host.stop();
        } catch (error) {
          _actionError = '停止本地服务失败：${_friendly(error)}';
        }
        _notify();
      case AgentMode.external:
        if (previous == AgentMode.embedded) {
          await _leaveEmbedded();
        }
        if (_disposed) return;
        final alreadyRunning =
            previous == AgentMode.external &&
            host.mcpRunning &&
            host.debugWsRunning;
        if (!alreadyRunning) {
          await _startHost(busyAlreadySet: true);
        } else {
          _notify();
        }
      case AgentMode.embedded:
        _embeddedError = null;
        _runtimeInstallProgress = null;
        // 进入/重新进入内嵌模式：重置自动重启计数并取消旧的等待。
        _resetEmbeddedAutoRestart();
        if (previous == AgentMode.embedded &&
            embeddedAgentHost.state == AgentHostState.ready) {
          // 已就绪时重复进入内嵌：保持幂等，不再重跑安装/启动流程。
          _notify();
          return;
        }
        await _startEmbedded(coldStart: true);
    }
  }

  Future<void> _startHost({bool busyAlreadySet = false}) async {
    if (_disposed || _webShutdownRequested) return;
    if (!busyAlreadySet) _busy = true;
    try {
      await host.start();
    } catch (error) {
      // 宿主自身通常把错误记录到 mcpError/debugWsError；这里兜底意外抛出。
      _actionError = '启动本地服务失败：${_friendly(error)}';
    } finally {
      if (!busyAlreadySet) _busy = false;
    }
    _notify();
  }

  // -------------------------------------------------------------------------
  // 内嵌 Agent
  // -------------------------------------------------------------------------

  void _onEmbeddedHostEvent(AgentHostEvent event) {
    if (_disposed ||
        _webShutdownRequested ||
        _mode != AgentMode.embedded ||
        _embeddedStartCancelled) {
      return;
    }
    final state = embeddedAgentHost.state;
    if (event is AgentHostStarted) {
      // 事件经广播异步派发；过期的 ready 不得恢复已退出的地址。
      if (state != AgentHostState.ready) return;
      if (_embeddedError == _embeddedHostExitedMessage) {
        _embeddedError = null;
      }
      _notify();
    } else if (event is AgentHostExited) {
      // 只接受当前宿主的停止状态：旧一代迟到的退出不得覆盖新启动/ready。
      if (state != AgentHostState.stopped) return;
      _embeddedLastExit = EmbeddedHostExitInfo(
        exitCode: event.exitCode,
        signal: event.signal,
        unexpected: !event.expected,
        at: event.at,
      );
      if (!event.expected) {
        // 不读取退出事件中的 stderr、地址等详情，也不覆盖更具体的启动错误。
        _embeddedError ??= _embeddedHostExitedMessage;
        // 非预期退出且未达上限：按退避安排自动重启。
        _scheduleEmbeddedAutoRestart();
      } else {
        // 预期停止（切模式/更新/关闭）：不触发自动重启。
        _cancelEmbeddedAutoRestart(clearAttempts: true);
      }
      // 正常停止也需卸载页面，但不能误报为异常；URI 始终由现有 getter 判定。
      _notify();
    }
  }

  /// 取消等待中的自动重启；[clearAttempts] 为 true 时同时清空窗口计数。
  void _cancelEmbeddedAutoRestart({bool clearAttempts = false}) {
    _embeddedRestartTimer?.cancel();
    _embeddedRestartTimer = null;
    _embeddedNextRetryAt = null;
    _embeddedAutoRestartExhausted = false;
    if (clearAttempts) {
      _embeddedRestartAttempts = 0;
      _embeddedRestartScheduledAt.clear();
    }
  }

  /// 用户手动重试 / 成功启动后重置自动重启计数与等待。
  void _resetEmbeddedAutoRestart() => _cancelEmbeddedAutoRestart(clearAttempts: true);

  /// 内嵌宿主意外退出后按退避安排自动重启。
  ///
  /// 策略：一个 [embeddedRestartWindow]（默认 10 分钟）内最多
  /// [embeddedRestartMaxAttempts]（默认 2 次）自动重启，每次等待
  /// [embeddedRestartDelay]（默认 8 秒）；达上限后停止并保留错误等待手动重试。
  void _scheduleEmbeddedAutoRestart() {
    _embeddedRestartTimer?.cancel();
    _embeddedRestartTimer = null;
    _embeddedNextRetryAt = null;
    if (_disposed ||
        _webShutdownRequested ||
        _embeddedStartCancelled ||
        _mode != AgentMode.embedded) {
      return;
    }
    final now = DateTime.now();
    _embeddedRestartScheduledAt.removeWhere(
      (scheduledAt) => now.difference(scheduledAt) > embeddedRestartWindow,
    );
    if (_embeddedRestartScheduledAt.length >= embeddedRestartMaxAttempts) {
      // 达上限：停止自动重启，保留错误提示等待手动「重试启动」。
      _embeddedRestartAttempts = _embeddedRestartScheduledAt.length;
      _embeddedAutoRestartExhausted = true;
      return;
    }
    _embeddedRestartScheduledAt.add(now);
    _embeddedRestartAttempts = _embeddedRestartScheduledAt.length;
    _embeddedAutoRestartExhausted = false;
    _embeddedNextRetryAt = now.add(embeddedRestartDelay);
    _embeddedRestartTimer = Timer(embeddedRestartDelay, () {
      _embeddedRestartTimer = null;
      _embeddedNextRetryAt = null;
      unawaited(_runEmbeddedAutoRestart());
    });
  }

  /// 执行一次自动重启（与手动重试共用模式串行队列与启动流程）。
  ///
  /// 自动重启成功启动后保留窗口内计数（否则 10 分钟上限形同虚设），
  /// 计数仅在用户手动重试、重新进入内嵌模式、预期停止或窗口过期时清零。
  Future<void> _runEmbeddedAutoRestart() async {
    if (_disposed ||
        _webShutdownRequested ||
        _embeddedStartCancelled ||
        _mode != AgentMode.embedded) {
      return;
    }
    if (_busy || _installingRuntime) return;
    await _enqueueMode(() async {
      if (_disposed ||
          _webShutdownRequested ||
          _embeddedStartCancelled ||
          _mode != AgentMode.embedded) {
        return;
      }
      if (_busy || _installingRuntime) return;
      _busy = true;
      _embeddedError = null;
      _notify();
      try {
        final restart = embeddedAgentHost.state == AgentHostState.ready;
        await _startEmbedded(restartIfReady: restart);
      } finally {
        _busy = false;
        _notify();
      }
    });
  }

  /// 获取（必要时惰性创建）内嵌会话控制器。
  ///
  /// 使用稳定身份代理 [embeddedAgentHost] 与注入的模型配置/凭证存储；
  /// 创建后由本控制器在离开内嵌模式或 [dispose] 时释放。
  AgentChatController ensureChatController() {
    final existing = _chatController;
    if (existing != null) return existing;
    final created = _buildChatController();
    _chatController = created;
    return created;
  }

  AgentChatController _buildChatController() {
    final factory = chatControllerFactory;
    if (factory != null) return factory(this);
    final sessionStore = _agentSessionStore;
    final configStore = _agentHostConfigStore;
    final credentialsStore = _modelCredentialsStore;
    if (sessionStore == null ||
        configStore == null ||
        credentialsStore == null) {
      throw StateError('缺少内嵌 Agent 会话或配置存储');
    }
    return AgentChatController(
      host: embeddedAgentHost,
      store: sessionStore,
      gateway: AgentSettingsGatewayImpl(
        configStore: configStore,
        credentialsStore: credentialsStore,
      ),
      onModelConfigSaved: _handleModelConfigSaved,
    );
  }

  void _disposeChatController() {
    final chat = _chatController;
    _chatController = null;
    if (chat == null) return;
    try {
      chat.dispose();
    } catch (error) {
      debugPrint('释放内嵌会话控制器失败：$error');
    }
  }

  /// 离开内嵌模式：释放会话控制器、清理进度/错误并停止内嵌宿主（不终态）。
  Future<void> _leaveEmbedded() async {
    _runtimeUpdateOnLeaveEmbedded(this);
    _disposeChatController();
    _runtimeInstallProgress = null;
    _installingRuntime = false;
    _embeddedError = null;
    // 预期离开内嵌模式：取消自动重启并清空计数（保留上次退出信息）。
    _resetEmbeddedAutoRestart();
    _installNeedsConfirmation = false;
    try {
      await embeddedAgentHost.stop();
    } catch (error) {
      debugPrint('停止内嵌 Agent 失败：$error');
    }
  }

  /// 模型配置/API Key 保存后的回调：重新读取配置并重启内嵌宿主。
  ///
  /// 失败时抛出 [AgentHostException]，由 7G 控制器写入错误提示。
  Future<void> _handleModelConfigSaved() async {
    if (_mode != AgentMode.embedded) return;
    await _enqueueMode(() async {
      if (_disposed || _mode != AgentMode.embedded) return;
      _busy = true;
      _embeddedError = null;
      // 保存模型配置后的重启由用户发起：重置自动重启计数。
      _resetEmbeddedAutoRestart();
      _notify();
      try {
        // 聊天控制器已持有切换锁（tryLockForHostSwap / 保存配置时加锁）。
        await _startEmbedded(restartIfReady: true, chatLockHeld: true);
        final error = _embeddedError;
        if (error != null) {
          throw AgentHostException(AgentHostErrorCode.unknown, error);
        }
      } finally {
        _busy = false;
        _notify();
      }
    });
  }

  /// 内嵌 Agent 启动入口：需要重启现有宿主时先确认对话空闲并持有切换锁，
  /// 避免打断回合/审批/提问/会话切换，也避免与聊天发送产生竞态。
  ///
  /// [chatLockHeld] 表示调用方已持有切换锁（例如保存模型配置、轮换令牌、
  /// 重配对流程），本方法不重复加锁也不释放。
  /// [coldStart] 仅用于首次进入内嵌（或配对后首次启动），允许在明确的当前
  /// 版本故障时回退到上一版本；重试与按新配置重启不得降级。
  Future<void> _startEmbedded({
    bool restartIfReady = false,
    bool chatLockHeld = false,
    bool coldStart = false,
  }) async {
    final chat = _chatController;
    var acquired = false;
    if (chat != null && !chatLockHeld) {
      // 无论重启还是从 stopped 重新启动：只要聊天控制器存在就先确认空闲并持锁，
      // 既避免打断回合/审批/提问/会话切换，也保证能接管上次失败残留的切换锁。
      if (!chat.tryLockForHostSwap()) {
        _embeddedError = '当前对话尚未空闲（回合、审批、提问或会话切换进行中），请空闲后再重试启动';
        _notify();
        return;
      }
      acquired = true;
    }
    try {
      await _startEmbeddedCore(
        restartIfReady: restartIfReady,
        coldStart: coldStart,
      );
    } finally {
      if (acquired && !_disposed) chat!.unlockRuntimeSwap();
    }
  }

  /// 安装/启动中途是否已被切到其它模式（如 off/external）：若是则放弃继续
  /// 启动宿主，由随后的模式切换统一关停，避免覆盖关停或重复启宿主。
  bool get _embeddedStartCancelled =>
      _disposed ||
      _webShutdownRequested ||
      (_requestedMode != null && _requestedMode != AgentMode.embedded);

  /// 内嵌 Agent 启动流程：本地服务 → 运行时定位/安装 → 读取配置/凭证 →
  /// 构建启动参数 → 启动（或按新配置重启）宿主。
  Future<void> _startEmbeddedCore({
    required bool restartIfReady,
    required bool coldStart,
  }) async {
    if (_embeddedStartCancelled) return;
    _embeddedError = null;
    if (_mobileBackend != null) {
      await _runtimeMobileStartGate(this);
      if (_disposed) return;
      if (_embeddedError != null) {
        _notify();
        return;
      }
    }
    _notify();

    // 1. 本地服务（MCP/调试 WS）须运行，内嵌 Agent 通过 MCP 调用工具。
    if (!await _ensureHostMcpRunning()) return;

    if (_embeddedStartCancelled) return;

    // 2. 定位运行时；未安装时自动下载安装后重试定位。
    final runtime = await _ensureEmbeddedRuntimeReady();
    if (runtime == null) return;

    if (_embeddedStartCancelled) return;

    // 3. 读取模型配置与 API Key，构建启动参数。
    final layout = _layout;
    final configStore = _agentHostConfigStore;
    final credentialsStore = _modelCredentialsStore;
    if (layout == null || configStore == null || credentialsStore == null) {
      _embeddedError = '缺少内嵌 Agent 配置存储';
      _notify();
      return;
    }
    AgentHostConfig hostConfig;
    try {
      hostConfig = await configStore.read();
    } on AgentHostException catch (error) {
      _embeddedError = '读取内嵌 Agent 模型配置失败：${_redact(_friendly(error))}';
      _notify();
      return;
    } catch (error) {
      _embeddedError = '读取内嵌 Agent 模型配置失败：${_redact(_friendly(error))}';
      _notify();
      return;
    }
    String? apiKey;
    try {
      apiKey = (await credentialsStore.read(
        hostConfig.activeCredentialStorageRef,
      ))?.value;
    } on AgentHostException catch (error) {
      _embeddedError = '读取模型 API Key 失败：${_redact(_friendly(error))}';
      _notify();
      return;
    } catch (error) {
      _embeddedError = '读取模型 API Key 失败：${_redact(_friendly(error))}';
      _notify();
      return;
    }

    // 手机伴侣与 Android 内嵌运行时仅接收白名单环境变量：非默认凭据引用且
    // 已存 Key 时明确提示，避免悄悄丢失或与其他凭据串用。
    final credentialError = _restrictedCredentialError(hostConfig, apiKey);
    if (credentialError != null) {
      _embeddedError = credentialError;
      _notify();
      return;
    }

    final ResolvedAgentLaunchConfig launchConfig;
    try {
      launchConfig = buildResolvedAgentLaunchConfig(
        runtime: runtime,
        model: hostConfig.model,
        apiKey: apiKey,
        dshHome: layout.dshHomeDirectory,
        workingDirectory: layout.workspaceDirectory,
        patchesDirectory: layout.patchesDirectory,
        mcpEndpoint: 'http://127.0.0.1:${host.mcpPort}${host.mcpConfig.path}',
        mcpToken: credentials.current.mcpToken,
      );
    } on AgentHostException catch (error) {
      _embeddedError = '构建内嵌 Agent 启动参数失败：${_redact(_friendly(error))}';
      _notify();
      return;
    } catch (error) {
      _embeddedError = '构建内嵌 Agent 启动参数失败：${_redact(_friendly(error))}';
      _notify();
      return;
    }

    if (_embeddedStartCancelled) return;

    // 4. 启动（或按新配置重启）内嵌宿主。
    final launchedRuntime = runtime;
    var activeRuntime = launchedRuntime;
    final chat = _chatController;
    try {
      if (restartIfReady) {
        await embeddedAgentHost.restartWithConfig(launchConfig);
      } else {
        if (embeddedAgentHost.state == AgentHostState.ready) {
          _embeddedError = null;
          // 启动成功：取消等待中的自动重启（窗口计数由手动入口或过期清零）。
          _cancelEmbeddedAutoRestart();
          if (_updateBackend != null) {
            _runtimeStateUnconfirmed = false;
            _currentRuntimeVersion = launchedRuntime.version;
            unawaited(_runtimeUpdateOnHostReady(this, launchedRuntime));
          }
          _notify();
          return;
        }
        await embeddedAgentHost.start(launchConfig);
      }
      if (_embeddedStartCancelled) return;
      _embeddedError = null;
      _runtimeStateUnconfirmed = false;
    } on RuntimeStateUnconfirmedException catch (error) {
      // 切换结果无法确认：不降级、不抑制、不反切，也不声称已恢复；
      // 会话禁发（避免旧界面把消息发往未打开会话的新宿主），允许重试/重新连接。
      final text =
          '无法确认内嵌 Agent 运行时状态，请重新连接后重试：${_redactBackendError(this, error)}';
      _runtimeStateUnconfirmed = true;
      _currentRuntimeVersion = null;
      _runtimeUpdateMessage = text;
      _embeddedError = text;
      chat?.notifyHostSwapInterrupted();
      _notify();
      return;
    } on AgentHostException catch (error) {
      if (!coldStart || restartIfReady) {
        // 按新配置重启/重试失败：只提示错误并禁止旧会话发送，不降级、不抑制版本。
        _embeddedError = _launchErrorText(error);
        chat?.notifyHostSwapInterrupted();
      } else {
        final fallback = await _runtimeFallbackAfterStartFailure(
          this,
          runtime: launchedRuntime,
          error: error,
        );
        if (fallback != null) {
          activeRuntime = fallback.runtime;
        } else {
          // 回退过程可能已写入更具体的错误（如无法确认），避免覆盖。
          _embeddedError ??= _launchErrorText(error);
          chat?.notifyHostSwapInterrupted();
        }
      }
    } catch (error) {
      _embeddedError = '启动内嵌 Agent 失败：${_redact(_friendly(error))}';
      chat?.notifyHostSwapInterrupted();
    }
    if (_disposed) return;
    if (_embeddedError == null &&
        chat != null &&
        (restartIfReady || chat.sessionUnbound)) {
      // 重启/恢复启动成功：在新宿主重新打开原会话，保持本地历史可见并去重，
      // 避免旧界面把消息发往没有打开会话的新宿主。
      await chat.rebindAfterHostSwap();
      if (_disposed) return;
    }
    if (_embeddedError == null) {
      // 启动成功：取消等待中的自动重启（自动重启成功后保留窗口计数）。
      _cancelEmbeddedAutoRestart();
      if (_updateBackend != null) {
        _runtimeStateUnconfirmed = false;
        _currentRuntimeVersion = activeRuntime.version;
        unawaited(_runtimeUpdateOnHostReady(this, activeRuntime));
      }
    }
    _notify();
  }

  /// 确保本地 MCP 服务运行（内嵌 Agent 通过 MCP 调用工具）。
  ///
  /// 失败时写入 [embeddedError] 并通知，返回 false。
  Future<bool> _ensureHostMcpRunning() async {
    if (_embeddedStartCancelled) return false;
    if (host.mcpRunning) return true;
    try {
      await host.start();
    } catch (error) {
      _embeddedError = '启动本地服务失败：${_redact(_friendly(error))}';
      _notify();
      return false;
    }
    if (!host.mcpRunning) {
      final detail = host.mcpError;
      _embeddedError = detail == null
          ? '启动本地 MCP 服务失败'
          : '启动本地 MCP 服务失败：${_redact(_friendly(detail))}';
      _notify();
      return false;
    }
    return true;
  }

  /// 只读读取内嵌 Agent 运行时的安装条件：不下载、不安装、不启动宿主。
  Future<AgentInstallCondition> _readInstallCondition() async {
    final manifest = runtimeManifest;
    final locator = runtimeLocator;
    final mobileBackend = _mobileBackend;
    final embeddedAndroid = _embeddedAndroidBackend;
    if (locator == null ||
        (manifest == null &&
            mobileBackend == null &&
            embeddedAndroid == null)) {
      return const AgentInstallCondition(
        status: AgentInstallStatus.unavailable,
        reason: '缺少内嵌 Agent 运行时清单',
      );
    }
    if (embeddedAndroid != null) {
      final installedVersion = _currentRuntimeVersion;
      if (installedVersion != null) {
        return AgentInstallCondition(
          status: AgentInstallStatus.installed,
          installedVersion: installedVersion,
          targetVersion: installedVersion,
          targetPlatform: 'android',
          targetArch: 'js',
        );
      }
      // Android 内嵌后端没有独立的只读安装查询（locate 等价 ensureInstalled，
      // 会触发首装）；条件读取不做探测，按「可安装」等待用户确认。
      return const AgentInstallCondition(
        status: AgentInstallStatus.installable,
        targetPlatform: 'android',
        targetArch: 'js',
      );
    }
    // 能力门禁前置：平台能力不可用时直接判「不支持」，不进入 locate/已安装
    // 判定（macOS/Linux/iOS 即使本机已装运行时或 LEGADO_DSH_PATH 命中，也不
    // 报已安装、不启动）。
    if (!_capabilities.embeddedAgentRuntime.isAvailable) {
      return AgentInstallCondition(
        status: AgentInstallStatus.unsupportedPlatform,
        reason: _platformUnsupportedRuntimeMessage,
      );
    }
    ResolvedRuntime? runtime;
    try {
      runtime = await locator.locate();
    } on AgentHostException catch (error) {
      return AgentInstallCondition(
        status: AgentInstallStatus.unavailable,
        reason: _runtimeErrorText(error),
      );
    } catch (error) {
      return AgentInstallCondition(
        status: AgentInstallStatus.unavailable,
        reason: '定位内嵌 Agent 运行时失败：${_redact(_friendly(error))}',
      );
    }
    if (runtime != null) {
      return AgentInstallCondition(
        status: AgentInstallStatus.installed,
        installedVersion: runtime.version,
        targetVersion: runtime.version,
        targetPlatform: runtime.platform,
        targetArch: runtime.arch,
      );
    }
    if (mobileBackend != null) {
      return const AgentInstallCondition(
        status: AgentInstallStatus.unavailable,
        reason: '手机伴侣上未找到可用的内嵌 Agent 运行时，请先在伴侣端安装',
      );
    }
    final desktopManifest = manifest!;
    if (!_manifestSupportedOnCurrentPlatform(desktopManifest)) {
      return AgentInstallCondition(
        status: AgentInstallStatus.unsupportedPlatform,
        reason: _unsupportedRuntimeMessage(desktopManifest),
      );
    }
    if (runtimeInstaller == null) {
      return const AgentInstallCondition(
        status: AgentInstallStatus.unavailable,
        reason: '缺少内嵌 Agent 运行时安装器',
      );
    }
    return _installableCondition(desktopManifest);
  }

  /// 桌面运行时清单对应的「可安装」条件快照。
  AgentInstallCondition _installableCondition(AgentRuntimeManifest manifest) =>
      AgentInstallCondition(
        status: AgentInstallStatus.installable,
        targetVersion: manifest.runtimeVersion,
        targetPlatform: manifest.platform,
        targetArch: manifest.arch,
        downloadBytes: manifest.artifact.sizeBytes,
      );

  /// 定位内嵌 Agent 运行时；未安装时自动下载安装后重试定位。
  ///
  /// 失败时写入 [embeddedError] 并通知；被取消时直接返回，两者均返回 null。
  Future<ResolvedRuntime?> _ensureEmbeddedRuntimeReady() async {
    if (_embeddedStartCancelled) return null;

    final manifest = runtimeManifest;
    final locator = runtimeLocator;
    final mobileBackend = _mobileBackend;
    final embeddedAndroid = _embeddedAndroidBackend;
    if (locator == null ||
        (manifest == null &&
            mobileBackend == null &&
            embeddedAndroid == null)) {
      _embeddedError = '缺少内嵌 Agent 运行时清单';
      _notify();
      return null;
    }
    ResolvedRuntime? runtime;
    if (embeddedAndroid != null) {
      // Android 单 APK 内嵌：直接以 ensureInstalled(...进度) 启动/首装，
      // 不经 locate()（后端 locate 等价于无进度 ensureInstalled）。
      runtime = await _ensureEmbeddedAndroidRuntime(embeddedAndroid);
      if (_disposed) return null;
      if (_embeddedStartCancelled) return null;
      if (runtime == null) {
        _notify();
        return null;
      }
    } else if (!_capabilities.embeddedAgentRuntime.isAvailable) {
      // 能力门禁前置：不可用平台不调用 locate、不进入已安装/首装流程。
      final unsupportedReason = _platformUnsupportedRuntimeMessage;
      _embeddedError = unsupportedReason;
      _installNeedsConfirmation = false;
      _installCondition = AgentInstallCondition(
        status: AgentInstallStatus.unsupportedPlatform,
        reason: unsupportedReason,
      );
      _notify();
      return null;
    } else {
      try {
        runtime = await locator.locate();
      } on AgentHostException catch (error) {
        _embeddedError = _runtimeErrorText(error);
        _installNeedsConfirmation = false;
        _installCondition = AgentInstallCondition(
          status: AgentInstallStatus.unavailable,
          reason: _embeddedError,
        );
        _notify();
        return null;
      } catch (error) {
        _embeddedError = '定位内嵌 Agent 运行时失败：${_redact(_friendly(error))}';
        _installNeedsConfirmation = false;
        _installCondition = AgentInstallCondition(
          status: AgentInstallStatus.unavailable,
          reason: _embeddedError,
        );
        _notify();
        return null;
      }
      if (runtime == null && mobileBackend != null) {
        _embeddedError = '手机伴侣上未找到可用的内嵌 Agent 运行时，请先在伴侣端安装';
        _installNeedsConfirmation = false;
        _installCondition = AgentInstallCondition(
          status: AgentInstallStatus.unavailable,
          reason: _embeddedError,
        );
        _notify();
        return null;
      }
    }
    if (runtime == null) {
      final desktopManifest = manifest!;
      if (!_manifestSupportedOnCurrentPlatform(desktopManifest)) {
        final unsupportedReason = _unsupportedRuntimeMessage(desktopManifest);
        _embeddedError = unsupportedReason;
        _installNeedsConfirmation = false;
        _installCondition = AgentInstallCondition(
          status: AgentInstallStatus.unsupportedPlatform,
          reason: unsupportedReason,
        );
        _notify();
        return null;
      }
      final installer = runtimeInstaller;
      if (installer == null) {
        _embeddedError = '缺少内嵌 Agent 运行时安装器';
        _installNeedsConfirmation = false;
        _installCondition = const AgentInstallCondition(
          status: AgentInstallStatus.unavailable,
          reason: '缺少内嵌 Agent 运行时安装器',
        );
        _notify();
        return null;
      }
      if (!_installAuthorized) {
        // 切换模式/重试只读不下载：首装必须由 confirmEmbeddedInstall 发起。
        _installNeedsConfirmation = true;
        _installCondition = _installableCondition(desktopManifest);
        _embeddedError = '尚未安装内嵌 Agent 运行时，请确认下载并安装';
        _notify();
        return null;
      }
      _installNeedsConfirmation = false;
      if (_installingRuntime) return null;
      _installingRuntime = true;
      _runtimeInstallProgress = const AgentRuntimeInstallProgress(
        phase: AgentRuntimeInstallPhase.downloading,
        message: '准备下载内嵌 Agent 运行时…',
      );
      _notify();
      try {
        await installer.install(
          desktopManifest,
          onProgress: (progress) {
            if (_disposed) return;
            _runtimeInstallProgress = progress;
            _notify();
          },
        );
      } on AgentHostException catch (error) {
        _runtimeInstallProgress = null;
        _embeddedError = _runtimeErrorText(error);
        _installNeedsConfirmation = true;
        _installCondition = _installableCondition(desktopManifest);
        _notify();
        return null;
      } catch (error) {
        _runtimeInstallProgress = null;
        _embeddedError = '安装内嵌 Agent 运行时失败：${_redact(_friendly(error))}';
        _installNeedsConfirmation = true;
        _installCondition = _installableCondition(desktopManifest);
        _notify();
        return null;
      } finally {
        _installingRuntime = false;
      }
      _runtimeInstallProgress = null;
      _notify();
      try {
        runtime = await locator.locate();
      } on AgentHostException catch (error) {
        _embeddedError = _runtimeErrorText(error);
        _installNeedsConfirmation = true;
        _installCondition = _installableCondition(desktopManifest);
        _notify();
        return null;
      } catch (error) {
        _embeddedError = '定位内嵌 Agent 运行时失败：${_redact(_friendly(error))}';
        _installNeedsConfirmation = true;
        _installCondition = _installableCondition(desktopManifest);
        _notify();
        return null;
      }
      if (runtime == null) {
        _embeddedError = '安装后仍无法定位内嵌 Agent 运行时';
        _installNeedsConfirmation = true;
        _installCondition = _installableCondition(desktopManifest);
        _notify();
        return null;
      }
    }
    if (_embeddedStartCancelled) return null;
    final ready = runtime;
    _installCondition = AgentInstallCondition(
      status: AgentInstallStatus.installed,
      installedVersion: ready.version,
      targetVersion: ready.version,
      targetPlatform: ready.platform,
      targetArch: ready.arch,
    );
    _installNeedsConfirmation = false;
    return ready;
  }

  /// 受限制运行时（旧手机伴侣 / Android 单 APK 内嵌）只支持默认
  /// DEEPSEEK_API_KEY：自定义凭据引用且已存 Key 时返回中文提示（不含键/值）。
  String? _restrictedCredentialError(
    AgentHostConfig hostConfig,
    String? apiKey,
  ) {
    final mobile = _mobileBackend != null;
    final android = _embeddedAndroidBackend != null;
    if (!mobile && !android) return null;
    if (hostConfig.model.credentialRef ==
        AgentModelConfig.defaultCredentialRef) {
      return null;
    }
    if (apiKey == null || apiKey.trim().isEmpty) return null;
    return mobile
        ? '当前手机伴侣只支持默认 DEEPSEEK_API_KEY，请改用默认凭据后再启动内嵌 Agent'
        : '当前安卓内嵌运行时只支持默认 DEEPSEEK_API_KEY，请改用默认凭据后再启动内嵌 Agent';
  }

  /// 通过 [EmbeddedAndroidRuntime.ensureInstalled] 安装/定位 Android 内嵌运行时。
  ///
  /// 失败写入 [embeddedError] 并返回 null，重置安装状态以允许 [retryEmbedded] 重试。
  Future<ResolvedRuntime?> _ensureEmbeddedAndroidRuntime(
    EmbeddedAndroidRuntime backend,
  ) async {
    if (_installingRuntime) return null;
    _installingRuntime = true;
    _runtimeInstallProgress = const AgentRuntimeInstallProgress(
      phase: AgentRuntimeInstallPhase.downloading,
      message: '正在准备安装内嵌 Agent 运行时…',
    );
    _notify();
    try {
      return await backend.ensureInstalled(
        onProgress: (progress) {
          if (_disposed) return;
          _runtimeInstallProgress = progress;
          _notify();
        },
      );
    } on AgentHostException catch (error) {
      _embeddedError = _runtimeErrorText(error);
      return null;
    } catch (error) {
      _embeddedError = '安装内嵌 Agent 运行时失败：${_redact(_friendly(error))}';
      return null;
    } finally {
      _installingRuntime = false;
      _runtimeInstallProgress = null;
    }
  }

  /// 当前平台是否与运行时清单（平台/架构）匹配。
  ///
  /// 平台判定读能力矩阵 `embeddedAgentRuntime`（见
  /// `lib/core/platform/platform_capabilities.dart` 与设计文档 §3.2 / §4.1）：
  /// 能力不可用时直接判否——调用方已在能力门禁前置拦下，macOS/Linux/iOS 等
  /// 不可用平台不会走到清单匹配；Android 内嵌后端不走本方法，由
  /// `_embeddedAndroidBackend` 分支单独处理。
  ///
  /// 能力可用时再比对清单的 `platform` 取值（windows→`win`、macos→`mac`、
  /// linux→`linux`），其余平台判否；架构只支持 `x64`。注意：当前能力矩阵只对
  /// android/windows 判可用，而 android 不走本方法，因此 `macos`/`linux` 两个
  /// 分支在现有矩阵下不可达，保留它们仅为能力矩阵将来放开 macOS/Linux 时
  /// 无需再改此处。
  bool _manifestSupportedOnCurrentPlatform(AgentRuntimeManifest manifest) {
    if (manifest.arch != 'x64') return false;
    if (!_capabilities.embeddedAgentRuntime.isAvailable) return false;
    return switch (_platformId) {
      PlatformId.windows => manifest.platform == 'win',
      PlatformId.macos => manifest.platform == 'mac',
      PlatformId.linux => manifest.platform == 'linux',
      _ => false,
    };
  }

  /// 平台展示名（仅用于「支持平台」文案；能力判定不在此处）。
  static String _platformDisplayName(PlatformId platform) => switch (platform) {
    PlatformId.android => 'Android',
    PlatformId.ios => 'iOS',
    PlatformId.windows => 'Windows x64',
    PlatformId.macos => 'macOS',
    PlatformId.linux => 'Linux',
    PlatformId.ohos => 'HarmonyOS',
    PlatformId.unknown => '未知平台',
  };

  /// 由能力矩阵推导的「支持内嵌运行时」的平台展示名列表。
  ///
  /// 不在文案里硬编码平台名：能力矩阵变化时列表与文案自动同步。
  static List<String> get _supportedEmbeddedRuntimePlatformLabels => PlatformId
      .values
      .where(
        (platform) =>
            PlatformCapabilities.forPlatform(platform)
                .embeddedAgentRuntime
                .isAvailable,
      )
      .map(_platformDisplayName)
      .toList(growable: false);

  /// 平台不支持内嵌运行时时的用户文案（与清单无关，供能力门禁前置使用）。
  String get _platformUnsupportedRuntimeMessage {
    final labels = _supportedEmbeddedRuntimePlatformLabels;
    if (labels.isEmpty) return '当前平台暂无内嵌 Agent 运行时';
    if (labels.length == 1) {
      return '当前平台暂无内嵌 Agent 运行时（支持 ${labels.single}）';
    }
    final head = labels.sublist(0, labels.length - 1).join('、');
    return '当前平台暂无内嵌 Agent 运行时（支持 $head 与 ${labels.last}）';
  }

  /// 内嵌运行时在「平台不支持」或「清单与当前平台不匹配」时的用户文案。
  ///
  /// 由能力矩阵驱动：`_capabilities.embeddedAgentRuntime.isAvailable` 为 false
  /// 时给出平台不支持的文案（支持平台列表由
  /// [_supportedEmbeddedRuntimePlatformLabels] 按能力矩阵生成，不硬编码平台名，
  /// 见 `platform_capabilities.dart` 与设计文档 §4.1）；能力可用但清单平台/架构
  /// 不匹配时只说明清单不匹配，不误报成平台不支持。
  String _unsupportedRuntimeMessage(AgentRuntimeManifest manifest) {
    if (_capabilities.embeddedAgentRuntime.isAvailable) {
      return '内嵌 Agent 运行时清单与当前平台不匹配'
          '（平台：${manifest.platform}，架构：${manifest.arch}）';
    }
    return _platformUnsupportedRuntimeMessage;
  }

  /// 运行时相关错误码 → 中文文案（已脱敏）。
  String _runtimeErrorText(AgentHostException error) {
    final message = _redact(error.message.trim());
    switch (error.code) {
      case AgentHostErrorCode.runtimeEnvironmentPathInvalid:
        return '内嵌 Agent 运行时环境变量 LEGADO_DSH_PATH 无效：$message';
      case AgentHostErrorCode.runtimeDownloadFailed:
        return '下载内嵌 Agent 运行时失败：$message';
      case AgentHostErrorCode.runtimeVerificationFailed:
        return '校验内嵌 Agent 运行时失败：$message';
      case AgentHostErrorCode.runtimeInstallFailed:
        return '安装内嵌 Agent 运行时失败：$message';
      case AgentHostErrorCode.invalidConfig:
        return '内嵌 Agent 运行时清单无效：$message';
      default:
        return '内嵌 Agent 运行时不可用：$message';
    }
  }

  /// 宿主启动相关错误码 → 中文文案（已脱敏）。
  String _launchErrorText(AgentHostException error) {
    final message = _redact(error.message.trim());
    switch (error.code) {
      case AgentHostErrorCode.hostClosed:
        return '内嵌 Agent 宿主已关闭';
      case AgentHostErrorCode.invalidConfig:
        return '模型配置无效：$message';
      case AgentHostErrorCode.invalidArgument:
        return '内嵌 Agent 启动参数无效：$message';
      case AgentHostErrorCode.runtimeUnavailable:
        return '内嵌 Agent 运行时不可用：$message';
      default:
        return '启动内嵌 Agent 失败：$message';
    }
  }

  /// 对错误文案做令牌脱敏，避免把访问令牌写入 UI 或日志。
  String _redact(String text) => redactSecrets(text, <String>[
    credentials.current.mcpToken,
    credentials.current.wsToken,
  ]);

  // -------------------------------------------------------------------------
  // 草案
  // -------------------------------------------------------------------------

  /// 重新读取草案列表。
  ///
  /// 并发调用时只接受最新一次请求的结果，更早发起但晚到的结果直接丢弃。
  Future<void> refreshDrafts() async {
    final seq = ++_refreshSeq;
    try {
      final list = await draftService.list();
      if (seq != _refreshSeq) return;
      _drafts = List<SourceDraft>.unmodifiable(list);
    } on DraftStoreException catch (error) {
      if (seq != _refreshSeq) return;
      _actionError = '读取草案失败：${error.message}';
    } catch (error) {
      if (seq != _refreshSeq) return;
      _actionError = '读取草案失败：${_friendly(error)}';
    }
    _notify();
  }

  /// 调试并验证草案（unverified / failed / stale 草案可调用）。
  Future<void> verifyDraft(String id) async {
    if (_busy) return;
    _busy = true;
    _actionError = null;
    _lastSuccessMessage = null;
    _notify();
    try {
      final updated = await draftService.verifyDraft(id);
      _setSuccess(
        updated.status == DraftStatus.verified ? '调试验证通过' : '调试验证未通过，请查看失败原因',
      );
      await refreshDrafts();
    } on DraftNotFoundException {
      _actionError = '草案不存在或已被移除';
      await refreshDrafts();
    } catch (error) {
      _actionError = '调试验证失败：${_friendly(error)}';
      await refreshDrafts();
    } finally {
      _busy = false;
      _notify();
    }
  }

  /// 确认保存草案（仅本机 UI 可调用）。
  ///
  /// 成功后刷新草案、触发书架刷新并设置 [lastSuccessMessage]；
  /// 版本冲突 / 未验证 / 书源库变化等异常转为可读的 [actionError]，不抛出。
  Future<void> confirmDraft(SourceDraft draft) async {
    if (_busy) return;
    _busy = true;
    _actionError = null;
    _lastSuccessMessage = null;
    _notify();
    try {
      await draftService.confirm(draft.id, expectedRevision: draft.revision);
      // 删除草案的回退名取草案的 bookSourceUrl 字段；upsert 沿用草案名称。
      final deletedName = draft.name.isEmpty ? draft.bookSourceUrl : draft.name;
      _setSuccess(
        draft.operation == DraftOperation.delete
            ? '已删除书源 $deletedName'
            : '已保存书源 ${draft.name}',
      );
      await refreshDrafts();
      await _notifySourcesChanged();
    } on DraftStaleException {
      _actionError = '书源库已变化，已重新标记为需重新调试，请重新调试后再确认';
      await refreshDrafts();
      await _notifySourcesChanged();
    } on DraftRevisionConflictException catch (error) {
      _actionError =
          '草案版本已变化（期望 v${error.expectedRevision}，实际 v${error.actualRevision}），已刷新，请重新调试后再确认';
      await refreshDrafts();
    } on DraftNotVerifiedException {
      _actionError = '草案尚未通过验证，请先重新调试';
      await refreshDrafts();
    } on DraftNotFoundException {
      _actionError = '草案不存在或已被移除';
      await refreshDrafts();
    } catch (error) {
      _actionError = '确认保存失败：${_friendly(error)}';
      await refreshDrafts();
      // 仓库 commit 成功但 applied 落盘失败时，书架仍需刷新。
      await _notifySourcesChanged();
    } finally {
      _busy = false;
      _notify();
    }
  }

  /// 取消（丢弃）未应用的草案。
  Future<void> cancelDraft(String id) async {
    if (_busy) return;
    _busy = true;
    _actionError = null;
    _lastSuccessMessage = null;
    _notify();
    try {
      await draftService.cancel(id);
      _setSuccess('已取消草案');
      await refreshDrafts();
    } on DraftNotFoundException {
      await refreshDrafts();
    } catch (error) {
      _actionError = '取消草案失败：${_friendly(error)}';
      await refreshDrafts();
    } finally {
      _busy = false;
      _notify();
    }
  }

  /// 查询正式库中是否已存在同 URL 的书源（确认前覆盖提示用）。
  ///
  /// 不存在返回 null；读取失败不吞异常：写入可读的 [actionError] 并抛出，
  /// 由调用方中止确认流程（不弹覆盖/删除确认）。
  Future<BookSource?> findExistingSource(String bookSourceUrl) async {
    try {
      return await repository.getByUrl(bookSourceUrl);
    } catch (error) {
      final message = '读取书源库失败：${_friendly(error)}';
      _actionError = message;
      _notify();
      throw StateError(message);
    }
  }

  // -------------------------------------------------------------------------
  // 令牌轮换
  // -------------------------------------------------------------------------

  /// 只轮换 MCP Token：停止服务 → 写盘轮换 → 更新宿主配置 → 若已启用则重启。
  Future<void> rotateMcpToken() => _rotateToken(mcp: true);

  /// 只轮换调试 WS Token：停止服务 → 写盘轮换 → 更新宿主配置 → 若已启用则重启。
  Future<void> rotateWsToken() => _rotateToken(mcp: false);

  Future<void> _rotateToken({required bool mcp}) {
    // 与模式切换共用队列：忙时不再丢弃请求，也不会与启停流程交错。
    return _enqueueMode(() => _rotateTokenNow(mcp: mcp));
  }

  Future<void> _rotateTokenNow({required bool mcp}) async {
    if (_disposed) return;
    // 内嵌模式下轮换令牌会重启宿主：先确认对话空闲并持锁，避免打断回合。
    final chat = _mode == AgentMode.embedded ? _chatController : null;
    var chatLocked = false;
    if (chat != null) {
      if (!chat.tryLockForHostSwap()) {
        _actionError = '当前对话尚未空闲（回合、审批、提问或会话切换进行中），请空闲后再轮换令牌';
        _notify();
        return;
      }
      chatLocked = true;
    }
    _busy = true;
    _actionError = null;
    _lastSuccessMessage = null;
    final wasEnabled = _mode != AgentMode.off;
    _notify();
    try {
      await host.stop();
      final next = await credentials.rotate(mcp: mcp, ws: !mcp);
      final mcpConfig = host.mcpConfig;
      final wsConfig = host.debugWsConfig;
      host.updateConfigs(
        mcpConfig: McpServerConfig(
          host: mcpConfig.host,
          port: mcpConfig.port,
          path: mcpConfig.path,
          token: next.mcpToken,
          extraAllowedHosts: mcpConfig.extraAllowedHosts,
          maxBodyBytes: mcpConfig.maxBodyBytes,
        ),
        debugWsConfig: DebugWsConfig(
          host: wsConfig.host,
          port: wsConfig.port,
          accessToken: next.wsToken,
          tokenRequired: wsConfig.tokenRequired,
          authTimeout: wsConfig.authTimeout,
          heartbeatInterval: wsConfig.heartbeatInterval,
          extraAllowedHosts: wsConfig.extraAllowedHosts,
          maxMessageBytes: wsConfig.maxMessageBytes,
          maxConnections: wsConfig.maxConnections,
          searchConcurrency: wsConfig.searchConcurrency,
          searchSourceTimeout: wsConfig.searchSourceTimeout,
        ),
      );
      _setSuccess(mcp ? '已轮换 MCP Token' : '已轮换调试 WS Token');
    } catch (error) {
      _actionError = '轮换令牌失败：${_friendly(error)}';
    } finally {
      try {
        if (!_disposed &&
            !_webShutdownRequested &&
            wasEnabled &&
            _mode != AgentMode.off) {
          final delay = rotateRestartDelay;
          if (delay != null && delay > Duration.zero) {
            await Future<void>.delayed(delay);
          }
          if (!_disposed && !_webShutdownRequested) {
            try {
              await host.start();
            } catch (error) {
              _actionError ??= '重启本地服务失败：${_friendly(error)}';
            }
            // 内嵌 Agent 的 MCP 令牌已变化：按新令牌重启内嵌宿主使其继续可用。
            if (_mode == AgentMode.embedded && _actionError == null) {
              await _startEmbedded(restartIfReady: true, chatLockHeld: true);
            }
          }
        }
      } finally {
        _busy = false;
        if (chatLocked && !_disposed) chat!.unlockRuntimeSwap();
        _notify();
      }
    }
  }

  /// 清除一次性错误提示。
  void clearActionError() {
    if (_actionError == null) return;
    _actionError = null;
    _notify();
  }

  // -------------------------------------------------------------------------
  // 内部
  // -------------------------------------------------------------------------

  void _setSuccess(String message) {
    _lastSuccessMessage = message;
    _successSeq += 1;
  }

  Future<void> _persistMode(AgentMode mode) async {
    try {
      await storage.writeString(
        AgentModeSettings.v2Key,
        AgentModeSettings.encode(mode),
      );
      try {
        // v2 已生效后移除旧 v1 键（清理失败不影响 v2 优先读取）。
        await storage.remove(AgentModeSettings.legacyV1Key);
      } catch (_) {
        // 忽略旧键清理失败。
      }
      // writeString 失败时 FileReaderStorage 不抛异常、只置 isDegraded：
      // 在此如实提示，避免用户误以为模式已持久化（不改动存储层语义）。
      // 注意：public final 字段不能被类型提升，需先绑定局部变量再窄化类型。
      final currentStorage = storage;
      if (currentStorage is FileReaderStorage && currentStorage.isDegraded) {
        _actionError ??= '存储不可持久化：模式可能无法在重启后保留';
      }
    } catch (error) {
      _actionError = '保存开关状态失败：${_friendly(error)}';
    }
  }

  Future<void> _notifySourcesChanged() async {
    final callback = onSourcesChanged;
    if (callback == null) return;
    try {
      await callback();
    } catch (error) {
      debugPrint('刷新书架失败：$error');
    }
  }

  static String? _describeError(Object? error) {
    if (error == null) return null;
    return _friendly(error);
  }

  static String _friendly(Object error) {
    final text = error.toString().replaceFirst(
      RegExp(r'^\w*Exception:?\s*'),
      '',
    );
    return text.trim().isEmpty ? error.toString() : text;
  }

  void _notify() {
    if (_disposed) return;
    notifyListeners();
  }

  /// 合并运行时日志通知：首条日志到达后开启 ≥100ms 的定时器，期间多行日志
  /// 只在下一次到期时通知一次监听者。
  void _scheduleRuntimeLogNotify() {
    if (_disposed || _runtimeLogNotifyTimer != null) return;
    _runtimeLogNotifyTimer = Timer(runtimeLogNotifyInterval, () {
      _runtimeLogNotifyTimer = null;
      _notify();
    });
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    prepareForShutdown();
    _runtimeLogNotifyTimer?.cancel();
    _runtimeLogNotifyTimer = null;
    unawaited(_embeddedHostSubscription?.cancel());
    _embeddedHostSubscription = null;
    unawaited(_embeddedRuntimeLogSubscription?.cancel());
    _embeddedRuntimeLogSubscription = null;
    _runtimeUpdateOnDispose(this);
    _disposeChatController();
    if (_ownsEmbeddedHost) {
      unawaited(embeddedAgentHost.close());
    }
    super.dispose();
  }
}
