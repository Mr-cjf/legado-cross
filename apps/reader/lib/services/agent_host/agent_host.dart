import 'dart:async';

import 'agent_host_errors.dart';
import 'agent_host_models.dart';
import 'agent_model_config.dart';
import 'agent_session_store.dart';

export 'agent_host_errors.dart';
export 'agent_host_layout.dart';
export 'agent_host_models.dart';
export 'agent_model_config.dart';
export 'agent_session_store.dart';
export 'agent_runtime.dart';
export 'model_credentials_store.dart';

/// Agent Host 生命周期状态。
///
/// `stopped → starting → ready →(restarting → ready)*→ closing → closed`；
/// start 失败回到 [stopped] 可重试。
enum AgentHostState { stopped, starting, ready, restarting, closing, closed }

/// 外置 Agent Host 的冻结接口（实现由 7D 提供，7E/7F 依赖）。
///
/// 通用语义：
/// - 生命周期按 [AgentHostState] 迁移；closed 后除 [close] 外所有方法抛
///   [AgentHostException]（`hostClosed`）。
/// - [events] 为广播流：不缓冲、不重放，必须在 [start] 前订阅；[close] 后
///   以 done 结束。
/// - [capabilities] 在 ready 时为 [AgentCapabilities.sdkProfile]，否则
///   [AgentCapabilities.none]。
abstract interface class AgentHost {
  Stream<AgentHostEvent> get events;

  AgentCapabilities get capabilities;

  AgentHostState get state;

  /// 启动宿主（前置 stop；initialize 超时用
  /// [AgentHostTimeouts.initialize]，60s）。
  ///
  /// - 失败必须杀死子进程并复位 [AgentHostState.stopped]；
  /// - 成功发出 [AgentHostStarted] 并返回同一 [HostStartInfo]
  ///   （`serverInfo.version` 实测为 `'0.0.1'`，不是 runtime 版本）；
  /// - 已 starting/ready 时再次调用抛 [AgentHostException]
  ///   （`hostAlreadyStarted`）。
  Future<HostStartInfo> start(ResolvedAgentLaunchConfig config);

  /// 本地索引按 updatedAt 降序；不发送 RPC。
  Future<List<AgentSessionSummary>> listSessions();

  /// 生成新会话 id（冲突重生），写入索引（title `''`、`draftRefs: []`、
  /// `contextState: active`、`lastStatus: idle`、runtimeVersion、model），
  /// 置为当前会话；不发送 RPC。活动回合时抛 `hostBusy`。
  Future<SessionOpenResult> newSession();

  /// 打开已有会话。
  ///
  /// - 不存在抛 `sessionNotFound`；活动回合抛 `hostBusy`；
  /// - 本地日志含过 `turn.started` → 尝试 `session/resume`（30s 短超时）：
  ///   成功 → active、resumed=true；任何失败（含 -32603 not found）→ lost、
  ///   resumed=false、notice 为脱敏原因，**不抛**；
  /// - 从未产生回合 → active、resumed=false；
  /// - 持久化 contextState。
  Future<SessionOpenResult> openSession(String sessionId);

  /// 发送提示词。
  ///
  /// 前置：ready、当前会话且 contextState active、无活动回合、
  /// `text.trim()` 非空。追加本地 `user.message`；首个 prompt 设 title 为
  /// [sessionTitleFromPrompt]、lastStatus=running、updatedAt；发送
  /// `session/query {sessionId, contentBlocks:[{type:'text', text}]}`。
  /// future 在收到回包时完成（`{kind:'prompt',messageId}` /
  /// `{kind:'command',commandId}`），**不套 30s 超时**；回合结果经
  /// [SessionTurnEnded] 事件观察。query 以错误结束且无 turn/start → 清 busy
  /// 不补事件；已出现 turn/start 而宿主退出/停止/关闭 → 补发
  /// `SessionTurnEnded(kind: interrupted)`。
  Future<PromptReceipt> prompt(String sessionId, String text);

  /// 回应审批。requestId 必须是当前挂起审批的传输 id（否则
  /// `invalidArgument`）；回包 result 为 `{'outcome': answer.wireValue}`，
  /// JSON-RPC id 原样使用 requestId；同一 id 二次回应 `invalidArgument`。
  Future<void> respondApproval(RpcRequestId requestId, ApprovalDecision answer);

  /// 回应提问。requestId 必须是当前挂起提问的传输 id（否则
  /// `invalidArgument`）；回包 result 为 [QuestionAnswer.toJson]；业务
  /// requestId 绝不作为 JSON-RPC id。
  Future<void> answerQuestion(RpcRequestId requestId, QuestionAnswer answer);

  /// 有界重启：shutdown(5s) → stdin EOF → terminate(3s) → 强杀（Windows
  /// `taskkill /PID … /T /F`，5s）→ 验证旧进程退出 → 重新 spawn +
  /// initialize(60s)。
  ///
  /// 事件顺序：活动回合 `SessionTurnEnded(interrupted)` →
  /// `AgentHostExited(expected: true)` → `AgentHostStarted`；旧待答失效；
  /// 当前会话置空、索引 contextState → lost、不自动 resume；失败
  /// state=stopped 并抛异常，可重新 start。进行中再次调用抛 `hostBusy`。
  Future<HostStartInfo> stopAndRestart();

  /// 幂等关闭（任意状态）；顺序同 restart 的关停半程，best-effort 不抛。
  ///
  /// 曾启动则必发 `AgentHostExited(expected: true)`；挂起回合先补
  /// `SessionTurnEnded(interrupted)`；当前会话置空、contextState → lost；
  /// 未完成 future 以 [AgentHostExitedException]（expected: true）或
  /// `hostClosed` 收敛，不悬挂。
  Future<void> close();
}