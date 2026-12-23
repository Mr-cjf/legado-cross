/// Wave 7 真实模型验收 harness：官方 DeepSeek 模型 + 真实 dsh runtime + 真实 App 内嵌链路。
///
/// 默认 **跳过**；仅当环境变量 `LEGADO_REAL_ACCEPTANCE=1` 时运行。
/// 环境变量：
/// - `LEGADO_REAL_API_KEY`（必需）。真实 Key **仅**通过本进程环境变量显式注入，缺失即报错，
///   不读取任何本机用户凭据文件、不自动回退；经只读内存 `ModelCredentialsStore` 注入启动链路，
///   **不落盘、不打印、不写入仓库/证据/日志/命令行**（配置只保存非敏感字段）；
/// - `LEGADO_REAL_MODEL`（默认 `deepseek-v4-flash`）；
/// - `LEGADO_REAL_PROVIDER`（默认 `deepseek-official`）；
/// - `LEGADO_REAL_BASE_URL`（可选；默认空，使用 dsh 内置官方端点）；
/// - `LEGADO_REAL_ACCEPTANCE_EVIDENCE_DIR`（可选；复制小体积证据到该目录）。
///
/// 证据只记录白名单状态数据（端点域名、模型名、耗时、工具名、回合状态、draftId、阶段 ok、
/// 计数），不记录 Key/掩码、原始请求响应、模型输出原文或工具参数原文。
///
/// 流程：真实 runtime（复用 `%TEMP%\legado-wave7\k\` 已校验的缓存安装，不重新下载）
/// → App 内嵌接线（`AppRuntime` + `AgentIntegrationController`）→ 模型配置走真实
/// `AgentChatController.applyModelConfig`（仅保存非敏感配置；真实 Key 经只读内存
/// `ModelCredentialsStore` → `buildResolvedAgentLaunchConfig` 注入子进程 env）
/// → 预检回合（「只回复 OK」）→ 书源任务回合（本地回环 fixture 站点，模型自主调用
/// `mcp__legado__*` 工具，最多 2 个 prompt）→ App 侧确认草案 → `SourceParser`
/// 搜索/详情/目录/正文闭环 → `stopAndRestart` 持久化 → 关闭与残留/Key 扫描。
///
/// 判定逻辑抽取在同目录 `real_acceptance_checks.dart`（由默认离线回归测试
/// `real_acceptance_checks_test.dart` 覆盖正反例）；最终 status 在所有 check
/// （含 finally 清理检查与报告泄漏扫描）之后统一计算；报告写入前按占位符脱敏
/// （不含本地用户名、绝对路径、原始书名/章节名、模型输出或异常原文）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/app/app_runtime.dart';
import 'package:legado_cross/core/services/app_services.dart';
import 'package:legado_cross/features/reader/application/agent_chat_controller.dart';
import 'package:legado_cross/features/reader/application/agent_integration_controller.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/services/agent/source_draft_models.dart';
import 'package:legado_cross/services/agent/source_draft_service.dart';
import 'package:legado_cross/services/agent_host/agent_host.dart';
import 'package:legado_cross/services/debug_ws/debug_ws_config.dart';
import 'package:legado_cross/services/mcp/mcp_config.dart';

import '../fixtures/agent_loopback/loopback_site.dart';
import 'real_acceptance_checks.dart';

const List<String> _stepNames = <String>[
  'step1_runtime',
  'step2_embedded_start',
  'step3a_preflight_turn',
  'step3b_source_task',
  'step4_confirm_and_reader',
  'step5_restart_and_persistence',
  'step6_close_and_residue',
  'runtime_model_final',
];

final bool _enabled = Platform.environment['LEGADO_REAL_ACCEPTANCE'] == '1';

const AppServicesConfig _acceptanceConfig = AppServicesConfig(
  checkerSearchKeyword: '我的',
  checkerPerSourceTimeout: Duration(seconds: 20),
);

const Duration _turnTimeout = Duration(seconds: 300);
const Duration _startTimeout = Duration(minutes: 8);
const Duration _restartTimeout = Duration(minutes: 8);
const Duration _settleTimeout = Duration(seconds: 15);

void main() {
  test(
    'Wave 7 真实模型验收：官方 DeepSeek 模型 + 真实 App 内嵌链路',
    () async {
      final env = _RealEnv.load();
      final root = _realRoot();
      final dataDir = Directory(_p(root.path, 'data'))
        ..createSync(recursive: true);
      final logsDir = Directory(_p(root.path, 'logs'))
        ..createSync(recursive: true);
      final report = <String, Object?>{};
      final reportFile = File(_p(logsDir.path, 'real-acceptance-report.json'));
      final eventsSummaryFile = File(
        _p(logsDir.path, 'host-events-summary.txt'),
      );
      final failures = <String>[];
      final stepFailures = <String, List<String>>{};
      final reachedSteps = <String>{};
      var currentStep = 'setup';

      LoopbackSite? site;
      AppRuntime? runtime;
      AgentIntegrationController? controller;
      AgentChatController? chat;
      StreamSubscription<AgentHostEvent>? hostSub;
      final hostEvents = <AgentHostEvent>[];
      final interactionLog = <String>[];
      Map<String, Object?>? runtimeModelReport;

      void beginStep(String name) {
        currentStep = name;
        reachedSteps.add(name);
      }

      void check(bool condition, String failure) {
        if (!condition) {
          failures.add(failure);
          stepFailures.putIfAbsent(currentStep, () => <String>[]).add(failure);
        }
      }

      bool stepOk(String name) =>
          reachedSteps.contains(name) &&
          (stepFailures[name] ?? const <String>[]).isEmpty;

      try {
        if (!Platform.isWindows) {
          throw StateError(
            '真实模型验收仅支持 Windows x64（当前 ${Platform.operatingSystem}）',
          );
        }
        if (env.apiKey.isEmpty) {
          throw StateError(
            '缺少 LEGADO_REAL_API_KEY 进程环境变量（真实 Key 仅通过进程环境变量显式注入；'
            '缺失即报错，不读取本机凭据文件、不回退）',
          );
        }

        final manifestFile = File(
          _p(Directory.current.path, 'assets/dsh/runtime-manifest.json'),
        );
        final manifest = AgentRuntimeManifest.parse(
          manifestFile.readAsStringSync(),
        );
        final buildMatch = RegExp(
          r'Build (\d+)',
        ).firstMatch(Platform.operatingSystemVersion);
        report['environment'] = <String, Object?>{
          'date': DateTime.now().toIso8601String(),
          'os': Platform.operatingSystem,
          'osVersion': buildMatch == null
              ? Platform.operatingSystem
              : 'windows_build_${buildMatch.group(1)}',
          'dart': Platform.version,
          'root': '<ACCEPTANCE_ROOT>',
          'method': '真实官方 DeepSeek 模型 + 真实 App 内嵌接线 + 本地回环 fixture 书站',
          'model': <String, Object?>{
            'provider': env.provider,
            'model': env.model,
            'baseURL': env.baseURL ?? '(dsh 内置默认端点)',
            'credentialSource':
                '进程环境变量 LEGADO_REAL_API_KEY（显式注入，本 harness 不读取本机凭据文件）',
            'credentialRef': 'DEEPSEEK_API_KEY（仅测试进程内存 + 子进程 env）',
          },
          'manifest': <String, Object?>{
            'runtimeVersion': manifest.runtimeVersion,
            'distributionVersion': manifest.distributionVersion,
            'platform': manifest.platform,
            'arch': manifest.arch,
            'entrySizeBytes': manifest.entry.sizeBytes,
            'entrySha256': manifest.entry.sha256,
          },
        };

        // ------------------------------------------------------------------
        // 准备：本地回环 fixture 书站（搜索 / 详情 / 目录 / 正文）
        // ------------------------------------------------------------------
        site = await LoopbackSite.start();
        report['site'] = <String, Object?>{
          'baseUrl': site.baseUrl,
          'sourceUrl': site.sourceUrl,
        };

        // ------------------------------------------------------------------
        // 步骤 1：复用缓存 runtime（不重新下载）
        // ------------------------------------------------------------------
        runtime = await AppRuntime.create(
          dataDirectory: dataDir.path,
          config: _acceptanceConfig,
          runtimeManifest: manifest,
        );
        final locator = runtime.runtimeLocator;
        if (locator == null) {
          throw StateError('AppRuntime 未创建 runtimeLocator（缺少 manifest）');
        }
        beginStep('step1_runtime');
        final locateWatch = Stopwatch()..start();
        final resolved = await locator.locate();
        locateWatch.stop();
        check(
          resolved != null &&
              resolved.verification == AgentRuntimeVerification.verified,
          '未找到已校验的缓存 runtime（本 harness 不重新下载）',
        );
        report['step1_runtime'] = <String, Object?>{
          'ok': stepOk('step1_runtime'),
          'locateElapsedMs': locateWatch.elapsedMilliseconds,
          'resolved': resolved == null
              ? null
              : <String, Object?>{
                  'source': resolved.source.name,
                  'verification': resolved.verification.name,
                  'version': resolved.version,
                  'distributionVersion': resolved.distributionVersion,
                  'executablePath': resolved.executablePath,
                },
        };
        if (resolved == null ||
            resolved.verification != AgentRuntimeVerification.verified) {
          throw StateError(
            '未找到已校验的缓存 runtime：请先把 %TEMP%\\legado-wave7\\k\\data\\agent_store\\agent_host\\runtimes '
            '复制到 ${_p(dataDir.path, 'agent_store/agent_host/runtimes')}（本 harness 不重新下载 87MB）',
          );
        }

        // ------------------------------------------------------------------
        // 步骤 2：App 内嵌接线（与 lib/main.dart 相同的真实接线）
        // ------------------------------------------------------------------
        beginStep('step2_embedded_start');
        hostSub = runtime.embeddedAgentHost.events.listen(hostEvents.add);

        // 真实 Key 只进入只读内存凭据存储（不写 model-credentials.v1.json，不触碰用户正式配置）
        final memoryCredentials = _MemoryCredentialsStore(<String, String>{
          AgentModelConfig.defaultCredentialRef: env.apiKey,
        });
        final storage = InMemoryReaderStorage();
        var reloadCount = 0;
        controller = AgentIntegrationController(
          host: ServiceHostAgentHost(runtime.host),
          credentials: runtime.credentials,
          draftService: runtime.draftService,
          repository: runtime.services.repository,
          storage: storage,
          onSourcesChanged: () async {
            reloadCount += 1;
          },
          embeddedAgentHost: runtime.embeddedAgentHost,
          runtimeManifest: runtime.runtimeManifest,
          runtimeLocator: runtime.runtimeLocator,
          runtimeInstaller: runtime.runtimeInstaller,
          agentSessionStore: runtime.agentSessionStore,
          agentHostConfigStore: runtime.agentHostConfigStore,
          modelCredentialsStore: memoryCredentials,
          agentHostLayout: runtime.agentHostLayout,
        );
        await controller.init();
        chat = controller.ensureChatController();
        await chat.initialize();

        // 真实模型配置：只保存非敏感字段（provider/model/baseURL），不传 newApiKey、不写盘 Key
        final configError = await chat.applyModelConfig(
          AgentModelConfig(
            provider: env.provider,
            model: env.model,
            baseURL: env.baseURL,
          ),
        );
        check(
          configError == null,
          '保存模型配置失败（applyModelConfig 返回非空错误，errorLength=${(configError ?? '').length}）',
        );
        check(memoryCredentials.writeAttempts == 0, '内存凭据存储被要求写入（真实 Key 不得落盘）');
        final appCredentialFile = File(
          runtime.agentHostLayout.modelCredentialsFile,
        );
        check(
          !appCredentialFile.existsSync(),
          '隔离数据目录出现了 model-credentials 落盘文件（应仅内存）',
        );

        // 若 init() 已按持久化配置启动，则先停掉，确保本次配置的启动路径被实测
        if (runtime.embeddedAgentHost.state == AgentHostState.ready) {
          await controller.setMode(AgentMode.off).timeout(_startTimeout);
        }

        // 本地服务用系统分配的临时端口，避免与正在运行的 App 抢占 1236/1235
        runtime.host.updateConfigs(
          mcpConfig: McpServerConfig(
            port: 0,
            token: runtime.credentials.current.mcpToken,
          ),
          debugWsConfig: const DebugWsConfig(port: 0, tokenRequired: false),
        );

        final startWatch = Stopwatch()..start();
        await controller.setMode(AgentMode.embedded).timeout(_startTimeout);
        final eventWait = Stopwatch()..start();
        while (hostEvents.whereType<AgentHostStarted>().isEmpty &&
            eventWait.elapsedMilliseconds < 5000) {
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }
        startWatch.stop();
        check(
          controller.embeddedError == null,
          '内嵌启动失败（embeddedError 非空，length=${(controller.embeddedError ?? '').toString().length}）',
        );
        check(
          controller.embeddedReady,
          '内嵌 host 未就绪（state=${controller.embeddedHostState}）',
        );
        final startedEvents = hostEvents.whereType<AgentHostStarted>().toList();
        check(startedEvents.isNotEmpty, '未收到 AgentHostStarted 事件');
        final startInfo = startedEvents.isEmpty
            ? null
            : startedEvents.last.info;
        final mcpPort = runtime.host.mcpPort;
        final debugWsPortAtStart = runtime.host.debugWsPort;
        check(mcpPort > 0, 'MCP 端口未就绪');
        check(
          debugWsPortAtStart != null && debugWsPortAtStart > 0,
          '调试 WS 端口未就绪（null/0 不能算作有效分配）',
        );

        final patchFile = File(runtime.agentHostLayout.defaultPatchFile);
        final patchText = patchFile.existsSync()
            ? patchFile.readAsStringSync()
            : '';
        check(patchFile.existsSync(), 'patch 文件未生成：${patchFile.path}');
        check(patchText.contains('mcp-legado'), 'patch 文件缺少 mcp-legado');
        check(!patchText.contains(env.apiKey), 'patch 文件不应包含真实 API Key');
        check(!patchText.contains('apiKey'), 'patch 文件不应包含 apiKey 字段');

        report['step2_embedded_start'] = <String, Object?>{
          'ok': stepOk('step2_embedded_start'),
          'setModeElapsedMs': startWatch.elapsedMilliseconds,
          'serverName': startInfo?.serverName,
          'serverVersion': startInfo?.serverVersion,
          'initializeElapsedMs': startInfo?.initializeElapsed.inMilliseconds,
          'pid': startInfo?.process.processId,
          'executablePath': startInfo?.process.executablePath,
          'processSource': startInfo?.process.source.name,
          'runtimeVersion': startInfo?.process.runtimeVersion,
          'mcpPort': mcpPort,
          'mcpEndpoint':
              'http://127.0.0.1:$mcpPort${runtime.host.mcpConfig.path}',
          'debugWsPort': debugWsPortAtStart,
          'patchFile': patchFile.path,
          'patchLength': patchText.length,
          'patchHasMcpLegado': patchText.contains('mcp-legado'),
          'patchHasRealKey': patchText.contains(env.apiKey),
          'hasEmbeddedError': controller.embeddedError != null,
          'embeddedErrorLength': (controller.embeddedError ?? '')
              .toString()
              .length,
        };
        if (!stepOk('step2_embedded_start') || startInfo == null) {
          throw StateError(
            '内嵌启动阶段失败（${stepFailures['step2_embedded_start']?.length ?? 0} 项 check 未通过）',
          );
        }

        // ------------------------------------------------------------------
        // 步骤 3：真实模型回合（预检「只回复 OK」+ 书源任务，最多 2 个 prompt）
        // ------------------------------------------------------------------
        // 3a. 预检回合：验证官方端点/模型/Key 经真实内嵌链路可用。
        beginStep('step3a_preflight_turn');
        await chat.newSession();
        final preflightSessionId = chat.currentSessionId;
        check(
          preflightSessionId != null,
          '预检 newSession 失败（errorTextLength=${(chat.errorText ?? '').length}）',
        );
        final preflightWatch = Stopwatch()..start();
        final preflightSent = preflightSessionId == null
            ? false
            : await chat.sendMessage('只回复 OK');
        check(
          preflightSent,
          '预检 sendMessage 返回 false（errorTextLength=${(chat.errorText ?? '').length}）',
        );
        Map<String, Object?> preflight = <String, Object?>{'ok': false};
        if (preflightSent) {
          try {
            final ended = await _waitTurnEnded(
              events: hostEvents,
              sessionId: preflightSessionId,
              afterCount: 0,
              chat: chat,
              interactionLog: interactionLog,
              timeout: _turnTimeout,
            );
            preflightWatch.stop();
            await _settleTurn(chat, _settleTimeout);
            final texts = _assistantTexts(hostEvents, preflightSessionId);
            final modelEval = evaluateRuntimeModelEvidence(
              events: _resolvedEvidence(hostEvents),
              requiredSessionIds: <String>[preflightSessionId],
              requestedProvider: env.provider,
              requestedModel: env.model,
            );
            check(
              ended.kind == SessionTurnEndKind.completed,
              '预检回合未完成：kind=${ended.kind.name} code=${ended.errorCode}',
            );
            check(texts.isNotEmpty, '预检回合无 assistant 文本');
            for (final failure in modelEval.failures) {
              check(false, '预检回合模型证据核验失败：$failure');
            }
            preflight = <String, Object?>{
              'ok': stepOk('step3a_preflight_turn'),
              'sessionId': preflightSessionId,
              'elapsedMs': preflightWatch.elapsedMilliseconds,
              'endKind': ended.kind.name,
              'rawKind': ended.rawKind,
              'errorCode': ended.errorCode,
              'hasErrorMessage': (ended.errorMessage ?? '').isNotEmpty,
              'errorMessageLength': (ended.errorMessage ?? '').length,
              'assistantTextCount': texts.length,
              'assistantTextLengths': texts
                  .map((text) => text.trim().length)
                  .toList(),
              'contextResolved': <String, Object?>{
                'ok': modelEval.ok,
                'missingSessionIds': modelEval.missingSessionIds,
                'mismatchedSessionIds': modelEval.mismatchedSessionIds,
                'matchedEventCount': modelEval.matchedEvents.length,
              },
            };
          } on TimeoutException {
            preflightWatch.stop();
            preflight = <String, Object?>{
              'ok': false,
              'sessionId': preflightSessionId,
              'elapsedMs': preflightWatch.elapsedMilliseconds,
              'timeoutSeconds': _turnTimeout.inSeconds,
              'chatErrorTextLength': (chat.errorText ?? '').length,
            };
            check(false, '预检回合超时（${_turnTimeout.inSeconds}s）');
          }
        }
        report['step3a_preflight_turn'] = preflight;
        if (preflight['ok'] != true) {
          throw StateError(
            '真实模型预检回合失败：endKind=${preflight['endKind']} errorCode=${preflight['errorCode']} '
            'hasErrorMessage=${preflight['hasErrorMessage']} timeout=${preflight['timeoutSeconds']}',
          );
        }

        // 3b. 书源任务回合（新会话，最多 2 个 prompt）。
        beginStep('step3b_source_task');
        await chat.newSession();
        final sessionId = chat.currentSessionId;
        check(
          sessionId != null,
          '书源任务 newSession 失败（errorTextLength=${(chat.errorText ?? '').length}）',
        );
        final attempts = <Map<String, Object?>>[];
        String? verifiedDraftId;
        if (sessionId != null) {
          var promptText = _buildSourcePrompt(site.baseUrl);
          for (var attempt = 1; attempt <= 2; attempt += 1) {
            final disabled = chat.sendDisabledReason;
            if (disabled != null) {
              attempts.add(<String, Object?>{
                'attempt': attempt,
                'sent': false,
                'sendDisabled': true,
              });
              break;
            }
            final beforeTurnEnds = hostEvents
                .whereType<SessionTurnEnded>()
                .where((event) => event.sessionId == sessionId)
                .length;
            final eventsBefore = hostEvents.length;
            final watch = Stopwatch()..start();
            final sent = await chat.sendMessage(promptText);
            Map<String, Object?> attemptRecord = <String, Object?>{
              'attempt': attempt,
              'promptChars': promptText.length,
              'sent': sent,
              'sessionId': sessionId,
            };
            if (!sent) {
              attemptRecord['sendErrorLength'] = (chat.errorText ?? '').length;
              attempts.add(attemptRecord);
              break;
            }
            try {
              final ended = await _waitTurnEnded(
                events: hostEvents,
                sessionId: sessionId,
                afterCount: beforeTurnEnds,
                chat: chat,
                interactionLog: interactionLog,
                timeout: _turnTimeout,
              );
              watch.stop();
              await _settleTurn(chat, _settleTimeout);
              final turnEvents = hostEvents.sublist(eventsBefore);
              final toolCalls = turnEvents
                  .whereType<ToolCallStarted>()
                  .where((event) => event.sessionId == sessionId)
                  .toList();
              final toolResults = turnEvents
                  .whereType<ToolResultReceived>()
                  .where((event) => event.sessionId == sessionId)
                  .toList();
              final texts = _assistantTexts(turnEvents, sessionId);
              final draftIdFromTools = _extractDraftId(toolResults);
              attemptRecord = <String, Object?>{
                ...attemptRecord,
                'elapsedMs': watch.elapsedMilliseconds,
                'endKind': ended.kind.name,
                'rawKind': ended.rawKind,
                'errorCode': ended.errorCode,
                'hasErrorMessage': (ended.errorMessage ?? '').isNotEmpty,
                'errorMessageLength': (ended.errorMessage ?? '').length,
                'toolCallNames': toolCalls
                    .map((event) => event.toolName)
                    .toList(),
                'toolCalls': toolCalls
                    .map(
                      (event) => <String, Object?>{
                        'callId': event.callId,
                        'toolName': event.toolName,
                        'argumentsLength': event.argumentsPreview.length,
                      },
                    )
                    .toList(),
                'toolResults': toolResults
                    .map(
                      (event) => <String, Object?>{
                        'callId': event.callId,
                        'isError': event.isError,
                        'textLength': event.textPreview.length,
                      },
                    )
                    .toList(),
                'assistantTextCount': texts.length,
                'assistantTextLengths': texts
                    .map((text) => text.trim().length)
                    .toList(),
                'draftIdFromTools': draftIdFromTools,
              };
              attempts.add(attemptRecord);
              check(
                ended.kind == SessionTurnEndKind.completed,
                '书源任务第 $attempt 回合未完成（kind=${ended.kind.name} code=${ended.errorCode}）',
              );

              // 检查是否已产生 verified 草案（以草案存储为准）
              await controller.refreshDrafts();
              final drafts = await runtime.draftService.list();
              final verified = drafts
                  .where((d) => d.status == DraftStatus.verified)
                  .toList();
              final summary = <Map<String, Object?>>[];
              for (final draft in drafts) {
                summary.add(<String, Object?>{
                  'id': draft.id,
                  'status': draft.status.name,
                  'revision': draft.revision,
                  'verified': draft.verification?.verified,
                  'stages': draft.verification?.stages
                      .map(
                        (s) => <String, Object?>{'stage': s.stage, 'ok': s.ok},
                      )
                      .toList(),
                  'hasLastError': (draft.lastError ?? '').isNotEmpty,
                });
              }
              attemptRecord['draftsAfterAttempt'] = summary;
              if (verified.isNotEmpty) {
                final chosen = draftIdFromTools == null
                    ? verified.last
                    : verified.firstWhere(
                        (d) => d.id == draftIdFromTools,
                        orElse: () => verified.last,
                      );
                verifiedDraftId = chosen.id;
                break;
              }
              // 未产生 verified 草案：准备第 2 个 prompt（附上失败信息/阶段结果）
              if (attempt < 2) {
                final failedDraft = drafts.isEmpty ? null : drafts.last;
                final failedStages =
                    failedDraft?.verification?.stages
                        .map((s) => '${s.stage}:${s.ok}')
                        .join(', ') ??
                    '(无 stages)';
                final lastError = failedDraft?.lastError ?? '(无 lastError)';
                promptText = _buildFixPrompt(
                  baseUrl: site.baseUrl,
                  draftId: draftIdFromTools ?? failedDraft?.id,
                  stagesSummary: failedStages,
                  lastError: lastError,
                );
              }
            } on TimeoutException {
              watch.stop();
              attemptRecord = <String, Object?>{
                ...attemptRecord,
                'elapsedMs': watch.elapsedMilliseconds,
                'timeoutSeconds': _turnTimeout.inSeconds,
                'chatErrorTextLength': (chat.errorText ?? '').length,
              };
              attempts.add(attemptRecord);
              break;
            }
          }
        }
        if (verifiedDraftId == null) {
          report['step3b_source_task'] = <String, Object?>{
            'ok': false,
            'sessionId': sessionId,
            'attemptCount': attempts.length,
            'attempts': attempts,
            'verifiedDraftId': null,
          };
          throw StateError(
            '书源任务未产生 verified 草案（已尝试 ${attempts.length} 个 prompt）',
          );
        }
        final sourceDraftId = verifiedDraftId;
        final sourceSessionId = sessionId!;

        // 断言：书源目标会话的运行时模型证据、真实工具调用与结果一一对应且无 isError。
        final sourceModelEval = evaluateRuntimeModelEvidence(
          events: _resolvedEvidence(hostEvents),
          requiredSessionIds: <String>[sourceSessionId],
          requestedProvider: env.provider,
          requestedModel: env.model,
        );
        for (final failure in sourceModelEval.failures) {
          check(false, '书源任务会话模型证据核验失败：$failure');
        }

        final pairingEval = evaluateToolPairing(
          calls: hostEvents
              .whereType<ToolCallStarted>()
              .map(
                (event) => ToolCallRecord(
                  sessionId: event.sessionId,
                  callId: event.callId,
                  toolName: event.toolName,
                  argumentsLength: event.argumentsPreview.length,
                ),
              )
              .toList(),
          results: hostEvents
              .whereType<ToolResultReceived>()
              .map(
                (event) => ToolResultRecord(
                  sessionId: event.sessionId,
                  callId: event.callId,
                  isError: event.isError,
                  textLength: event.textPreview.length,
                ),
              )
              .toList(),
          sessionId: sourceSessionId,
          requiredToolPrefix: 'mcp__legado__',
        );
        for (final failure in pairingEval.failures) {
          check(false, '书源任务工具核验失败：$failure');
        }

        final verifiedDraft = await runtime.draftService.get(sourceDraftId);
        final verifiedStages = verifiedDraft?.verification?.stages;
        check(
          verifiedDraft?.status == DraftStatus.verified,
          'verified 草案实例状态异常',
        );
        check(
          verifiedDraft?.verification?.verified == true,
          'verified 草案验证快照未通过',
        );
        check(
          verifiedStages != null &&
              verifiedStages.isNotEmpty &&
              verifiedStages.every((stage) => stage.ok),
          'verified 草案存在未通过的验证阶段',
        );

        report['step3b_source_task'] = <String, Object?>{
          'ok': stepOk('step3b_source_task'),
          'sessionId': sourceSessionId,
          'attemptCount': attempts.length,
          'attempts': attempts,
          'verifiedDraftId': sourceDraftId,
        };
        report['step3b_summary'] = <String, Object?>{
          'ok': stepOk('step3b_source_task'),
          'legadoToolCallCount': pairingEval.legadoToolNames.length,
          'legadoToolNames': pairingEval.legadoToolNames,
          'toolCallCount': pairingEval.callCount,
          'toolResultCount': pairingEval.resultCount,
          'errorToolResultCount': pairingEval.errorCallIds.length,
          'unpairedCallIds': pairingEval.unpairedCallIds,
          'orphanResultCallIds': pairingEval.orphanResultCallIds,
          'errorCallIds': pairingEval.errorCallIds,
          'contextResolved': <String, Object?>{
            'ok': sourceModelEval.ok,
            'missingSessionIds': sourceModelEval.missingSessionIds,
            'mismatchedSessionIds': sourceModelEval.mismatchedSessionIds,
            'matchedEventCount': sourceModelEval.matchedEvents.length,
          },
        };

        // ------------------------------------------------------------------
        // 步骤 4：App 侧确认草案 + 阅读器闭环
        // ------------------------------------------------------------------
        beginStep('step4_confirm_and_reader');
        await controller.refreshDrafts();
        final draftMatches = controller.drafts
            .where((d) => d.id == verifiedDraftId)
            .toList();
        check(draftMatches.isNotEmpty, 'App 草案列表未找到 verified 草案');
        final draft = draftMatches.isEmpty ? null : draftMatches.single;
        final parser = runtime.services.parser;
        var readerInfo = <String, Object?>{};
        String? savedBookSourceUrl;
        int? savedBookSourceNameLength;
        String? draftStatusAfterConfirm;
        bool? draftApplied;
        if (draft != null) {
          check(
            draft.status == DraftStatus.verified,
            '草案确认前状态应为 verified，实际 ${draft.status}',
          );
          check(draft.verification?.verified == true, '草案验证快照未通过');
          final beforeConfirm = await runtime.services.repository.getByUrl(
            site.sourceUrl,
          );
          check(beforeConfirm == null, '确认前正式书源不应存在');

          await controller.confirmDraft(draft);
          check(
            controller.actionError == null,
            '确认草案失败（actionErrorLength=${(controller.actionError ?? '').length}）',
          );
          check(controller.lastSuccessMessage != null, '确认草案后无成功提示');
          check(reloadCount >= 1, '确认草案后未触发 onSourcesChanged');

          final saved = await runtime.services.repository.getByUrl(
            site.sourceUrl,
          );
          check(saved != null, '确认后正式书源未入库');
          final draftAfter = await runtime.draftService.get(verifiedDraftId);
          draftStatusAfterConfirm = draftAfter?.status.name;
          draftApplied = draftAfter?.applied;
          check(
            draftAfter?.status == DraftStatus.applied,
            '确认后草案状态应为 applied，实际 ${draftAfter?.status}',
          );
          if (saved != null) {
            savedBookSourceUrl = saved.bookSourceUrl;
            savedBookSourceNameLength = saved.bookSourceName.length;
            check(
              saved.bookSourceUrl == site.sourceUrl,
              '入库书源 URL 与 fixture 不一致',
            );
            final searchResults = await parser.search(saved, '我的');
            check(searchResults.isNotEmpty, '搜索无结果');
            if (searchResults.isNotEmpty) {
              final first = searchResults.first;
              final info = await parser.bookInfo(saved, first.bookUrl);
              check(info.name.isNotEmpty, '详情页书名为空');
              final toc = await parser.toc(saved, info.tocUrl);
              check(toc.chapters.isNotEmpty, '目录为空');
              var contentLength = 0;
              if (toc.chapters.isNotEmpty) {
                final content = await parser.content(
                  saved,
                  toc.chapters.first.url,
                );
                contentLength = content.content.trim().length;
                check(contentLength > 0, '正文为空');
              }
              readerInfo = <String, Object?>{
                'searchCount': searchResults.length,
                'firstBookNameLength': first.name.trim().length,
                'firstBookUrl': first.bookUrl,
                'infoNameLength': info.name.trim().length,
                'tocUrl': info.tocUrl,
                'chapterCount': toc.chapters.length,
                'firstChapterTitleLength': toc.chapters.isEmpty
                    ? null
                    : toc.chapters.first.title.trim().length,
                'contentLength': contentLength,
              };
            }
          }
        }
        report['step4_confirm_and_reader'] = <String, Object?>{
          'ok': stepOk('step4_confirm_and_reader'),
          'foundDraftInAppList': draft != null,
          'draftId': verifiedDraftId,
          'draftStatusBeforeConfirm': draft?.status.name,
          'verificationStages': draft?.verification?.stages
              .map((s) => <String, Object?>{'stage': s.stage, 'ok': s.ok})
              .toList(),
          'confirmMessageLength':
              (controller.lastSuccessMessage ?? '').length,
          'reloadCount': reloadCount,
          'savedBookSourceNameLength': savedBookSourceNameLength,
          'savedBookSourceUrl': savedBookSourceUrl,
          'draftStatusAfterConfirm': draftStatusAfterConfirm,
          'draftApplied': draftApplied,
          'reader': readerInfo,
        };

        // ------------------------------------------------------------------
        // 步骤 5：stopAndRestart + 持久化 + openSession + 简单回合
        // ------------------------------------------------------------------
        beginStep('step5_restart_and_persistence');
        final startedBefore = hostEvents.whereType<AgentHostStarted>().length;
        final sessionBefore = await runtime.agentSessionStore.findSession(
          sessionId,
        );
        final eventsBefore = await runtime.agentSessionStore.readEvents(
          sessionId,
        );
        check(sessionBefore != null, '重启前会话索引中未找到目标会话');
        check(eventsBefore.isNotEmpty, '重启前会话事件为空');

        await chat.stopAndRestart().timeout(_restartTimeout);
        check(
          chat.errorText == null,
          'stopAndRestart 失败（errorTextLength=${(chat.errorText ?? '').length}）',
        );
        check(controller.embeddedReady, '重启后 host 未就绪');
        final startedAfter = hostEvents.whereType<AgentHostStarted>().toList();
        check(
          startedAfter.length > startedBefore,
          '重启后未收到新的 AgentHostStarted 事件',
        );
        final restartInfo = startedAfter.isEmpty
            ? null
            : startedAfter.last.info;
        final pidChanged =
            restartInfo != null &&
            restartInfo.process.processId != startInfo.process.processId;
        check(pidChanged, '重启后 dsh runtime 进程 pid 未变化（不能证明发生了真实重启）');

        // 关闭前缓存重启后的有效端口（close 后 getter 返回 0/null，不能用于核验）。
        final mcpPortAfterRestart = runtime.host.mcpPort;
        final debugWsPortAfterRestart = runtime.host.debugWsPort;
        check(mcpPortAfterRestart > 0, '重启后 MCP 端口未就绪');
        check(
          mcpPortAfterRestart != mcpPort,
          '重启后 MCP 端口未重新分配（与初始端口相同）',
        );
        check(
          debugWsPortAfterRestart != null && debugWsPortAfterRestart > 0,
          '重启后调试 WS 端口未就绪（null/0 不能算作有效分配）',
        );

        final sessionsAfterRestart = await chat.refreshSessions().then(
          (_) => chat!.sessions,
        );
        check(
          sessionsAfterRestart.map((s) => s.id).contains(sessionId),
          '重启后会话列表缺少目标会话',
        );

        await chat.openSession(sessionId);
        check(
          chat.errorText == null,
          'openSession 失败（errorTextLength=${(chat.errorText ?? '').length}）',
        );
        final openedSessionId = chat.currentSessionId;
        final contextState = chat.contextState;
        final contextLost = chat.contextLost;
        final resumedEventCount = chat.events.length;
        final loadedTurnEndedCount = chat.events
            .where((record) => record.type == AgentSessionEventType.turnEnded)
            .length;
        final persistedResumeEvents = await runtime.agentSessionStore
            .readEvents(sessionId);
        final persistedResumeTurnEndedCount = persistedResumeEvents
            .where((record) => record.type == AgentSessionEventType.turnEnded)
            .length;
        final resumeEval = evaluateResumeEvidence(
          ResumeEvidence(
            expectedSessionId: sessionId,
            openedSessionId: openedSessionId,
            contextState: contextState?.name,
            contextLost: contextLost,
            summaryContextState: chat.currentSession?.contextState.name,
            loadedEventCount: resumedEventCount,
            loadedTurnEndedCount: loadedTurnEndedCount,
            persistedEventCount: persistedResumeEvents.length,
          ),
        );
        for (final failure in resumeEval.failures) {
          check(false, '会话恢复核验失败：$failure');
        }

        // 不因 contextLost 退化到新会话：turn2 必须发在原会话上。
        final endedBeforeTurn2 = hostEvents
            .whereType<SessionTurnEnded>()
            .where((event) => event.sessionId == sessionId)
            .length;
        final turn2EventsStart = hostEvents.length;
        final storedBeforeTurn2 = await runtime.agentSessionStore.readEvents(
          sessionId,
        );
        final turn2Watch = Stopwatch()..start();
        final turn2Sent = await chat.sendMessage('只回复 OK');
        Map<String, Object?> turn2 = <String, Object?>{
          'sent': turn2Sent,
          'sessionId': chat.currentSessionId ?? '',
          'sendDisabled': chat.sendDisabledReason != null,
          'errorTextLength': (chat.errorText ?? '').length,
        };
        if (turn2Sent) {
          try {
            final turn2End = await _waitTurnEnded(
              events: hostEvents,
              sessionId: sessionId,
              afterCount: endedBeforeTurn2,
              chat: chat,
              interactionLog: interactionLog,
              timeout: _turnTimeout,
            );
            turn2Watch.stop();
            await _settleTurn(chat, _settleTimeout);
            final postTurn2Events = hostEvents.sublist(turn2EventsStart);
            final turn2Texts = _assistantTexts(postTurn2Events, sessionId);
            final storedAfterTurn2 = await runtime.agentSessionStore
                .readEvents(sessionId);
            final newStoredEventTypes = storedAfterTurn2
                .skip(storedBeforeTurn2.length)
                .map((record) => record.type.wireValue)
                .toList();
            final turn2Eval = evaluateTurn2Evidence(
              Turn2EvidenceInput(
                expectedSessionId: sessionId,
                turn2SessionId: chat.currentSessionId ?? '',
                postStartAssistantTextLengths: turn2Texts
                    .map((text) => text.trim().length)
                    .toList(),
                endCompleted: turn2End.kind == SessionTurnEndKind.completed,
                storedBefore: storedBeforeTurn2.length,
                storedAfter: storedAfterTurn2.length,
                newStoredEventTypes: newStoredEventTypes,
              ),
            );
            for (final failure in turn2Eval.failures) {
              check(false, '重启后回合核验失败：$failure');
            }
            turn2 = <String, Object?>{
              ...turn2,
              'elapsedMs': turn2Watch.elapsedMilliseconds,
              'endKind': turn2End.kind.name,
              'rawKind': turn2End.rawKind,
              'errorCode': turn2End.errorCode,
              'hasErrorMessage': (turn2End.errorMessage ?? '').isNotEmpty,
              'errorMessageLength': (turn2End.errorMessage ?? '').length,
              'postStartAssistantTextCount': turn2Texts.length,
              'postStartAssistantTextLengths': turn2Texts
                  .map((text) => text.trim().length)
                  .toList(),
              'storedEventsBeforeTurn2': storedBeforeTurn2.length,
              'storedEventsAfterTurn2': storedAfterTurn2.length,
              'newStoredEventTypes': newStoredEventTypes,
              'verified': turn2Eval.ok,
            };
          } on TimeoutException {
            turn2Watch.stop();
            turn2 = <String, Object?>{
              ...turn2,
              'timeoutSeconds': _turnTimeout.inSeconds,
              'elapsedMs': turn2Watch.elapsedMilliseconds,
            };
            check(false, '重启后回合超时（${_turnTimeout.inSeconds}s）');
          }
        } else {
          check(
            false,
            '重启后 sendMessage 返回 false（sendDisabled=${chat.sendDisabledReason != null}，'
            'errorTextLength=${(chat.errorText ?? '').length}）',
          );
        }

        final savedAfterRestart = await runtime.services.repository.getByUrl(
          site.sourceUrl,
        );
        final draftAfterRestart = await runtime.draftService.get(
          verifiedDraftId,
        );
        final sessionAfterRestart = await runtime.agentSessionStore.findSession(
          sessionId,
        );
        final eventsAfterRestart = await runtime.agentSessionStore.readEvents(
          sessionId,
        );
        check(savedAfterRestart != null, '重启后正式书源丢失');
        check(
          draftAfterRestart?.status == DraftStatus.applied,
          '重启后草案状态异常：${draftAfterRestart?.status}',
        );
        check(sessionAfterRestart != null, '重启后会话索引丢失');
        check(
          eventsAfterRestart.length > eventsBefore.length,
          '重启后会话事件数量未严格增加',
        );

        report['step5_restart_and_persistence'] = <String, Object?>{
          'ok': stepOk('step5_restart_and_persistence'),
          'restartInitializeElapsedMs':
              restartInfo?.initializeElapsed.inMilliseconds,
          'restartPid': restartInfo?.process.processId,
          'restartPidBefore': startInfo.process.processId,
          'pidChanged': pidChanged,
          'mcpPortAfterRestart': mcpPortAfterRestart,
          'debugWsPortAfterRestart': debugWsPortAfterRestart,
          'sessionsInListAfterRestart': sessionsAfterRestart.length,
          'openSession': <String, Object?>{
            'openedSessionIdMatches': openedSessionId == sessionId,
            'contextState': contextState?.name,
            'contextLost': contextLost,
            'hasNotice': (chat.contextLostNotice ?? '').isNotEmpty,
            'summaryContextState': chat.currentSession?.contextState.name,
            'loadedEventCount': resumedEventCount,
            'loadedTurnEndedCount': loadedTurnEndedCount,
            'persistedEventCount': persistedResumeEvents.length,
            'persistedTurnEndedCount': persistedResumeTurnEndedCount,
            'verified': resumeEval.ok,
            'failures': resumeEval.failures,
          },
          'turn2': turn2,
          'sourceStillPresent': savedAfterRestart != null,
          'draftStatusAfterRestart': draftAfterRestart?.status.name,
          'sessionIndexEntry': sessionAfterRestart == null
              ? null
              : <String, Object?>{
                  'id': sessionAfterRestart.id,
                  'contextState': sessionAfterRestart.contextState.name,
                  'lastStatus': sessionAfterRestart.lastStatus.name,
                },
          'eventsBeforeRestart': eventsBefore.length,
          'eventsAfterRestart': eventsAfterRestart.length,
        };

        // ------------------------------------------------------------------
        // 步骤 6：关闭 + 残留检查 + Key 扫描
        // ------------------------------------------------------------------
        beginStep('step6_close_and_residue');
        final dshPids = startedAfter
            .map((event) => event.info.process.processId)
            .toSet()
            .toList();
        final layout = runtime.agentHostLayout;
        final dshHomeDirectory = layout.dshHomeDirectory;
        final patchesDirectory = layout.patchesDirectory;
        final workspaceDirectory = layout.workspaceDirectory;
        final credentialFilePath = layout.modelCredentialsFile;

        await hostSub.cancel();
        hostSub = null;
        final chatToDispose = chat;
        chat = null;
        chatToDispose.dispose();
        controller.dispose();
        controller = null;
        await runtime.close();
        final closedRuntime = runtime;
        runtime = null;
        check(
          closedRuntime.embeddedAgentHost.state == AgentHostState.closed,
          'runtime 未正常关闭',
        );

        // 子进程残留
        final alivePids = <int>[];
        for (final pid in dshPids) {
          final probe = await Process.run('powershell', <String>[
            '-NoProfile',
            '-Command',
            'if (Get-Process -Id $pid -ErrorAction SilentlyContinue) { "ALIVE" } else { "GONE" }',
          ]);
          if ((probe.stdout as String).contains('ALIVE')) alivePids.add(pid);
        }
        final remainingByName = await Process.run('powershell', <String>[
          '-NoProfile',
          '-Command',
          "@(Get-Process -Name 'deepseek-harness-sdk-runtime-win-x64' -ErrorAction SilentlyContinue).Count",
        ]);
        final remainingRuntimeProcesses =
            int.tryParse((remainingByName.stdout as String).trim()) ?? -1;
        check(alivePids.isEmpty, 'dsh runtime 子进程仍存活：$alivePids');
        check(
          remainingRuntimeProcesses == 0,
          '仍有 dsh runtime 进程残留：$remainingRuntimeProcesses',
        );

        // 只核验本次实际分配过的端口（关闭前缓存的初始/重启后 MCP 与调试 WS 端口）：
        // 去重后逐一回环 bind；null/0 记无效（不能算作已释放），不检查其他进程或端口。
        final portAssignments = <PortAssignment>[
          PortAssignment(origin: 'initial.mcp', port: mcpPort),
          PortAssignment(origin: 'initial.debugWs', port: debugWsPortAtStart),
          PortAssignment(origin: 'restart.mcp', port: mcpPortAfterRestart),
          PortAssignment(
            origin: 'restart.debugWs',
            port: debugWsPortAfterRestart,
          ),
        ];
        final portEval = await evaluatePortRelease(
          assignments: portAssignments,
          canBind: _canBind,
        );
        for (final failure in portEval.failures) {
          check(false, '端口释放核验失败：$failure');
        }

        // 真实 Key 不落盘：隔离临时根目录 + 证据目录全量扫描（含 DSH_HOME / patches / workspace / 日志）。
        // 命中即删除本次测试自建的临时副本并复核；记录路径与计数（不展示命中值）。
        final evidenceDirRaw = env.evidenceDir;
        final scanRoots = <String>[
          root.path,
          if (evidenceDirRaw != null && evidenceDirRaw.isNotEmpty)
            evidenceDirRaw,
        ];
        final keyHits = <String, int>{};
        Future<void> scanSecrets() async {
          keyHits.clear();
          for (final scanRoot in scanRoots) {
            final dir = Directory(scanRoot);
            if (!dir.existsSync()) continue;
            for (final entity in dir.listSync(
              recursive: true,
              followLinks: false,
            )) {
              if (entity is! File) continue;
              final length = entity.lengthSync();
              if (length == 0 || length > 32 * 1024 * 1024) continue;
              final String text;
              try {
                text = await entity.readAsString();
              } catch (_) {
                continue;
              }
              final hits = _countOccurrences(text, env.apiKey);
              if (hits > 0) keyHits[entity.path] = hits;
            }
          }
        }

        await scanSecrets();
        final firstPassHitFiles = keyHits.keys.toList();
        final firstPassHitCount = keyHits.values.fold<int>(
          0,
          (sum, value) => sum + value,
        );
        final scrubbedFiles = <String>[];
        final scrubFailures = <String>[];
        for (final path in firstPassHitFiles) {
          final file = File(path);
          try {
            file.deleteSync();
            scrubbedFiles.add(path);
          } catch (_) {
            scrubFailures.add(path);
          }
        }
        check(
          scrubFailures.isEmpty,
          '首轮命中文件删除失败（count=${scrubFailures.length}）',
        );
        await scanSecrets();
        final remainingHitFiles = keyHits.keys.toList();
        final remainingHitCount = keyHits.values.fold<int>(
          0,
          (sum, value) => sum + value,
        );
        final appCredentialExists = File(credentialFilePath).existsSync();
        check(
          remainingHitCount == 0,
          '真实 Key 在测试临时目录/证据中仍有 $remainingHitCount 处命中：$remainingHitFiles',
        );
        check(!appCredentialExists, '隔离目录出现 model-credentials 落盘文件（应仅内存）');
        check(
          dshHomeDirectory.isNotEmpty &&
              patchesDirectory.isNotEmpty &&
              workspaceDirectory.isNotEmpty,
          'agentHostLayout 路径为空',
        );

        report['step6_close_and_residue'] = <String, Object?>{
          'ok': stepOk('step6_close_and_residue'),
          'dshPids': dshPids,
          'alivePidsAfterClose': alivePids,
          'remainingRuntimeProcessesByName': remainingRuntimeProcesses,
          'ports': <String, Object?>{
            'assignments': <Map<String, Object?>>[
              for (final assignment in portAssignments)
                <String, Object?>{
                  'origin': assignment.origin,
                  'port': assignment.port,
                },
            ],
            'effectivePorts': portEval.effectivePorts,
            'invalidOrigins': portEval.invalidOrigins,
            'bindablePorts': portEval.bindablePorts,
            'occupiedPorts': portEval.occupiedPorts,
            'verified': portEval.ok,
            'failures': portEval.failures,
          },
          'keyScan': <String, Object?>{
            'scannedRoots': scanRoots,
            'firstPassHitFiles': firstPassHitFiles,
            'firstPassHits': firstPassHitCount,
            'scrubbedFiles': scrubbedFiles,
            'scrubFailures': scrubFailures,
            'remainingHitFiles': remainingHitFiles,
            'remainingHits': remainingHitCount,
            'appCredentialStoreExists': appCredentialExists,
            'note':
                '真实 Key 仅存在于测试进程内存与 dsh 子进程 env；隔离临时目录与证据应 0 命中，'
                '命中的自建副本已删除并复核（不展示命中值）',
          },
          'diskBytes': <String, Object?>{
            'root': _dirSize(root),
            'dataDirectory': _dirSize(dataDir),
            'logs': _dirSize(logsDir),
            'dshHome': _dirSize(Directory(dshHomeDirectory)),
            'patches': _dirSize(Directory(patchesDirectory)),
            'workspace': _dirSize(Directory(workspaceDirectory)),
          },
        };

        // 真实 Key 存放方式：只读内存凭据存储 → 子进程 env；不写任何文件
        report['keyHandling'] = <String, Object?>{
          'credentialSource': '进程环境变量 LEGADO_REAL_API_KEY（显式注入，本 harness 不读取本机凭据文件）',
          'injectedVia':
              '只读内存 ModelCredentialsStore → AgentSettingsGatewayImpl → '
              'buildResolvedAgentLaunchConfig → 子进程 env ${AgentModelConfig.defaultCredentialRef}',
          'memoryStoreWriteAttempts': memoryCredentials.writeAttempts,
          'appCredentialStorePath': credentialFilePath,
          'appCredentialStoreExists': appCredentialExists,
          'patchHasKey': patchText.contains(env.apiKey),
          'isolationDataDirectory': dataDir.path,
        };

        // 终检：运行时模型证据必须同时覆盖预检会话与书源目标会话，且 provider/model 一致。
        beginStep('runtime_model_final');
        final resolvedContextEvents = hostEvents
            .whereType<SessionContextResolved>()
            .toList();
        final preflightSessionForModel =
            (report['step3a_preflight_turn'] as Map?)?['sessionId'] as String? ??
            '';
        final sourceSessionForModel =
            (report['step3b_source_task'] as Map?)?['sessionId'] as String? ??
            '';
        final requiredSessions = <String>[
          preflightSessionForModel,
          sourceSessionForModel,
        ];
        final runtimeModelEval = evaluateRuntimeModelEvidence(
          events: _resolvedEvidence(hostEvents),
          requiredSessionIds: requiredSessions,
          requestedProvider: env.provider,
          requestedModel: env.model,
        );
        for (final failure in runtimeModelEval.failures) {
          check(false, '运行时模型证据终检失败：$failure');
        }
        runtimeModelReport = <String, Object?>{
          'source': 'SessionContextResolved（dsh 运行时 context.resolved 事件）',
          'eventCount': resolvedContextEvents.length,
          'events': resolvedContextEvents
              .map(
                (event) => <String, Object?>{
                  'sessionId': event.sessionId,
                  'provider': event.provider,
                  'model': event.model,
                  'contextWindow': event.contextWindow,
                },
              )
              .toList(),
          'requested': <String, Object?>{
            'source': 'AgentModelConfig 配置输入（非实测）',
            'provider': env.provider,
            'model': env.model,
          },
          'requiredSessions': requiredSessions,
          'matchesRequested': runtimeModelEval.ok,
          'missingSessions': runtimeModelEval.missingSessionIds,
          'mismatchedSessions': runtimeModelEval.mismatchedSessionIds,
          'matchedEventCount': runtimeModelEval.matchedEvents.length,
          'sourceCrossCheck':
              '手工核对（不在本 harness 自动判定内）：dsh projcache 记录的实际 provider/model 与 context.resolved 一致',
        };
      } finally {
        // 清理（失败路径也尽量回收进程与目录句柄）；清理失败也计入最终状态。
        final cleanupFailures = <String>[];
        try {
          await hostSub?.cancel();
        } catch (_) {
          cleanupFailures.add('finally: hostSub.cancel 失败');
        }
        try {
          chat?.dispose();
        } catch (_) {
          cleanupFailures.add('finally: chat.dispose 失败');
        }
        try {
          controller?.dispose();
        } catch (_) {
          cleanupFailures.add('finally: controller.dispose 失败');
        }
        try {
          if (runtime != null) {
            await runtime.close().timeout(const Duration(seconds: 30));
          }
        } catch (_) {
          cleanupFailures.add('finally: runtime.close 失败');
        }
        try {
          if (site != null) {
            await site.close().timeout(const Duration(seconds: 10));
          }
        } catch (_) {
          cleanupFailures.add('finally: site.close 失败');
        }

        final summaryLines = _describeHostEvents(hostEvents);
        report['hostEventCount'] = hostEvents.length;
        report['hostEventSummary'] = summaryLines;
        report['interactions'] = interactionLog;
        if (runtimeModelReport != null) {
          report['runtimeReportedModel'] = runtimeModelReport;
        }

        // 输出白名单 + 脱敏：最终 status/failures 在全部 check 与清理检查之后统一计算，
        // 禁止失败状态输出 passed。
        final rules = _redactionRules(
          root: root,
          dataDir: dataDir,
          logsDir: logsDir,
          repositoryPath: Directory.current.path,
          evidenceDir: env.evidenceDir,
        );
        final redacted =
            redactJsonValue(report, rules) as Map<String, Object?>;
        final userHome =
            Platform.environment['USERPROFILE'] ??
            Platform.environment['HOME'] ??
            '';
        final userName = Platform.environment['USERNAME'] ?? '';
        final evidenceDirForCheck = env.evidenceDir?.trim() ?? '';
        final leaks = findReportLeaks(
          redacted,
          forbiddenSubstrings: <String>[
            userHome,
            root.path,
            dataDir.path,
            logsDir.path,
            Directory.current.path,
            evidenceDirForCheck,
            env.apiKey,
            if (userName.length >= 5) userName,
          ],
          forbiddenPatterns: <RegExp>[
            RegExp(r'[A-Za-z]:[\\/]+Users[\\/]+', caseSensitive: false),
            RegExp(r'/(?:Users|home)/[A-Za-z0-9._-]+'),
            RegExp(r'sk-[A-Za-z0-9]{16,}'),
          ],
        );
        if (leaks.isNotEmpty) {
          cleanupFailures.add('报告脱敏检查发现敏感内容字段：${leaks.join(', ')}');
        }
        final stepChecks = <String, bool>{
          for (final name in _stepNames) name: stepOk(name),
          'finally_cleanup': cleanupFailures.isEmpty,
        };
        final finalStatus = evaluateFinalStatus(
          stepChecks: stepChecks,
          failures: failures,
          cleanupFailures: cleanupFailures,
        );
        redacted['status'] = finalStatus.status;
        redacted['failures'] = finalStatus.failures
            .map((item) => redactText(item, rules))
            .toList();
        redacted['cleanupFailures'] = cleanupFailures
            .map((item) => redactText(item, rules))
            .toList();
        redacted['stepChecks'] = finalStatus.stepChecks;
        redacted['failedSteps'] = finalStatus.failedSteps;
        redacted['redaction'] =
            '占位符替换（<USER_HOME>/<REPO>/<ACCEPTANCE_ROOT>/<TEMP>/<EVIDENCE_DIR>）；'
            '不写原始书名/章节名/模型输出/异常文本';
        redacted['finishedAt'] = DateTime.now().toIso8601String();

        var reportWriteFailed = false;
        try {
          reportFile.writeAsStringSync(
            const JsonEncoder.withIndent('  ').convert(redacted),
          );
          eventsSummaryFile.writeAsStringSync('${summaryLines.join('\n')}\n');
          final evidenceDir = env.evidenceDir;
          if (evidenceDir != null && evidenceDir.trim().isNotEmpty) {
            final target = Directory(evidenceDir)..createSync(recursive: true);
            reportFile.copySync(_p(target.path, 'real-acceptance-report.json'));
            eventsSummaryFile.copySync(
              _p(target.path, 'host-events-summary.txt'),
            );
          }
        } catch (_) {
          reportWriteFailed = true;
        }
        failures.addAll(cleanupFailures.map((item) => '[finally] $item'));
        if (reportWriteFailed) {
          failures.add('[finally] 报告写入失败');
        }
      }

      expect(failures, isEmpty, reason: failures.join(' | '));
    },
    timeout: const Timeout(Duration(minutes: 45)),
    skip: _enabled
        ? false
        : '需设置 LEGADO_REAL_ACCEPTANCE=1（真实官方 DeepSeek 模型 + 内嵌 Agent，默认不运行、不联网）',
  );
}

// ---------------------------------------------------------------------------
// 环境与辅助
// ---------------------------------------------------------------------------

class _RealEnv {
  _RealEnv({
    required this.apiKey,
    required this.model,
    required this.provider,
    required this.baseURL,
    required this.evidenceDir,
  });

  /// 仅来自进程环境变量 `LEGADO_REAL_API_KEY`，仅存在于本测试进程内存，
  /// 绝不写入磁盘/日志/证据/命令行。
  final String apiKey;
  final String model;
  final String provider;
  final String? baseURL;
  final String? evidenceDir;

  static _RealEnv load() {
    final env = Platform.environment;
    String optional(String key, String fallback) {
      final value = env[key]?.trim();
      return (value == null || value.isEmpty) ? fallback : value;
    }

    final baseRaw = env['LEGADO_REAL_BASE_URL']?.trim();
    return _RealEnv(
      // 只接受进程环境变量显式注入；缺失时为空并在 main 中明确报错，不读取任何本机凭据文件/不回退。
      apiKey: env['LEGADO_REAL_API_KEY']?.trim() ?? '',
      model: optional('LEGADO_REAL_MODEL', AgentModelConfig.defaultModel),
      provider: optional(
        'LEGADO_REAL_PROVIDER',
        AgentModelConfig.defaultProvider,
      ),
      baseURL: (baseRaw == null || baseRaw.isEmpty) ? null : baseRaw,
      evidenceDir: env['LEGADO_REAL_ACCEPTANCE_EVIDENCE_DIR']?.trim(),
    );
  }
}

/// 只读内存模型凭据存储：真实 Key 只存在于测试进程内存与 dsh 子进程 env，
/// 不落盘（`write`/`delete` 直接拒绝），配置只保存非敏感字段。
class _MemoryCredentialsStore implements ModelCredentialsStore {
  _MemoryCredentialsStore(Map<String, String> seed)
    : _entries = <String, ModelCredentialEntry>{
        for (final entry in seed.entries)
          entry.key: ModelCredentialEntry(
            value: entry.value,
            updatedAt: DateTime.now().toUtc(),
          ),
      };

  final Map<String, ModelCredentialEntry> _entries;

  int get writeAttempts => _writeAttempts;
  int _writeAttempts = 0;

  @override
  Future<ModelCredentialEntry?> read(String credentialRef) async =>
      _entries[credentialRef];

  @override
  Future<void> write(
    String credentialRef,
    String value, {
    DateTime? now,
  }) async {
    _writeAttempts += 1;
    throw UnsupportedError(
      'read-only in-memory credentials store: refusing to persist credential $credentialRef',
    );
  }

  @override
  Future<void> delete(String credentialRef) async {
    _writeAttempts += 1;
    throw UnsupportedError(
      'read-only in-memory credentials store: refusing to delete credential $credentialRef',
    );
  }

  @override
  Future<void> close() async {}
}

Directory _realRoot() {
  final temp =
      Platform.environment['TEMP'] ??
      Platform.environment['TMP'] ??
      Directory.systemTemp.path;
  return Directory(
    '$temp${Platform.pathSeparator}legado-wave7${Platform.pathSeparator}real',
  );
}

const String _placeholderAcceptanceRoot = '<ACCEPTANCE_ROOT>';
const String _placeholderUserHome = '<USER_HOME>';
const String _placeholderRepo = '<REPO>';
const String _placeholderTemp = '<TEMP>';
const String _placeholderEvidenceDir = '<EVIDENCE_DIR>';

/// 报告脱敏规则：把本机绝对路径前缀替换为占位符（含 `/` 与 `\` 分隔变体）；
/// 报告不写本地用户名、绝对路径，也不写原始书目/章节名/模型输出/异常文本。
List<RedactionRule> _redactionRules({
  required Directory root,
  required Directory dataDir,
  required Directory logsDir,
  required String repositoryPath,
  required String? evidenceDir,
}) {
  final rules = <RedactionRule>[];
  void addPath(String path, String placeholder) {
    final trimmed = path.trim();
    if (trimmed.isEmpty) return;
    final withoutTrailing = trimmed.replaceAll(RegExp(r'[\\/]+$'), '');
    if (withoutTrailing.isEmpty) return;
    rules.add(RedactionRule(from: withoutTrailing, to: placeholder));
    if (Platform.pathSeparator == r'\') {
      rules.add(
        RedactionRule(
          from: withoutTrailing.replaceAll(r'\', '/'),
          to: placeholder,
        ),
      );
    }
  }

  addPath(root.path, _placeholderAcceptanceRoot);
  addPath(dataDir.path, '$_placeholderAcceptanceRoot/data');
  addPath(logsDir.path, '$_placeholderAcceptanceRoot/logs');
  addPath(repositoryPath, _placeholderRepo);
  final userHome =
      Platform.environment['USERPROFILE'] ?? Platform.environment['HOME'] ?? '';
  addPath(userHome, _placeholderUserHome);
  final temp =
      Platform.environment['TEMP'] ?? Platform.environment['TMP'] ?? '';
  addPath(temp, _placeholderTemp);
  final evidence = evidenceDir?.trim() ?? '';
  if (evidence.isNotEmpty) addPath(evidence, _placeholderEvidenceDir);
  return rules;
}

/// 把 `SessionContextResolved` 事件映射为纯判定输入（白名单字段）。
List<ContextResolvedEvidence> _resolvedEvidence(
  List<AgentHostEvent> events,
) => events
    .whereType<SessionContextResolved>()
    .map(
      (event) => ContextResolvedEvidence(
        sessionId: event.sessionId,
        provider: event.provider,
        model: event.model,
        contextWindow: event.contextWindow,
      ),
    )
    .toList(growable: false);

String _buildSourcePrompt(String baseUrl) =>
    '''
你是 Legado 书源编写助手。请为下面这个本地测试站点创建一个 Legado 书源，并调试到验证通过（verified=true）。

站点根地址：$baseUrl
搜索 URL 模板：$baseUrl/search?q={{key}}&page={{page}}（关键词参数为 {{key}}，页码为 {{page}}）

页面结构（HTML）：
1) 搜索页 $baseUrl/search?q=我的&page=1
   - 结果列表：div.book-list 内的多个 div.book-item
   - 每个结果：<h3><a href="/book/1.html">书名</a></h3>、<span class="author">作者</span>、<span class="intro">简介</span>
2) 详情页 $baseUrl/book/1.html
   - 容器 div#info：<h1>书名</h1>、<p class="author">作者</p>、<p class="intro">简介</p>、<a class="toc" href="/book/1/toc.html">目录</a>
3) 目录页 $baseUrl/book/1/toc.html
   - ul.chapter-list 内的 li.chapter，每个 li 内 <a href="/book/1/1.html">章节名</a>
4) 正文页 $baseUrl/book/1/1.html
   - div#content 内的多个 <p> 段落

可用工具：
- mcp__legado__save_source：参数 source（书源 JSON 字符串）、format="json"
- mcp__legado__debug_source：参数 draftId、timeoutSec=60，返回 verified 与各阶段 stages
- mcp__legado__list_drafts：列出草案及其状态

要求：
1. bookSourceUrl 使用站点根地址（$baseUrl），书源名称自拟。
2. 规则使用 @css: 选择器语法，例如列表项 @css:.book-item@html、书名 @css:h3 a@text、链接 @css:h3 a@href、正文 @css:#content@text。
3. 先 save_source 保存，再 debug_source 调试；若 verified 不为 true，根据 stages 的失败信息修正规则并重新保存/调试，直到 verified=true。
4. 最后用 list_drafts 确认该草案状态为 verified，并在回复中用一行说明 draftId 与 verified 结果。
''';

String _buildFixPrompt({
  required String baseUrl,
  required String? draftId,
  required String stagesSummary,
  required String lastError,
}) =>
    '''
上一次书源草案${draftId == null ? '' : '（$draftId）'}验证未通过：stages=[$stagesSummary]，lastError=$lastError。

请根据上面的失败信息修正规则，重新调用 mcp__legado__save_source 保存书源（站点根地址 $baseUrl，搜索模板 $baseUrl/search?q={{key}}&page={{page}}），再用 mcp__legado__debug_source 调试到 verified=true，最后用 mcp__legado__list_drafts 确认，并在回复中报告新的 draftId 与 verified 结果。
''';

List<String> _assistantTexts(List<AgentHostEvent> events, String sessionId) =>
    events
        .whereType<AssistantMessage>()
        .where((event) => event.sessionId == sessionId)
        .map((event) => event.text)
        .where((text) => text.trim().isNotEmpty)
        .toList();

String? _extractDraftId(List<ToolResultReceived> results) {
  final pattern = RegExp(r'"draftId"\s*:\s*"([^"]+)"');
  for (final result in results.reversed) {
    final match = pattern.firstMatch(result.textPreview);
    if (match != null) return match.group(1);
  }
  return null;
}

String _p(String a, String b) => '$a${Platform.pathSeparator}$b';

int _countOccurrences(String text, String pattern) {
  if (pattern.isEmpty) return 0;
  var count = 0;
  var index = text.indexOf(pattern);
  while (index >= 0) {
    count += 1;
    index = text.indexOf(pattern, index + pattern.length);
  }
  return count;
}

Future<bool> _canBind(int port) async {
  try {
    final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, port);
    await socket.close();
    return true;
  } on SocketException {
    return false;
  }
}

int _dirSize(Directory dir) {
  if (!dir.existsSync()) return 0;
  var total = 0;
  for (final entity in dir.listSync(recursive: true, followLinks: false)) {
    if (entity is File) {
      try {
        total += entity.lengthSync();
      } catch (_) {}
    }
  }
  return total;
}

Future<void> _settleTurn(AgentChatController chat, Duration timeout) async {
  final deadline = DateTime.now().add(timeout);
  while (chat.turnRunning && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  await Future<void>.delayed(const Duration(milliseconds: 300));
}

Future<SessionTurnEnded> _waitTurnEnded({
  required List<AgentHostEvent> events,
  required String sessionId,
  required int afterCount,
  required AgentChatController chat,
  required List<String> interactionLog,
  Duration timeout = _turnTimeout,
}) async {
  final deadline = DateTime.now().add(timeout);
  final answeredApprovals = <String>{};
  final answeredQuestions = <String>{};
  while (true) {
    final ended = events
        .whereType<SessionTurnEnded>()
        .where((event) => event.sessionId == sessionId)
        .toList();
    if (ended.length > afterCount) return ended[afterCount];

    for (final pending in List<PendingApproval>.from(chat.pendingApprovals)) {
      final key = pending.requestId.toString();
      if (answeredApprovals.contains(key)) continue;
      answeredApprovals.add(key);
      // 补充指令：仅允许本测试本地回环 fixture 的声明式书源工具动作；
      // 其他任何审批请求一律拒绝，绝不自动允许（覆盖默认 allowed-once）。
      interactionLog.add(
        'approval requested: tool=${pending.toolName} → rejected (never auto-allowed)',
      );
      await chat.respondApproval(pending, ApprovalDecision.rejected);
    }
    for (final pending in List<PendingQuestion>.from(chat.pendingQuestions)) {
      final key = pending.requestId.toString();
      if (answeredQuestions.contains(key)) continue;
      answeredQuestions.add(key);
      interactionLog.add(
        'question asked: ${pending.questions.length} question(s) → cancelled',
      );
      await chat.answerQuestion(pending, QuestionAnswer.cancelled());
    }

    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException(
        '等待回合结束超时（session=$sessionId，已有 ${ended.length} 个 SessionTurnEnded，'
        'chatErrorTextLength=${(chat.errorText ?? '').length}）',
      );
    }
    await Future<void>.delayed(const Duration(milliseconds: 150));
  }
}

List<String> _describeHostEvents(List<AgentHostEvent> events) {
  final lines = <String>[];
  for (var i = 0; i < events.length; i += 1) {
    final event = events[i];
    final buffer = StringBuffer('#${i + 1} ${event.runtimeType}');
    if (event is AgentHostStarted) {
      buffer.write(
        ' server=${event.info.serverName} version=${event.info.serverVersion} '
        'initMs=${event.info.initializeElapsed.inMilliseconds} pid=${event.info.process.processId} '
        'source=${event.info.process.source.name}',
      );
    } else if (event is AgentHostExited) {
      final tail = event.stderrTail ?? '';
      buffer.write(
        ' exitCode=${event.exitCode} expected=${event.expected} '
        'hasStderrTail=${tail.isNotEmpty} stderrTailLength=${tail.length}',
      );
    } else if (event is AgentHostProtocolError) {
      buffer.write(
        ' code=${event.code.name} method=${event.method} messageLength=${event.message.length}',
      );
    } else if (event is SessionTurnStarted) {
      buffer.write(' session=${event.sessionId} turn=${event.turn}');
    } else if (event is SessionTurnEnded) {
      final message = event.errorMessage ?? '';
      buffer.write(
        ' session=${event.sessionId} turn=${event.turn} kind=${event.kind.name} raw=${event.rawKind} '
        'code=${event.errorCode} hasErrorMessage=${message.isNotEmpty} errorMessageLength=${message.length}',
      );
    } else if (event is SessionStatusChanged) {
      buffer.write(
        ' session=${event.sessionId} status=${event.status.name} raw=${event.rawStatus}',
      );
    } else if (event is SessionContextResolved) {
      buffer.write(
        ' session=${event.sessionId} provider=${event.provider} model=${event.model} contextWindow=${event.contextWindow}',
      );
    } else if (event is AssistantMessage) {
      buffer.write(
        ' session=${event.sessionId} turn=${event.turn} step=${event.step} '
        'textLength=${event.text.trim().length} '
        'toolCallNames=[${event.toolCalls.map((call) => call.name).join(', ')}]',
      );
    } else if (event is ToolCallStarted) {
      buffer.write(
        ' session=${event.sessionId} call=${event.callId} name=${event.toolName} '
        'argumentsLength=${event.argumentsPreview.length}',
      );
    } else if (event is ToolResultReceived) {
      buffer.write(
        ' session=${event.sessionId} call=${event.callId} isError=${event.isError} '
        'textLength=${event.textPreview.length}',
      );
    } else if (event is ApprovalRequested) {
      buffer.write(
        ' session=${event.sessionId} tool=${event.toolName} reasonLength=${event.reason.length}',
      );
    } else if (event is ApprovalResolved) {
      buffer.write(' session=${event.sessionId} outcome=${event.outcome.name}');
    } else if (event is QuestionAsked) {
      buffer.write(
        ' session=${event.sessionId} questions=${event.questions.length}',
      );
    } else if (event is QuestionAnswered) {
      buffer.write(' session=${event.sessionId} cancelled=${event.cancelled}');
    }
    lines.add(buffer.toString());
  }
  return lines;
}
