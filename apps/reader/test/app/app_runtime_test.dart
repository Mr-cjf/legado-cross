import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/app/app_runtime.dart';
import 'package:legado_cross/core/legado_core.dart';
import 'package:legado_cross/core/engine/isolate_js_evaluator.dart';
import 'package:legado_cross/core/logging/app_logger.dart';
import 'package:legado_cross/core/logging/log_event.dart';
import 'package:legado_cross/core/services/main_thread_stall_monitor.dart';
import 'package:legado_cross/services/agent/source_draft_models.dart';
import 'package:legado_cross/services/agent_host/agent_host.dart';
import 'package:legado_cross/services/agent_host/file_agent_host_config_store.dart';
import 'package:legado_cross/services/agent_host/file_agent_session_store.dart';
import 'package:legado_cross/services/agent_host/file_model_credentials_store.dart';
import 'package:legado_cross/services/agent_host/runtime_installer_impl.dart';
import 'package:legado_cross/services/agent_host/windows_runtime_update_backend.dart';

import '../core/fixtures.dart';

void main() {
  late Directory temp;

  String join(String base, String child) =>
      '$base${Platform.pathSeparator}$child';

  Directory agentDir() => Directory(join(temp.path, AppRuntime.directoryName));

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('legado_runtime_');
  });

  tearDown(() async {
    if (await temp.exists()) await temp.delete(recursive: true);
  });

  test('创建后数据目录与令牌文件就绪，首次不监听且要求令牌', () async {
    final runtime = await AppRuntime.create(
      dataDirectory: temp.path,
      platformOverride: AppRuntimePlatform.windowsX64,
    );
    addTearDown(runtime.close);

    expect(agentDir().existsSync(), isTrue);
    expect(runtime.dataDirectory, agentDir().path);
    expect(
      File(join(agentDir().path, 'tokens.v1.json')).existsSync(),
      isTrue,
    );

    expect(runtime.host.mcpRunning, isFalse);
    expect(runtime.host.debugWsRunning, isFalse);
    expect(runtime.host.isRunning, isFalse);

    // 令牌来自持久化存储，且两个服务强制校验令牌。
    expect(runtime.host.mcpServer.config.token, runtime.credentials.current.mcpToken);
    expect(runtime.host.mcpServer.config.tokenRequired, isTrue);
    expect(
      runtime.host.debugWsServer.config.accessToken,
      runtime.credentials.current.wsToken,
    );
    expect(runtime.host.debugWsServer.config.tokenRequired, isTrue);

    expect(runtime.services.draftService, same(runtime.draftService));
    expect(runtime.services.repository, isA<BookSourceRepository>());
  });

  test('重启后书源、草案与令牌保持一致，草案需重新验证', () async {
    final first = await AppRuntime.create(
      dataDirectory: temp.path,
      platformOverride: AppRuntimePlatform.windowsX64,
    );
    final source = BookSource.fromJson(fullSampleJson());
    await first.services.repository.save(source);
    final draft = await first.draftService.createDraft(
      BookSource.fromJson(fullSampleJson(url: 'https://example.test/beta')),
    );
    final tokens = first.credentials.current;
    await first.close();

    final second = await AppRuntime.create(
      dataDirectory: temp.path,
      platformOverride: AppRuntimePlatform.windowsX64,
    );
    addTearDown(second.close);

    final restoredSources = await second.services.repository.getAll();
    expect(
      restoredSources.map((item) => item.bookSourceUrl),
      contains(source.bookSourceUrl),
    );
    expect(second.credentials.current.mcpToken, tokens.mcpToken);
    expect(second.credentials.current.wsToken, tokens.wsToken);

    final drafts = await second.draftService.list();
    final restored = drafts.firstWhere((item) => item.id == draft.id);
    expect(restored.bookSourceUrl, draft.bookSourceUrl);
    expect(restored.status, isNot(DraftStatus.verified));

    expect(second.host.isRunning, isFalse);
  });

  test('worker 模式保留规则变量，close 关闭自建 JS 求值器（worker）', () async {
    final runtime = await AppRuntime.create(
      dataDirectory: temp.path,
      config: const AppServicesConfig(
        jsEvaluationMode: JsEvaluationMode.worker,
      ),
      platformOverride: AppRuntimePlatform.windowsX64,
    );

    // 默认装配登记的规则变量与自建求值器关闭句柄必须随宿主装配保留。
    expect(runtime.services.ruleVariables, isNotNull);
    final evaluator = runtime.services.parser.jsEvaluator;
    expect(evaluator, isA<IsolateJsEvaluator>());

    final before = await evaluator!.evaluate(
      '1+1',
      context: const RuleContext(),
    );
    expect(before.diagnostics, isEmpty);
    expect(before.values, <String>['2']);

    await runtime.close();

    // 关闭后求值返回已取消诊断：自建求值器（worker isolate 及其接收端口）
    // 随运行时一起关闭，不会泄漏。
    final after = await evaluator.evaluate(
      '1+1',
      context: const RuleContext(),
    );
    expect(
      after.diagnostics.map((d) => d.code),
      contains(RuleDiagnosticCode.cancelled),
    );
    expect(after.values, isEmpty);
  });

  test('close 幂等，关闭后数据仍可重新打开', () async {
    final runtime = await AppRuntime.create(
      dataDirectory: temp.path,
      platformOverride: AppRuntimePlatform.windowsX64,
    );
    final source = BookSource.fromJson(fullSampleJson());
    await runtime.services.repository.save(source);

    await runtime.close();
    await runtime.close();
    expect(runtime.host.isRunning, isFalse);

    final reopened = await AppRuntime.create(
      dataDirectory: temp.path,
      platformOverride: AppRuntimePlatform.windowsX64,
    );
    addTearDown(reopened.close);
    final sources = await reopened.services.repository.getAll();
    expect(sources.map((item) => item.bookSourceUrl), contains(source.bookSourceUrl));
  });

  test('内嵌 Agent 布局与存储就绪；未传清单时定位器/安装器为 null', () async {
    final runtime = await AppRuntime.create(
      dataDirectory: temp.path,
      platformOverride: AppRuntimePlatform.windowsX64,
    );
    addTearDown(runtime.close);

    final root = _slash(runtime.agentHostLayout.rootDirectory);
    expect(root, '${_slash(agentDir().path)}/agent_host');
    expect(runtime.agentHostLayout.dshHomeDirectory, '$root/dsh_home');
    expect(runtime.agentHostLayout.configFile, '$root/config.v2.json');
    expect(runtime.agentHostLayout.legacyConfigFile, '$root/config.v1.json');
    expect(
      runtime.agentHostConfigStore,
      isA<FileAgentHostConfigStore>(),
    );
    expect(
      runtime.modelCredentialsStore,
      isA<FileModelCredentialsStore>(),
    );
    expect(runtime.agentSessionStore, isA<FileAgentSessionStore>());
    expect(runtime.runtimeInstaller, isNull);
    expect(runtime.runtimeLocator, isNull);
    expect(runtime.runtimeManifest, isNull);
    expect(runtime.embeddedAgentHost.state, AgentHostState.stopped);
  });

  test('传入清单时创建安装器与定位器；close 先关闭代理宿主且幂等', () async {
    final manifest = AgentRuntimeManifest.parse(
      File('assets/dsh/runtime-manifest.json').readAsStringSync(),
    );
    final runtime = await AppRuntime.create(
      dataDirectory: temp.path,
      runtimeManifest: manifest,
      platformOverride: AppRuntimePlatform.windowsX64,
    );

    expect(runtime.runtimeManifest, same(manifest));
    expect(runtime.runtimeInstaller, isA<DefaultAgentRuntimeInstaller>());
    // Windows x64 把 DefaultAgentRuntimeLocator 包装为更新后端。
    expect(runtime.runtimeLocator, isA<WindowsRuntimeUpdateBackend>());

    final embedded = runtime.embeddedAgentHost;
    await runtime.close();
    await runtime.close();
    expect(embedded.state, AgentHostState.closed);
    expect(runtime.host.isRunning, isFalse);
    await expectLater(
      () async => embedded.listSessions(),
      throwsA(
        isA<AgentHostException>().having(
          (error) => error.code,
          'code',
          AgentHostErrorCode.hostClosed,
        ),
      ),
    );
  });

  test('打包的 assets/dsh/runtime-manifest.json 与 scripts 源逐字节一致', () {
    final asset = File('assets/dsh/runtime-manifest.json').readAsBytesSync();
    final source = File(
      '../../scripts/dsh/runtime-manifest.json',
    ).readAsBytesSync();
    expect(asset, source);
  });

  test('装配即启动主线程停顿监测，close 后停止', () async {
    final runtime = await AppRuntime.create(
      dataDirectory: temp.path,
      platformOverride: AppRuntimePlatform.windowsX64,
    );

    expect(runtime.mainThreadStallMonitor.isRunning, isTrue);
    await runtime.close();
    expect(runtime.mainThreadStallMonitor.isRunning, isFalse);
  });

  test('默认装配 logger 为 NoopLogger', () async {
    final runtime = await AppRuntime.create(
      dataDirectory: temp.path,
      platformOverride: AppRuntimePlatform.windowsX64,
    );
    addTearDown(runtime.close);

    expect(runtime.services.logger, same(NoopLogger.instance));
  });

  test('AppRuntime.create 传递 config.logger，宿主装配保留同一实例', () async {
    final logger = _RecordingLogger();
    final runtime = await AppRuntime.create(
      dataDirectory: temp.path,
      config: AppServicesConfig(logger: logger),
      platformOverride: AppRuntimePlatform.windowsX64,
    );
    addTearDown(runtime.close);

    expect(runtime.services.logger, same(logger));
  });

  test('运行时 close 不关闭统一 logger（入口独占关闭权）', () async {
    final logger = _RecordingLogger();
    final runtime = await AppRuntime.create(
      dataDirectory: temp.path,
      config: AppServicesConfig(logger: logger),
      platformOverride: AppRuntimePlatform.windowsX64,
    );
    await runtime.close();

    expect(logger.closeCalls, 0);
  });

  test('主线程停顿 onStall 写入统一日志 UI_STALL（字段按契约）', () async {
    final logger = _RecordingLogger();
    var now = DateTime(2026, 1, 1);
    final runtime = await AppRuntime.create(
      dataDirectory: temp.path,
      config: AppServicesConfig(logger: logger),
      platformOverride: AppRuntimePlatform.windowsX64,
      stallMonitorFactory: (onStall) => MainThreadStallMonitor(
        period: const Duration(milliseconds: 2),
        threshold: const Duration(milliseconds: 10),
        onStall: onStall,
        clock: () => now = now.add(const Duration(milliseconds: 50)),
      ),
    );
    addTearDown(runtime.close);

    await Future<void>.delayed(const Duration(milliseconds: 30));

    final stalls = logger.events
        .where((event) => event.code == LogCode.uiStall)
        .toList();
    expect(stalls, isNotEmpty);
    final event = stalls.first;
    expect(event.level, LogLevel.warn);
    expect(event.module, LogModule.performance);
    expect(event.durationMs, 50);
    expect(event.platform, LogPlatform.windows);
    expect(event.errorCategory, isNull);
    expect(event.requestId, isNull);
    expect(event.taskId, isNull);
    expect(event.appVersion, isNull);
    expect(stalls.every((e) => e.durationMs == 50), isTrue);
  });
}

String _slash(String value) => value.replaceAll('\\', '/');

/// 记录事件的测试 logger。
class _RecordingLogger implements AppLogger {
  final List<LogEvent> events = <LogEvent>[];
  int flushCalls = 0;
  int closeCalls = 0;

  @override
  void emit(LogEvent event) => events.add(event);

  @override
  Future<void> flush() async {
    flushCalls += 1;
  }

  @override
  Future<void> close() async {
    closeCalls += 1;
  }
}
