/// 7K 验收 harness：真实官方 dsh runtime + 真实 App 内嵌链路 + 本地模型 stub。
///
/// 默认 **跳过**；仅当环境变量 `LEGADO_ACCEPTANCE=1` 时运行。运行时会：
/// 1. 在 `%TEMP%\legado-wave7\k\` 隔离目录内真实下载并校验 PyPI wheel（约 87MB，需联网到
///    files.pythonhosted.org）；
/// 2. 用 `AppRuntime` + `AgentIntegrationController`（与 `lib/main.dart` 相同接线）启动内嵌
///    dsh runtime，模型指向本地回环的脚本化 stub（`scripts/dsh/stub-model-server.mjs`），
///    使用假 API Key；
/// 3. 通过真实 MCP 工具完成 保存草案 → 调试验证 → 列草案 → 最终文本；
/// 4. 走 App 确认入口 `AgentIntegrationController.confirmDraft` 入库，并用 `SourceParser`
///    验证 搜索→详情→目录→正文；
/// 5. `stopAndRestart` 后验证书源 / 草案 / 会话持久化与 `openSession` 契约，再发一轮文本回合；
/// 6. `close()` 后检查子进程与端口残留、假 Key 落盘位置、磁盘体积；
/// 7. 把结构化报告与事件摘要写到 `%TEMP%\legado-wave7\k\logs\`；若设置了
///    `LEGADO_ACCEPTANCE_EVIDENCE_DIR`，同时复制一份小体积证据到该目录。
///
/// 不访问真实大模型、不使用真实 API Key；不触碰 `%APPDATA%` 下的真实 `agent_store`。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/app/app_runtime.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/services/app_services.dart';
import 'package:legado_cross/features/reader/application/agent_chat_controller.dart';
import 'package:legado_cross/features/reader/application/agent_integration_controller.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/services/agent/source_draft_service.dart';
import 'package:legado_cross/services/debug_ws/debug_ws_config.dart';
import 'package:legado_cross/services/mcp/mcp_config.dart';
import 'package:legado_cross/services/agent_host/agent_host.dart';

import '../fixtures/agent_loopback/loopback_site.dart';
import '../services/mcp/mcp_test_support.dart';

const String _fakeApiKey = 'sk-local-stub-wave7k-0001';

final bool _enabled = Platform.environment['LEGADO_ACCEPTANCE'] == '1';

const AppServicesConfig _acceptanceConfig = AppServicesConfig(
  checkerSearchKeyword: '我的',
  checkerPerSourceTimeout: Duration(seconds: 20),
);

const Duration _turnTimeout = Duration(minutes: 5);
const Duration _startTimeout = Duration(minutes: 8);
const Duration _installTimeout = Duration(minutes: 20);

const String _finalAssistantText = '书源已完成验证，请在本机 App 确认保存';

void main() {
  test(
    '7K 内嵌 Agent 验收：真实 runtime + 本地模型 stub 的 MCP/草案/确认/持久化闭环',
    () async {
      final root = _acceptanceRoot();
      final reuseInstall = Platform.environment['LEGADO_ACCEPTANCE_REUSE'] == '1';
      if (root.existsSync() && !reuseInstall) root.deleteSync(recursive: true);
      final dataDir = Directory(_p(root.path, 'data'))..createSync(recursive: true);
      final logsDir = Directory(_p(root.path, 'logs'))..createSync(recursive: true);
      final report = <String, Object?>{};
      final reportFile = File(_p(logsDir.path, 'acceptance-report.json'));
      final eventsSummaryFile = File(_p(logsDir.path, 'host-events-summary.txt'));

      LoopbackSite? site;
      _ModelStub? stub;
      AppRuntime? runtime;
      AgentIntegrationController? controller;
      AgentChatController? chat;
      McpTestHttpClient? mcpClient;
      StreamSubscription<AgentHostEvent>? hostSub;
      final hostEvents = <AgentHostEvent>[];
      final interactionLog = <String>[];
      var passed = false;

      try {
        final manifestFile = File(_p(Directory.current.path, 'assets/dsh/runtime-manifest.json'));
        final manifest = AgentRuntimeManifest.parse(manifestFile.readAsStringSync());
        report['environment'] = <String, Object?>{
          'date': DateTime.now().toIso8601String(),
          'os': Platform.operatingSystem,
          'osVersion': Platform.operatingSystemVersion,
          'dart': Platform.version,
          'root': root.path,
          'manifest': <String, Object?>{
            'distributionVersion': manifest.distributionVersion,
            'runtimeVersion': manifest.runtimeVersion,
            'platform': manifest.platform,
            'arch': manifest.arch,
            'artifactFileName': manifest.artifact.fileName,
            'artifactSizeBytes': manifest.artifact.sizeBytes,
            'artifactSha256': manifest.artifact.sha256,
            'entryPath': manifest.entry.path,
            'entrySizeBytes': manifest.entry.sizeBytes,
            'entrySha256': manifest.entry.sha256,
            'unpackedTotalBytes': manifest.unpackedTotalBytes,
            'unpackedFileCount': manifest.unpackedFileCount,
          },
        };

        // ------------------------------------------------------------------
        // 准备：本地回环源站 + 脚本化模型 stub
        // ------------------------------------------------------------------
        site = await LoopbackSite.start();
        final sourceJson = site.sourceJson();
        final stubScript = _p(_p(Directory.current.parent.parent.path, 'scripts'), 'dsh/stub-model-server.mjs');
        expect(File(stubScript).existsSync(), isTrue, reason: '未找到模型 stub 脚本：$stubScript');
        stub = await _ModelStub.start(
          root: root,
          scriptPath: stubScript,
          steps: <Map<String, Object?>>[
            <String, Object?>{
              'kind': 'tool',
              'name': 'mcp__legado__save_source',
              'input': <String, Object?>{'source': jsonEncode(sourceJson), 'format': 'json'},
            },
            <String, Object?>{
              'kind': 'tool',
              'name': 'mcp__legado__debug_source',
              'input': <String, Object?>{'draftId': '{{DRAFT_ID}}', 'timeoutSec': 60},
            },
            <String, Object?>{
              'kind': 'tool',
              'name': 'mcp__legado__list_drafts',
              'input': <String, Object?>{},
            },
            <String, Object?>{'kind': 'text', 'text': _finalAssistantText},
            <String, Object?>{'kind': 'text', 'text': '会话已恢复，书源可用。'},
            <String, Object?>{'kind': 'text', 'text': 'OK'},
          ],
        );
        report['stub'] = <String, Object?>{
          'script': stubScript,
          'port': stub.port,
          'baseUrl': stub.baseUrl,
          'scenario': stub.scenarioPath,
          'log': stub.logPath,
        };
        report['site'] = <String, Object?>{'baseUrl': site.baseUrl, 'sourceUrl': site.sourceUrl};

        // ------------------------------------------------------------------
        // 步骤 1：真实下载 + 校验 runtime
        // ------------------------------------------------------------------
        runtime = await AppRuntime.create(
          dataDirectory: dataDir.path,
          config: _acceptanceConfig,
          runtimeManifest: manifest,
        );
        final installer = runtime.runtimeInstaller;
        final locator = runtime.runtimeLocator;
        expect(installer, isNotNull, reason: 'AppRuntime 未创建 runtimeInstaller（缺少 manifest）');
        expect(locator, isNotNull, reason: 'AppRuntime 未创建 runtimeLocator（缺少 manifest）');

        final phases = <String>[];
        final progressSamples = <Map<String, Object?>>[];
        final installWatch = Stopwatch()..start();
        var reusedExistingInstall = false;
        final preResolved = await locator!.locate();
        if (preResolved != null && preResolved.verification == AgentRuntimeVerification.verified) {
          // 仅当显式设置 LEGADO_ACCEPTANCE_REUSE=1 保留目录时才会命中：复用已校验安装
          reusedExistingInstall = true;
        } else {
          await installer!.install(
            manifest,
            onProgress: (progress) {
              final label = progress.phase.name;
              if (phases.isEmpty || phases.last != label) {
                phases.add(label);
                progressSamples.add(<String, Object?>{
                  'phase': label,
                  'receivedBytes': progress.receivedBytes,
                  'totalBytes': progress.totalBytes,
                  'message': progress.message,
                });
              }
            },
          ).timeout(_installTimeout);
        }
        installWatch.stop();

        final resolved = await locator.locate();
        expect(resolved, isNotNull, reason: 'locate() 在安装后仍返回 null');
        expect(resolved!.source, AgentRuntimeSource.downloaded);
        expect(resolved.verification, AgentRuntimeVerification.verified);
        expect(resolved.version, manifest.runtimeVersion);
        expect(resolved.distributionVersion, manifest.distributionVersion);
        final exeFile = File(resolved.executablePath);
        expect(exeFile.existsSync(), isTrue, reason: 'runtime 可执行文件不存在：${resolved.executablePath}');
        final exeSize = exeFile.lengthSync();
        expect(exeSize, manifest.entry.sizeBytes, reason: 'runtime 可执行文件大小与 manifest 不一致');
        final exeSha = await _sha256OfFile(exeFile);
        expect(exeSha, manifest.entry.sha256, reason: 'runtime 可执行文件 SHA-256 与 manifest 不一致');

        final downloadsDir = Directory(runtime.agentHostLayout.downloadsDirectory);
        final downloadFiles = downloadsDir.existsSync()
            ? downloadsDir.listSync().whereType<File>().map((f) => <String, Object?>{
                  'name': _basename(f.path),
                  'sizeBytes': f.lengthSync(),
                }).toList()
            : const <Map<String, Object?>>[];
        final wheelSha = <String, String>{};
        for (final file in downloadsDir.existsSync() ? downloadsDir.listSync().whereType<File>() : const <File>[]) {
          if (file.path.endsWith('.whl')) wheelSha[_basename(file.path)] = await _sha256OfFile(file);
        }

        report['step1_runtime_install'] = <String, Object?>{
          'ok': true,
          'reusedExistingInstall': reusedExistingInstall,
          'installElapsedMs': installWatch.elapsedMilliseconds,
          'phases': phases,
          'progressSamples': progressSamples,
          'resolved': <String, Object?>{
            'source': resolved.source.name,
            'verification': resolved.verification.name,
            'version': resolved.version,
            'distributionVersion': resolved.distributionVersion,
            'executablePath': resolved.executablePath,
            'executableSizeBytes': exeSize,
            'executableSha256': exeSha,
          },
          'downloadsDir': downloadsDir.path,
          'downloadFiles': downloadFiles,
          'wheelSha256': wheelSha,
          'runtimeDir': runtime.agentHostLayout.runtimeDirectory(
            manifest.platform,
            manifest.arch,
            manifest.runtimeVersion,
          ),
        };

        // ------------------------------------------------------------------
        // 步骤 2：内嵌启动真实链路（与 lib/main.dart 相同的 App 接线）
        // ------------------------------------------------------------------
        // 先订阅事件流：controller.init() 可能恢复持久化的 embedded 模式并直接启动宿主
        hostSub = runtime.embeddedAgentHost.events.listen(hostEvents.add);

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
          modelCredentialsStore: runtime.modelCredentialsStore,
          agentHostLayout: runtime.agentHostLayout,
        );
        await controller.init();
        chat = controller.ensureChatController();
        await chat.initialize();

        // 模型配置：指向本地 stub 的 baseURL + 假 Key（走真实 AgentChatController 保存路径）
        final configError = await chat.applyModelConfig(
          AgentModelConfig(baseURL: stub.baseUrl),
          newApiKey: _fakeApiKey,
        );
        expect(configError, isNull, reason: '保存模型配置失败：$configError');

        // 若 init() 已按持久化配置启动，则先停掉，确保本次用新 stub baseURL 的启动路径被实测
        if (runtime.embeddedAgentHost.state == AgentHostState.ready) {
          await controller.setMode(AgentMode.off).timeout(_startTimeout);
        }

        // 本地服务用系统分配的临时端口，避免与正在运行的 App 抢占 1236/1235
        runtime.host.updateConfigs(
          mcpConfig: McpServerConfig(port: 0, token: runtime.credentials.current.mcpToken),
          debugWsConfig: const DebugWsConfig(port: 0, tokenRequired: false),
        );

        final startWatch = Stopwatch()..start();
        await controller.setMode(AgentMode.embedded).timeout(_startTimeout);
        // 事件经广播流的多个微任务跳送达，可能晚于 setMode 返回；等待 Started 事件到达。
        final eventWait = Stopwatch()..start();
        while (hostEvents.whereType<AgentHostStarted>().isEmpty &&
            eventWait.elapsedMilliseconds < 5000) {
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }
        startWatch.stop();
        expect(
          controller.embeddedError,
          isNull,
          reason: '内嵌启动失败：${controller.embeddedError}',
        );
        expect(controller.embeddedReady, isTrue, reason: '内嵌 host 未就绪（state=${controller.embeddedHostState}）');
        expect(controller.embeddedHostState, AgentHostState.ready);

        final startedEvents = hostEvents.whereType<AgentHostStarted>().toList();
        expect(startedEvents, isNotEmpty, reason: '未收到 AgentHostStarted 事件');
        final startInfo = startedEvents.last.info;
        final mcpPort = runtime.host.mcpPort;
        expect(mcpPort, greaterThan(0), reason: 'MCP 端口未就绪');
        final debugWsPortRaw = runtime.host.debugWsPort;
        expect(debugWsPortRaw, isNotNull, reason: '调试 WS 端口未就绪');
        final debugWsPort = debugWsPortRaw!;
        expect(debugWsPort, greaterThan(0), reason: '调试 WS 端口必须为正数');

        final patchFile = File(runtime.agentHostLayout.defaultPatchFile);
        expect(patchFile.existsSync(), isTrue, reason: 'patch 文件未生成：${patchFile.path}');
        final patchText = patchFile.readAsStringSync();
        final mcpEndpoint = 'http://127.0.0.1:$mcpPort${runtime.host.mcpConfig.path}';
        expect(patchText, contains('mcp-legado'), reason: 'patch 文件缺少 mcp-legado');
        expect(patchText, contains('127.0.0.1:$mcpPort'), reason: 'patch 文件缺少实际 MCP 端点端口');
        expect(patchText, isNot(contains(_fakeApiKey)), reason: 'patch 文件不应包含 API Key');
        expect(patchText, isNot(contains('apiKey')), reason: 'patch 文件不应包含 apiKey 字段');

        report['step2_embedded_start'] = <String, Object?>{
          'ok': true,
          'setModeElapsedMs': startWatch.elapsedMilliseconds,
          'serverName': startInfo.serverName,
          'serverVersion': startInfo.serverVersion,
          'initializeElapsedMs': startInfo.initializeElapsed.inMilliseconds,
          'pid': startInfo.process.processId,
          'executablePath': startInfo.process.executablePath,
          'processSource': startInfo.process.source.name,
          'runtimeVersion': startInfo.process.runtimeVersion,
          'capabilities': <String, Object?>{
            'approvals': startInfo.capabilities.approvals,
            'userQuestions': startInfo.capabilities.userQuestions,
            'sessionResume': startInfo.capabilities.sessionResume,
          },
          'mcpPort': mcpPort,
          'mcpEndpoint': mcpEndpoint,
          'debugWsPort': debugWsPort,
          'patchFile': patchFile.path,
          'patchLength': patchText.length,
          'patchHasMcpLegado': true,
          'patchHasFakeKey': false,
          'modelConfig': <String, Object?>{
            'provider': AgentModelConfig.defaultProvider,
            'model': AgentModelConfig.defaultModel,
            'baseURL': stub.baseUrl,
            'credentialRef': AgentModelConfig.defaultCredentialRef,
            'apiKey': 'sk-local-stub-***（假值）',
          },
        };

        // ------------------------------------------------------------------
        // 步骤 3：stub 模型驱动回合 + 真实 MCP 工具调用
        // ------------------------------------------------------------------
        await chat.newSession();
        final sessionId = chat.currentSessionId;
        expect(sessionId, isNotNull, reason: 'newSession 失败：${chat.errorText}');
        final disabledReason = chat.sendDisabledReason;
        expect(disabledReason, isNull, reason: '无法发送消息：$disabledReason');
        final sendWatch = Stopwatch()..start();
        final sent = await chat.sendMessage('请用 legado 工具创建并验证书源，然后告诉我结果');
        expect(sent, isTrue, reason: 'sendMessage 返回 false：${chat.errorText}');
        final turn1End = await _waitTurnEnded(
          events: hostEvents,
          sessionId: sessionId!,
          afterCount: 0,
          chat: chat,
          interactionLog: interactionLog,
        );
        sendWatch.stop();
        expect(
          turn1End.kind,
          SessionTurnEndKind.completed,
          reason: '回合 1 未正常完成：kind=${turn1End.kind} code=${turn1End.errorCode} message=${turn1End.errorMessage}',
        );
        await _settleTurn(chat);

        final toolCalls = hostEvents
            .whereType<ToolCallStarted>()
            .where((event) => event.sessionId == sessionId)
            .toList();
        final toolNames = toolCalls.map((event) => event.toolName).toList();
        final assistantMessages = hostEvents
            .whereType<AssistantMessage>()
            .where((event) => event.sessionId == sessionId)
            .toList();
        final finalTexts = assistantMessages.map((event) => event.text).where((text) => text.trim().isNotEmpty).toList();
        final toolResults = hostEvents
            .whereType<ToolResultReceived>()
            .where((event) => event.sessionId == sessionId)
            .toList();

        expect(toolNames, contains('mcp__legado__save_source'), reason: '未观察到 save_source 工具调用：$toolNames');
        expect(toolNames, contains('mcp__legado__debug_source'), reason: '未观察到 debug_source 工具调用：$toolNames');
        expect(toolNames, contains('mcp__legado__list_drafts'), reason: '未观察到 list_drafts 工具调用：$toolNames');
        expect(
          toolResults.where((event) => event.isError).map((event) => event.textPreview).toList(),
          isEmpty,
          reason: '存在 isError=true 的工具结果',
        );
        expect(finalTexts, contains(_finalAssistantText), reason: '未收到期望的最终 assistant 文本：$finalTexts');

        // stub 侧日志：确认 MCP 返回（save_source 的 draftId、debug_source 的 verified/stages）确实回到模型
        final stubRequests = await stub.readLog();
        final stubToolResults = <Map<String, Object?>>[
          for (final entry in stubRequests)
            for (final result in (entry['toolResults'] as List? ?? const <Object?>[]))
              if (result is Map) Map<String, Object?>.from(result),
        ];
        final saveResult = stubToolResults.firstWhere(
          (result) => result['draftId'] is String,
          orElse: () => <String, Object?>{},
        );
        final draftId = saveResult['draftId'] as String?;
        expect(draftId, isNotNull, reason: 'stub 未从 save_source 的 tool_result 中解析到 draftId');
        final debugResult = stubToolResults.firstWhere(
          (result) => result['verified'] is bool,
          orElse: () => <String, Object?>{},
        );
        expect(debugResult['verified'], isTrue, reason: 'debug_source 的 tool_result 未包含 verified=true：$debugResult');
        final debugStages = (debugResult['stages'] as List? ?? const <Object?>[])
            .whereType<Map>()
            .map((stage) => Map<String, Object?>.from(stage))
            .toList();
        expect(debugStages, isNotEmpty, reason: 'debug_source 的 tool_result 未包含 stages');
        expect(debugStages.every((stage) => stage['ok'] == true), isTrue, reason: 'debug_source 存在未通过阶段：$debugStages');

        report['step3_stub_turn'] = <String, Object?>{
          'ok': true,
          'sessionId': sessionId,
          'turnElapsedMs': sendWatch.elapsedMilliseconds,
          'turnEnd': <String, Object?>{
            'kind': turn1End.kind.name,
            'rawKind': turn1End.rawKind,
            'errorCode': turn1End.errorCode,
            'errorMessage': turn1End.errorMessage,
          },
          'toolCallNames': toolNames,
          'toolResults': toolResults
              .map((event) => <String, Object?>{
                    'callId': event.callId,
                    'isError': event.isError,
                    'textPreview': _truncate(event.textPreview, 300),
                  })
              .toList(),
          'assistantTexts': finalTexts,
          'interactions': List<String>.from(interactionLog),
          'draftId': draftId,
          'debugSourceResult': debugResult,
          'stubRequestCount': stubRequests.length,
          'stubRequestSummaries': stubRequests
              .map((entry) => <String, Object?>{
                    'request': entry['request'],
                    'model': entry['model'],
                    'hasCredential': entry['hasCredential'],
                    'messageCount': entry['messageCount'],
                    'toolCount': entry['toolCount'],
                    'legadoToolNames': entry['toolNames'],
                    'hasToolResult': entry['hasToolResult'],
                    'stepKind': entry['stepKind'],
                    'toolName': entry['toolName'],
                    'toolUseId': entry['toolUseId'],
                    'reply': entry['reply'],
                  })
              .toList(),
        };

        // ------------------------------------------------------------------
        // 步骤 4：App 侧确认 + 阅读器闭环
        // ------------------------------------------------------------------
        await controller.refreshDrafts();
        final draftBefore = controller.drafts.where((draft) => draft.id == draftId).toList();
        expect(draftBefore, hasLength(1), reason: 'App 草案列表未找到 $draftId：${controller.drafts.map((d) => d.id).toList()}');
        final draft = draftBefore.single;
        expect(draft.status, DraftStatus.verified, reason: '草案确认前状态应为 verified，实际 ${draft.status}');
        expect(draft.verification?.verified, isTrue, reason: '草案验证快照未通过');
        final stageSnapshots = draft.verification!.stages.map((stage) => stage.toJson()).toList();
        expect(stageSnapshots.every((stage) => stage['ok'] == true), isTrue, reason: '草案验证存在失败阶段：$stageSnapshots');
        expect(await runtime.services.repository.getByUrl(site.sourceUrl), isNull, reason: '确认前正式书源不应存在');

        await controller.confirmDraft(draft);
        expect(controller.actionError, isNull, reason: '确认草案失败：${controller.actionError}');
        expect(controller.lastSuccessMessage, isNotNull, reason: '确认草案后无成功提示');
        expect(reloadCount, greaterThanOrEqualTo(1), reason: '确认草案后未触发 onSourcesChanged');

        final saved = await runtime.services.repository.getByUrl(site.sourceUrl);
        expect(saved, isNotNull, reason: '确认后正式书源未入库');
        expect(saved!.bookSourceName, contains('修复'));
        final draftAfter = await runtime.draftService.get(draftId!);
        expect(draftAfter, isNotNull);
        expect(draftAfter!.status, DraftStatus.applied, reason: '确认后草案状态应为 applied，实际 ${draftAfter.status}');
        expect(draftAfter.applied, isTrue);

        // 真实阅读链路（SourceParser）取非空内容
        final parser = runtime.services.parser;
        final searchResults = await parser.search(saved, '我的');
        expect(searchResults, isNotEmpty, reason: '搜索无结果');
        final first = searchResults.first;
        final info = await parser.bookInfo(saved, first.bookUrl);
        expect(info.name, isNotEmpty, reason: '详情页书名为空');
        final toc = await parser.toc(saved, info.tocUrl);
        expect(toc.chapters, isNotEmpty, reason: '目录为空');
        final content = await parser.content(saved, toc.chapters.first.url);
        expect(content.content.trim(), isNotEmpty, reason: '正文为空');
        expect(content.content.length, greaterThan(120), reason: '正文过短：${content.content.length}');

        // MCP list_sources 侧验证（独立 HTTP 客户端，真实 token 鉴权）
        mcpClient = McpTestHttpClient(mcpPort);
        final mcp = _McpToolClient(mcpClient, runtime.credentials.current.mcpToken);
        final listSources = await mcp.callTool('list_sources');
        final listSourcesText = _McpToolClient.textOf(listSources);
        expect(listSourcesText, contains(saved.bookSourceName), reason: 'MCP list_sources 未包含已确认书源');

        report['step4_confirm_and_reader'] = <String, Object?>{
          'ok': true,
          'draftId': draftId,
          'draftRevisionBeforeConfirm': draft.revision,
          'draftStatusBeforeConfirm': draft.status.name,
          'verificationStages': stageSnapshots,
          'confirmMessage': controller.lastSuccessMessage,
          'reloadCount': reloadCount,
          'savedBookSourceName': saved.bookSourceName,
          'savedBookSourceUrl': saved.bookSourceUrl,
          'draftStatusAfterConfirm': draftAfter.status.name,
          'draftApplied': draftAfter.applied,
          'reader': <String, Object?>{
            'searchCount': searchResults.length,
            'firstBookName': first.name,
            'firstBookUrl': first.bookUrl,
            'infoName': info.name,
            'tocUrl': info.tocUrl,
            'chapterCount': toc.chapters.length,
            'firstChapterTitle': toc.chapters.first.title,
            'contentLength': content.content.length,
          },
          'mcpListSourcesContainsSaved': true,
        };

        // ------------------------------------------------------------------
        // 步骤 5：stopAndRestart + 持久化 + resume 契约 + 第二轮文本回合
        // ------------------------------------------------------------------
        final startedBefore = hostEvents.whereType<AgentHostStarted>().length;
        final sessionBefore = await runtime.agentSessionStore.findSession(sessionId);
        expect(sessionBefore, isNotNull, reason: '重启前会话索引中未找到 $sessionId');
        final eventsBefore = await runtime.agentSessionStore.readEvents(sessionId);
        expect(eventsBefore, isNotEmpty, reason: '重启前会话事件为空');

        await chat.stopAndRestart().timeout(_startTimeout);
        expect(chat.errorText, isNull, reason: 'stopAndRestart 失败：${chat.errorText}');
        expect(controller.embeddedReady, isTrue, reason: '重启后 host 未就绪');
        final startedAfter = hostEvents.whereType<AgentHostStarted>().toList();
        expect(startedAfter.length, greaterThan(startedBefore), reason: '重启后未收到新的 AgentHostStarted 事件');
        final restartInfo = startedAfter.last.info;

        final chatRef = chat;
        final sessionsAfterRestart = await chatRef.refreshSessions().then((_) => chatRef.sessions);
        expect(sessionsAfterRestart.map((s) => s.id), contains(sessionId), reason: '重启后会话列表缺少 $sessionId');

        await chat.openSession(sessionId);
        expect(chat.errorText, isNull, reason: 'openSession 失败：${chat.errorText}');
        final contextState = chat.contextState;
        final contextLost = chat.contextLost;
        final contextNotice = chat.contextLostNotice;
        final resumedEvents = chat.events.length;
        expect(contextState, isNotNull, reason: 'openSession 后 contextState 为空');
        expect(resumedEvents, greaterThan(0), reason: 'openSession 后未加载历史事件');

        final String turn2SessionId;
        if (contextLost) {
          expect(chat.sendDisabledReason, isNotNull, reason: '上下文丢失时 sendDisabledReason 应有值');
          await chat.newSession();
          expect(chat.currentSessionId, isNotNull, reason: '上下文丢失后 newSession 失败：${chat.errorText}');
          turn2SessionId = chat.currentSessionId!;
        } else {
          turn2SessionId = sessionId;
        }
        final endedBeforeTurn2 = hostEvents
            .whereType<SessionTurnEnded>()
            .where((event) => event.sessionId == turn2SessionId)
            .length;
        final turn2Watch = Stopwatch()..start();
        final turn2Disabled = chat.sendDisabledReason;
        expect(turn2Disabled, isNull, reason: '第二轮无法发送：$turn2Disabled');
        final sent2 = await chat.sendMessage('请只回复一句确认');
        expect(sent2, isTrue, reason: '第二轮 sendMessage 返回 false：${chat.errorText}');
        final turn2End = await _waitTurnEnded(
          events: hostEvents,
          sessionId: turn2SessionId,
          afterCount: endedBeforeTurn2,
          chat: chat,
          interactionLog: interactionLog,
        );
        turn2Watch.stop();
        expect(
          turn2End.kind,
          SessionTurnEndKind.completed,
          reason: '第二轮未正常完成：kind=${turn2End.kind} code=${turn2End.errorCode} message=${turn2End.errorMessage}',
        );
        await _settleTurn(chat);
        final turn2Texts = hostEvents
            .whereType<AssistantMessage>()
            .where((event) => event.sessionId == turn2SessionId)
            .map((event) => event.text)
            .where((text) => text.trim().isNotEmpty)
            .toList();
        expect(turn2Texts, isNotEmpty, reason: '第二轮未收到 assistant 文本');

        // 持久化：正式书源 / 草案 / 会话索引 / 会话事件
        final savedAfterRestart = await runtime.services.repository.getByUrl(site.sourceUrl);
        expect(savedAfterRestart, isNotNull, reason: '重启后正式书源丢失');
        final draftAfterRestart = await runtime.draftService.get(draftId);
        expect(draftAfterRestart?.status, DraftStatus.applied, reason: '重启后草案状态异常：${draftAfterRestart?.status}');
        final sessionAfterRestart = await runtime.agentSessionStore.findSession(sessionId);
        expect(sessionAfterRestart, isNotNull, reason: '重启后会话索引丢失');
        final eventsAfterRestart = await runtime.agentSessionStore.readEvents(sessionId);
        expect(eventsAfterRestart.length, greaterThanOrEqualTo(eventsBefore.length), reason: '重启后会话事件数量减少');
        // 重启后本地服务可能重新绑定到新的临时端口：用新端口重建 MCP 客户端
        final mcpPortAfterRestart = runtime.host.mcpPort;
        expect(mcpPortAfterRestart, greaterThan(0), reason: '重启后 MCP 端口未就绪');
        final debugWsPortAfterRestartRaw = runtime.host.debugWsPort;
        expect(debugWsPortAfterRestartRaw, isNotNull, reason: '重启后调试 WS 端口未就绪');
        final debugWsPortAfterRestart = debugWsPortAfterRestartRaw!;
        expect(debugWsPortAfterRestart, greaterThan(0), reason: '重启后调试 WS 端口必须为正数');
        if (mcpPortAfterRestart != mcpPort) {
          mcpClient.close();
          mcpClient = McpTestHttpClient(mcpPortAfterRestart);
        }
        final mcpAfter = _McpToolClient(mcpClient, runtime.credentials.current.mcpToken);
        final mcpAfterRestart = await mcpAfter.callTool('list_sources');
        expect(
          _McpToolClient.textOf(mcpAfterRestart),
          contains(saved.bookSourceName),
          reason: '重启后 MCP list_sources 未包含书源',
        );

        report['step5_restart_and_persistence'] = <String, Object?>{
          'ok': true,
          'restartServerName': restartInfo.serverName,
          'restartServerVersion': restartInfo.serverVersion,
          'restartInitializeElapsedMs': restartInfo.initializeElapsed.inMilliseconds,
          'restartPid': restartInfo.process.processId,
          'pidChanged': restartInfo.process.processId != startInfo.process.processId,
          'sessionsInListAfterRestart': sessionsAfterRestart.length,
          'openSession': <String, Object?>{
            'contextState': contextState!.name,
            'contextLost': contextLost,
            'notice': contextNotice,
            'loadedEventCount': resumedEvents,
            'resumed': !contextLost,
          },
          'turn2': <String, Object?>{
            'sessionId': turn2SessionId,
            'usedNewSession': contextLost,
            'elapsedMs': turn2Watch.elapsedMilliseconds,
            'endKind': turn2End.kind.name,
            'assistantTexts': turn2Texts,
          },
          'sourceStillPresent': true,
          'draftStatusAfterRestart': draftAfterRestart?.status.name,
          'sessionIndexEntry': <String, Object?>{
            'id': sessionAfterRestart?.id,
            'contextState': sessionAfterRestart?.contextState.name,
            'lastStatus': sessionAfterRestart?.lastStatus.name,
          },
          'eventsBeforeRestart': eventsBefore.length,
          'eventsAfterRestart': eventsAfterRestart.length,
          'mcpListSourcesAfterRestartContainsSaved': true,
        };

        // ------------------------------------------------------------------
        // 步骤 6：关闭 + 残留检查（子进程 / 端口 / 假 Key 落盘 / 磁盘）
        // ------------------------------------------------------------------
        final dshPids = startedAfter.map((event) => event.info.process.processId).toSet().toList();
        await hostSub.cancel();
        hostSub = null;
        final chatToDispose = chat;
        chat = null;
        chatToDispose.dispose();
        controller.dispose();
        controller = null;
        mcpClient.close();
        mcpClient = null;
        await runtime.close();
        final closedRuntime = runtime;
        runtime = null;
        expect(closedRuntime.embeddedAgentHost.state, AgentHostState.closed);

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
        final remainingRuntimeProcesses = int.tryParse((remainingByName.stdout as String).trim()) ?? -1;
        expect(alivePids, isEmpty, reason: 'dsh runtime 子进程仍存活：$alivePids');
        expect(remainingRuntimeProcesses, 0, reason: '仍有 dsh runtime 进程残留：$remainingRuntimeProcesses');

        // 端口释放（重新绑定探测）：两阶段运行中实际采集的 MCP / 调试 WS 端口全集，去重后逐个重绑
        final observedPorts = <String, int>{
          'phase1.mcp': mcpPort,
          'phase1.debugWs': debugWsPort,
          'phase2.mcp': mcpPortAfterRestart,
          'phase2.debugWs': debugWsPortAfterRestart,
        };
        final uniqueObservedPorts = observedPorts.values.toSet().toList()..sort();
        final rebindByPort = <int, bool>{};
        for (final port in uniqueObservedPorts) {
          final rebound = await _canBind(port);
          rebindByPort[port] = rebound;
          expect(rebound, isTrue, reason: '端口 $port 在 close 后仍被占用');
        }
        final mcpPortReleased = rebindByPort[mcpPort]! && rebindByPort[mcpPortAfterRestart]!;
        final debugPortReleased =
            rebindByPort[debugWsPort]! && rebindByPort[debugWsPortAfterRestart]!;
        expect(mcpPortReleased, isTrue, reason: 'MCP 端口 $mcpPort 在 close 后仍被占用');
        expect(debugPortReleased, isTrue, reason: '调试 WS 端口 $debugWsPort 在 close 后仍被占用');

        // 假 Key 落盘扫描：DSH_HOME / patches / workspace / 日志目录 / stub 日志
        final scanRoots = <String>[
          closedRuntime.agentHostLayout.dshHomeDirectory,
          closedRuntime.agentHostLayout.patchesDirectory,
          closedRuntime.agentHostLayout.workspaceDirectory,
          logsDir.path,
          stub.dirPath,
        ];
        final keyHits = <String, int>{};
        for (final scanRoot in scanRoots) {
          final dir = Directory(scanRoot);
          if (!dir.existsSync()) continue;
          for (final entity in dir.listSync(recursive: true, followLinks: false)) {
            if (entity is! File) continue;
            final length = entity.lengthSync();
            if (length == 0 || length > 32 * 1024 * 1024) continue;
            final String text;
            try {
              text = await entity.readAsString();
            } catch (_) {
              continue;
            }
            final hits = _countOccurrences(text, _fakeApiKey);
            if (hits > 0) keyHits[entity.path] = hits;
          }
        }
        final credentialFile = File(closedRuntime.agentHostLayout.modelCredentialsFile);
        final credentialFileHasKey = credentialFile.existsSync() &&
            credentialFile.readAsStringSync().contains(_fakeApiKey);
        final dshHomeHits = keyHits.entries
            .where((entry) => _normalize(entry.key).startsWith(_normalize(closedRuntime.agentHostLayout.dshHomeDirectory)))
            .fold<int>(0, (sum, entry) => sum + entry.value);

        // 磁盘体积
        final dataSize = _dirSize(dataDir);
        final layout = closedRuntime.agentHostLayout;
        final sizes = <String, int>{
          'root': _dirSize(root),
          'dataDirectory': dataSize,
          'dshHome': _dirSizeIfExists(layout.dshHomeDirectory),
          'runtimes': _dirSizeIfExists(layout.runtimesDirectory),
          'downloads': _dirSizeIfExists(layout.downloadsDirectory),
          'sessions': _dirSizeIfExists(layout.sessionsDirectory),
          'workspace': _dirSizeIfExists(layout.workspaceDirectory),
          'patches': _dirSizeIfExists(layout.patchesDirectory),
          'logs': _dirSize(logsDir),
          'stub': _dirSize(Directory(stub.dirPath)),
        };

        // 结束后清理 stub 进程并确认其端口释放
        final stubPort = stub.port;
        await stub.kill();
        stub = null;
        final stubPortReleased = await _canBind(stubPort);
        expect(stubPortReleased, isTrue, reason: 'stub 端口 $stubPort 在结束后仍被占用');

        report['step6_close_and_residue'] = <String, Object?>{
          'ok': true,
          'dshPids': dshPids,
          'alivePidsAfterClose': alivePids,
          'remainingRuntimeProcessesByName': remainingRuntimeProcesses,
          'mcpPort': mcpPort,
          'mcpPortAfterRestart': mcpPortAfterRestart,
          'mcpPortReleased': mcpPortReleased,
          'debugWsPort': debugWsPort,
          'debugWsPortAfterRestart': debugWsPortAfterRestart,
          'debugWsPortReleased': debugPortReleased,
          'observedPorts': observedPorts,
          'rebindByPort': <String, Object?>{
            for (final port in uniqueObservedPorts) '$port': rebindByPort[port],
          },
          'stubPort': stubPort,
          'stubPortReleased': stubPortReleased,
          'fakeKeyScan': <String, Object?>{
            'scannedRoots': scanRoots,
            'hits': keyHits,
            'dshHomeHits': dshHomeHits,
            'appCredentialStoreFile': credentialFile.path,
            'appCredentialStoreContainsFakeKey': credentialFileHasKey,
            'note': 'App 自己的 model-credentials.v1.json 按设计保存假 Key；DSH_HOME 等 runtime 目录应无命中',
          },
          'diskBytes': sizes,
        };

        passed = true;
      } finally {
        // 清理（失败路径也尽量回收进程与目录句柄）
        try {
          await hostSub?.cancel();
        } catch (_) {}
        try {
          chat?.dispose();
        } catch (_) {}
        try {
          controller?.dispose();
        } catch (_) {}
        try {
          mcpClient?.close();
        } catch (_) {}
        try {
          if (runtime != null) await runtime.close().timeout(const Duration(seconds: 30));
        } catch (_) {}
        try {
          if (stub != null) await stub.kill().timeout(const Duration(seconds: 10));
        } catch (_) {}
        try {
          if (site != null) await site.close().timeout(const Duration(seconds: 10));
        } catch (_) {}

        report['status'] = passed ? 'passed' : 'failed';
        report['finishedAt'] = DateTime.now().toIso8601String();
        final summaryLines = _describeHostEvents(hostEvents);
        report['hostEventCount'] = hostEvents.length;
        report['hostEventSummary'] = summaryLines;
        report['interactions'] = interactionLog;

        try {
          reportFile.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(report));
          eventsSummaryFile.writeAsStringSync('${summaryLines.join('\n')}\n');
          final evidenceDir = Platform.environment['LEGADO_ACCEPTANCE_EVIDENCE_DIR'];
          if (evidenceDir != null && evidenceDir.trim().isNotEmpty) {
            final target = Directory(evidenceDir)..createSync(recursive: true);
            reportFile.copySync(_p(target.path, 'acceptance-report.json'));
            eventsSummaryFile.copySync(_p(target.path, 'host-events-summary.txt'));
            final stubLog = File(_p(stubDirOf(root).path, 'stub-requests.jsonl'));
            if (stubLog.existsSync()) stubLog.copySync(_p(target.path, 'stub-requests.jsonl'));
          }
        } catch (_) {
          // 报告写入失败不影响测试结论
        }
      }
    },
    timeout: const Timeout(Duration(minutes: 25)),
    skip: _enabled ? false : '需设置 LEGADO_ACCEPTANCE=1（真实下载 ~87MB runtime 并启动内嵌 Agent，默认不运行）',
  );
}

// ---------------------------------------------------------------------------
// 辅助
// ---------------------------------------------------------------------------

Directory _acceptanceRoot() {
  final temp = Platform.environment['TEMP'] ?? Platform.environment['TMP'] ?? Directory.systemTemp.path;
  return Directory('$temp${Platform.pathSeparator}legado-wave7${Platform.pathSeparator}k');
}

Directory stubDirOf(Directory root) => Directory(_p(root.path, 'stub'));

String _p(String a, String b) => '$a${Platform.pathSeparator}$b';

String _normalize(String path) => path.replaceAll('\\', '/').toLowerCase();

String _basename(String path) => path.split(RegExp(r'[\\/]')).last;

String _truncate(String text, int max) {
  final flat = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  return flat.length <= max ? flat : '${flat.substring(0, max)}…';
}

int _countOccurrences(String text, String pattern) {
  var count = 0;
  var index = text.indexOf(pattern);
  while (index >= 0) {
    count += 1;
    index = text.indexOf(pattern, index + pattern.length);
  }
  return count;
}

Future<String> _sha256OfFile(File file) async {
  final digest = await sha256.bind(file.openRead()).first;
  return digest.toString();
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

int _dirSizeIfExists(String path) => _dirSize(Directory(path));

Future<void> _settleTurn(AgentChatController chat) async {
  final deadline = DateTime.now().add(const Duration(seconds: 15));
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
      interactionLog.add('approval requested: ${pending.toolName} (${pending.reason}) → allowed-once');
      await chat.respondApproval(pending, ApprovalDecision.allowedOnce);
    }
    for (final pending in List<PendingQuestion>.from(chat.pendingQuestions)) {
      final key = pending.requestId.toString();
      if (answeredQuestions.contains(key)) continue;
      answeredQuestions.add(key);
      interactionLog.add(
        'question asked: ${pending.questions.map((q) => q.question).join(' / ')} → cancelled',
      );
      await chat.answerQuestion(pending, QuestionAnswer.cancelled());
    }

    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException(
        '等待回合结束超时（session=$sessionId，已有 ${ended.length} 个 SessionTurnEnded，'
        'chat.errorText=${chat.errorText}）',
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
      buffer.write(' exitCode=${event.exitCode} expected=${event.expected} stderr=${_truncate(event.stderrTail ?? '', 160)}');
    } else if (event is AgentHostProtocolError) {
      buffer.write(' code=${event.code.name} method=${event.method} message=${_truncate(event.message, 160)}');
    } else if (event is SessionTurnStarted) {
      buffer.write(' session=${event.sessionId} turn=${event.turn}');
    } else if (event is SessionTurnEnded) {
      buffer.write(
        ' session=${event.sessionId} turn=${event.turn} kind=${event.kind.name} raw=${event.rawKind} '
        'code=${event.errorCode} message=${_truncate(event.errorMessage ?? '', 160)}',
      );
    } else if (event is SessionStatusChanged) {
      buffer.write(' session=${event.sessionId} status=${event.status.name} raw=${event.rawStatus}');
    } else if (event is SessionContextResolved) {
      buffer.write(
        ' session=${event.sessionId} provider=${event.provider} model=${event.model} contextWindow=${event.contextWindow}',
      );
    } else if (event is AssistantMessage) {
      final calls = event.toolCalls
          .map((call) => '${call.name}(${_truncate(call.argumentsPreview, 80)})')
          .join(', ');
      buffer.write(
        ' session=${event.sessionId} turn=${event.turn} step=${event.step} text="${_truncate(event.text, 120)}" '
        'toolCalls=[$calls]',
      );
    } else if (event is ToolCallStarted) {
      buffer.write(
        ' session=${event.sessionId} call=${event.callId} name=${event.toolName} args=${_truncate(event.argumentsPreview, 120)}',
      );
    } else if (event is ToolResultReceived) {
      buffer.write(
        ' session=${event.sessionId} call=${event.callId} isError=${event.isError} '
        'preview="${_truncate(event.textPreview, 160)}"',
      );
    } else if (event is ApprovalRequested) {
      buffer.write(' session=${event.sessionId} tool=${event.toolName} reason=${_truncate(event.reason, 80)}');
    } else if (event is ApprovalResolved) {
      buffer.write(' session=${event.sessionId} outcome=${event.outcome.name}');
    } else if (event is QuestionAsked) {
      buffer.write(' session=${event.sessionId} questions=${event.questions.length}');
    } else if (event is QuestionAnswered) {
      buffer.write(' session=${event.sessionId} cancelled=${event.cancelled}');
    }
    lines.add(buffer.toString());
  }
  return lines;
}

/// 极简 MCP 工具调用客户端（initialize → notifications/initialized → tools/call）。
class _McpToolClient {
  _McpToolClient(this._client, this._token);

  final McpTestHttpClient _client;
  final String _token;
  int _rpcId = 1;
  String? _sessionId;

  Future<String> _openSession() async {
    final initialize = await _client.postRpc(
      <String, Object?>{
        'jsonrpc': '2.0',
        'id': _rpcId++,
        'method': 'initialize',
        'params': <String, Object?>{
          'protocolVersion': '2025-06-18',
          'capabilities': <String, Object?>{},
          'clientInfo': <String, Object?>{'name': 'wave7k-acceptance', 'version': '1.0'},
        },
      },
      token: _token,
      extraHeaders: const <String, String>{'accept': 'application/json, text/event-stream'},
    );
    expect(initialize.statusCode, 200, reason: 'MCP initialize 失败：${initialize.statusCode} ${initialize.body}');
    final sessionId = initialize.header('mcp-session-id');
    expect(sessionId, isNotNull, reason: 'MCP initialize 未返回 mcp-session-id');
    final notified = await _client.postRpc(
      <String, Object?>{'jsonrpc': '2.0', 'method': 'notifications/initialized'},
      token: _token,
      sessionId: sessionId,
      extraHeaders: const <String, String>{'accept': 'application/json, text/event-stream'},
    );
    expect(notified.statusCode, 202, reason: 'MCP notifications/initialized 失败：${notified.statusCode}');
    return sessionId!;
  }

  Future<Map<String, dynamic>> callTool(
    String name, [
    Map<String, Object?> arguments = const <String, Object?>{},
  ]) async {
    _sessionId ??= await _openSession();
    final response = await _client.postRpc(
      <String, Object?>{
        'jsonrpc': '2.0',
        'id': _rpcId++,
        'method': 'tools/call',
        'params': <String, Object?>{'name': name, 'arguments': arguments},
      },
      token: _token,
      sessionId: _sessionId,
      extraHeaders: const <String, String>{'accept': 'application/json, text/event-stream'},
    );
    expect(response.statusCode, 200, reason: '$name 调用失败：${response.statusCode} ${response.body}');
    final payload = response.json;
    expect(payload['error'], isNull, reason: '$name 返回错误：${payload['error']}');
    return Map<String, dynamic>.from(payload['result'] as Map);
  }

  static String textOf(Map<String, dynamic> result) {
    final content = (result['content'] as List?) ?? const <Object?>[];
    return content.map((item) => (item as Map)['text'] as String? ?? '').join('\n');
  }
}

/// 脚本化本地模型 stub 子进程（`scripts/dsh/stub-model-server.mjs`）。
class _ModelStub {
  _ModelStub._(this._process, this.port, this.dirPath, this.scenarioPath, this.logPath);

  final Process _process;
  final int port;
  final String dirPath;
  final String scenarioPath;
  final String logPath;

  String get baseUrl => 'http://127.0.0.1:$port';

  static Future<_ModelStub> start({
    required Directory root,
    required String scriptPath,
    required List<Map<String, Object?>> steps,
  }) async {
    final dir = Directory(_p(root.path, 'stub'))..createSync(recursive: true);
    final scenarioPath = _p(dir.path, 'scenario.json');
    final logPath = _p(dir.path, 'stub-requests.jsonl');
    File(scenarioPath).writeAsStringSync(jsonEncode(<String, Object?>{'steps': steps}));

    Process process;
    try {
      process = await Process.start(
        'node',
        <String>[scriptPath, '--port', '0', '--scenario', scenarioPath, '--log', logPath],
        workingDirectory: Directory.current.path,
      );
    } on ProcessException catch (error) {
      throw StateError('无法启动 node（模型 stub 需要 Node.js 在 PATH 中）：$error');
    }

    final ready = Completer<int>();
    final stdoutLines = <String>[];
    final stderrLines = <String>[];
    process.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen((line) {
      stdoutLines.add(line);
      final match = RegExp(r'^STUB_READY (\{.*\})$').firstMatch(line);
      if (match != null && !ready.isCompleted) {
        final decoded = jsonDecode(match.group(1)!) as Map<String, dynamic>;
        ready.complete(decoded['port'] as int);
      }
    });
    process.stderr.transform(utf8.decoder).transform(const LineSplitter()).listen(stderrLines.add);
    unawaited(
      process.exitCode.then((code) {
        if (!ready.isCompleted) {
          ready.completeError(
            StateError('模型 stub 提前退出（code=$code）：stdout=$stdoutLines stderr=$stderrLines'),
          );
        }
      }),
    );

    final port = await ready.future.timeout(const Duration(seconds: 20));
    return _ModelStub._(process, port, dir.path, scenarioPath, logPath);
  }

  Future<List<Map<String, Object?>>> readLog() async {
    final file = File(logPath);
    if (!file.existsSync()) return const <Map<String, Object?>>[];
    final lines = await file.readAsLines();
    return lines
        .where((line) => line.trim().isNotEmpty)
        .map((line) => Map<String, Object?>.from(jsonDecode(line) as Map))
        .toList();
  }

  Future<void> kill() async {
    try {
      _process.kill();
    } catch (_) {}
    try {
      await _process.exitCode.timeout(const Duration(seconds: 5));
    } catch (_) {
      try {
        _process.kill(ProcessSignal.sigkill);
      } catch (_) {}
    }
  }
}

// 类型引用占位：避免未使用导入告警（BookSource / AgentSessionEventRecord 在断言中通过接口使用）。
// ignore: unused_element
typedef _KeepTypes = (BookSource, AgentSessionEventRecord);
