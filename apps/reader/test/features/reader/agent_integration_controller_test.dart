import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/app/agent_credentials.dart';
import 'package:legado_cross/app/embedded_agent_host.dart';
import 'package:legado_cross/app/service_host.dart';
import 'package:legado_cross/core/legado_core.dart';
import 'package:legado_cross/core/persistence/atomic_json_store.dart';
import 'package:legado_cross/core/persistence/file_book_source_repository.dart';
import 'package:legado_cross/features/reader/application/agent_integration_controller.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/services/agent/source_draft_service.dart';
import 'package:legado_cross/services/agent_host/agent_host.dart';
import 'package:legado_cross/services/agent_host/file_agent_host_config_store.dart';
import 'package:legado_cross/services/agent_host/file_agent_session_store.dart';
import 'package:legado_cross/services/agent_host/file_model_credentials_store.dart';
import 'package:legado_cross/services/agent_host/runtime_update_backend.dart';
import 'package:legado_cross/services/debug_ws/debug_ws.dart';
import 'package:legado_cross/services/mcp/mcp.dart';

import '../../core/parser/parser_test_support.dart';
import '../../services/mcp/mcp_test_support.dart';

/// 可编程 fake 宿主：记录调用顺序，不监听任何端口。
class FakeAgentHost implements AgentHostControl {
  FakeAgentHost({McpServerConfig? mcpConfig, DebugWsConfig? debugWsConfig})
    : mcpConfig =
          mcpConfig ?? const McpServerConfig(token: 'mcp-token-initial'),
      debugWsConfig =
          debugWsConfig ??
          const DebugWsConfig(
            accessToken: 'ws-token-initial',
            tokenRequired: true,
          );

  @override
  McpServerConfig mcpConfig;

  @override
  DebugWsConfig debugWsConfig;

  @override
  bool mcpRunning = false;

  @override
  bool debugWsRunning = false;

  @override
  Object? mcpError;

  @override
  Object? debugWsError;

  /// 为 true 时 [start] 模拟端口占用失败（不置运行态，记录错误）。
  bool failStart = false;

  /// 为 true 时 [start] 只启动 MCP、让调试 WS 失败（保留部分失败语义）。
  bool failDebugWsStart = false;

  /// 为 true 时 [start] 直接抛错（模拟宿主意外抛出）。
  bool throwOnStart = false;

  final List<String> calls = <String>[];

  @override
  String get mcpEndpoint =>
      'http://${mcpConfig.host}:${mcpConfig.port}${mcpConfig.path}';

  @override
  int get mcpPort => mcpConfig.port;

  @override
  String get debugWsEndpoint =>
      'ws://${debugWsConfig.host}:${debugWsConfig.port}';

  @override
  Future<void> start() async {
    calls.add('start');
    if (throwOnStart) throw StateError('意外启动失败');
    if (failStart) {
      mcpRunning = false;
      debugWsRunning = false;
      mcpError = Exception('端口 1236 被占用');
      debugWsError = Exception('端口 1235 被占用');
      return;
    }
    if (failDebugWsStart) {
      mcpRunning = true;
      debugWsRunning = false;
      mcpError = null;
      debugWsError = Exception('端口 1235 被占用');
      return;
    }
    mcpRunning = true;
    debugWsRunning = true;
    mcpError = null;
    debugWsError = null;
  }

  @override
  Future<void> stop() async {
    calls.add('stop');
    mcpRunning = false;
    debugWsRunning = false;
  }

  @override
  void updateConfigs({
    McpServerConfig? mcpConfig,
    DebugWsConfig? debugWsConfig,
  }) {
    calls.add('updateConfigs');
    if (mcpRunning || debugWsRunning) {
      throw StateError('本地服务运行中，不能更新配置');
    }
    if (mcpConfig != null) this.mcpConfig = mcpConfig;
    if (debugWsConfig != null) this.debugWsConfig = debugWsConfig;
  }
}

/// 读取始终失败的书源库：验证 findExistingSource 不吞异常。
class _ThrowingRepository implements BookSourceRepository {
  @override
  Future<BookSource?> getByUrl(String bookSourceUrl) async {
    throw StateError('磁盘读取失败');
  }

  @override
  Future<List<BookSource>> getAll() async {
    throw StateError('磁盘读取失败');
  }

  @override
  Future<void> save(BookSource source) async {
    throw StateError('磁盘读取失败');
  }

  @override
  Future<bool> deleteByUrl(String bookSourceUrl) async {
    throw StateError('磁盘读取失败');
  }

  @override
  Future<ImportResult> importJson(String jsonText) async {
    throw StateError('磁盘读取失败');
  }

  @override
  Future<String> exportJson({
    Iterable<String>? urls,
    bool pretty = true,
  }) async {
    throw StateError('磁盘读取失败');
  }

  @override
  Future<ValidationResult> validate(BookSource source) async {
    throw StateError('磁盘读取失败');
  }
}

class _ControllerHarness {
  _ControllerHarness({
    required this.drafts,
    required this.host,
    required this.credentials,
    required this.draftService,
    required this.repository,
    required this.storage,
    required this.controller,
    required this.services,
    required this.sourcesChanged,
  });

  final McpDraftTestHarness drafts;
  final FakeAgentHost host;
  final AgentCredentialsStore credentials;
  final SourceDraftService draftService;
  final FileBookSourceRepository repository;
  final InMemoryReaderStorage storage;
  final AgentIntegrationController controller;
  final AppServices services;

  /// 书架刷新回调被触发的次数。
  final int Function() sourcesChanged;
}

/// 构造控制器测试装配：真实草案服务 + 真实令牌文件 + fake 宿主 + 内存阅读存储。
Future<_ControllerHarness> _createHarness({
  bool failTokenWrites = false,
}) async {
  final drafts = await buildMcpDraftTestServices(
    routes: mcpVerifyRoutes(),
    rules: mcpVerifyRules(),
  );
  final flaky = _FlakyWrite(fail: failTokenWrites);
  final tokenStore = AtomicJsonStore(
    '${drafts.directory.path}${Platform.pathSeparator}tokens.v1.json',
    hooks: AtomicStoreHooks(writeFile: flaky.writeFile),
  );
  final credentials = await AgentCredentialsStore.open(tokenStore);
  final storage = InMemoryReaderStorage();
  final host = FakeAgentHost();
  var sourcesChangedCalls = 0;
  final controller = AgentIntegrationController(
    host: host,
    credentials: credentials,
    draftService: drafts.draftService,
    repository: drafts.repository,
    storage: storage,
    onSourcesChanged: () async {
      sourcesChangedCalls += 1;
    },
  );
  addTearDown(() async {
    controller.dispose();
    await credentials.close();
    await drafts.dispose();
  });
  return _ControllerHarness(
    drafts: drafts,
    host: host,
    credentials: credentials,
    draftService: drafts.draftService,
    repository: drafts.repository,
    storage: storage,
    controller: controller,
    services: drafts.services,
    sourcesChanged: () => sourcesChangedCalls,
  );
}

class _FlakyWrite {
  _FlakyWrite({this.fail = false});

  bool fail;

  Future<void> writeFile(File file, String contents) async {
    if (fail) {
      throw FileSystemException('注入令牌写盘失败', file.path);
    }
    await file.writeAsString(contents, flush: true);
  }
}

/// 读取可挂起的 ReaderStorage：用于验证 init 读取期间的开关切换竞态。
class _DelayedReaderStorage implements ReaderStorage {
  _DelayedReaderStorage({this.raw});

  final String? raw;
  final Completer<void> releaseRead = Completer<void>();
  final Map<String, String> _data = <String, String>{};

  Map<String, String> get snapshot => Map<String, String>.unmodifiable(_data);

  @override
  Future<String?> readString(String key) async {
    if (!releaseRead.isCompleted) {
      await releaseRead.future;
    }
    // 仅 legacy v1 键返回旧值，模拟升级前的持久化数据。
    return key == AgentModeSettings.legacyV1Key ? raw : null;
  }

  @override
  Future<void> writeString(String key, String value) async {
    _data[key] = value;
  }

  @override
  Future<void> remove(String key) async {
    _data.remove(key);
  }
}

Future<SourceDraft> _createVerifiedDraft(_ControllerHarness h) async {
  final draft = await h.draftService.createDraft(mcpVerifyCandidate());
  await h.draftService.verifyDraft(draft.id);
  return (await h.draftService.get(draft.id))!;
}

void main() {
  test('默认关闭：init 不启动宿主、不监听，且不把 token 写入 ReaderStorage', () async {
    final h = await _createHarness();
    await h.controller.init();

    expect(h.controller.enabled, isFalse);
    expect(h.controller.initialized, isTrue);
    expect(h.host.calls, isEmpty);
    expect(h.host.mcpRunning, isFalse);
    expect(h.host.debugWsRunning, isFalse);
    expect(h.storage.snapshot.containsKey(AgentModeSettings.v2Key), isFalse);

    await h.controller.setEnabled(true);
    expect(h.controller.mode, AgentMode.external);
    await h.controller.setEnabled(false);
    expect(h.controller.mode, AgentMode.off);
    expect(
      h.storage.snapshot.containsKey(AgentModeSettings.legacyV1Key),
      isFalse,
    );
    final raw = h.storage.snapshot[AgentModeSettings.v2Key]!;
    final decoded = jsonDecode(raw) as Map<String, dynamic>;
    expect(decoded, <String, Object?>{'schemaVersion': 2, 'mode': 'off'});
    expect(raw.contains('mcp-token-initial'), isFalse);
    expect(raw.contains(h.controller.mcpToken), isFalse);
    expect(raw.contains(h.controller.wsToken), isFalse);
  });

  test('setEnabled(true) 持久化并启动；新控制器同存储重启后自动启动', () async {
    final h = await _createHarness();
    await h.controller.init();
    await h.controller.setEnabled(true);

    expect(h.controller.mode, AgentMode.external);
    expect(h.host.mcpRunning, isTrue);
    expect(h.host.debugWsRunning, isTrue);
    expect(
      jsonDecode(h.storage.snapshot[AgentModeSettings.v2Key]!),
      <String, Object?>{'schemaVersion': 2, 'mode': 'external'},
    );

    final secondHost = FakeAgentHost();
    final second = AgentIntegrationController(
      host: secondHost,
      credentials: h.credentials,
      draftService: h.draftService,
      repository: h.repository,
      storage: h.storage,
    );
    addTearDown(second.dispose);
    await second.init();
    expect(second.enabled, isTrue);
    expect(secondHost.calls, <String>['start']);
    expect(secondHost.mcpRunning, isTrue);

    await h.controller.setEnabled(false);
    expect(h.controller.mode, AgentMode.off);
    expect(h.host.mcpRunning, isFalse);
    expect(
      jsonDecode(h.storage.snapshot[AgentModeSettings.v2Key]!),
      <String, Object?>{'schemaVersion': 2, 'mode': 'off'},
    );
  });

  test('启动失败保持 enabled=true 并暴露错误；retry 后恢复运行', () async {
    final h = await _createHarness();
    h.host.failStart = true;
    await h.controller.init();
    await h.controller.setEnabled(true);

    expect(h.controller.enabled, isTrue);
    expect(h.controller.mcpRunning, isFalse);
    expect(h.controller.mcpError, isNotNull);
    expect(h.controller.debugWsError, isNotNull);
    expect(h.controller.mcpError, contains('1236'));
    expect(
      jsonDecode(h.storage.snapshot[AgentModeSettings.v2Key]!),
      <String, Object?>{'schemaVersion': 2, 'mode': 'external'},
    );

    h.host.failStart = false;
    await h.controller.retry();
    expect(h.controller.mcpRunning, isTrue);
    expect(h.controller.mcpError, isNull);
    expect(h.controller.debugWsError, isNull);
  });

  test('宿主 start 意外抛错时不崩溃并记录 actionError', () async {
    final h = await _createHarness();
    h.host.throwOnStart = true;
    await h.controller.init();
    await h.controller.setEnabled(true);

    expect(h.controller.enabled, isTrue);
    expect(h.controller.actionError, isNotNull);
    expect(h.controller.mcpRunning, isFalse);
    h.controller.clearActionError();
    expect(h.controller.actionError, isNull);
  });

  test('rotateMcpToken：stop→轮换→updateConfigs→重启，WS Token 保持不变', () async {
    final h = await _createHarness();
    await h.controller.init();
    await h.controller.setEnabled(true);
    h.host.calls.clear();
    final oldMcp = h.controller.mcpToken;
    final oldWs = h.controller.wsToken;

    await h.controller.rotateMcpToken();

    expect(h.host.calls, <String>['stop', 'updateConfigs', 'start']);
    expect(h.controller.mcpToken, isNot(oldMcp));
    expect(h.controller.wsToken, oldWs);
    expect(h.host.mcpConfig.token, h.controller.mcpToken);
    expect(h.host.debugWsConfig.accessToken, oldWs);
    expect(h.host.mcpRunning, isTrue);
    expect(h.controller.lastSuccessMessage, '已轮换 MCP Token');
    // 持久化文件与新令牌一致。
    final reopened = await AgentCredentialsStore.open(
      AtomicJsonStore(
        '${h.drafts.directory.path}${Platform.pathSeparator}tokens.v1.json',
      ),
    );
    addTearDown(reopened.close);
    expect(reopened.current.mcpToken, h.controller.mcpToken);
    expect(reopened.current.wsToken, oldWs);
  });

  test('rotateWsToken：只更换 WS Token，MCP Token 保持不变', () async {
    final h = await _createHarness();
    await h.controller.init();
    await h.controller.setEnabled(true);
    h.host.calls.clear();
    final oldMcp = h.controller.mcpToken;
    final oldWs = h.controller.wsToken;

    await h.controller.rotateWsToken();

    expect(h.host.calls, <String>['stop', 'updateConfigs', 'start']);
    expect(h.controller.wsToken, isNot(oldWs));
    expect(h.controller.mcpToken, oldMcp);
    expect(h.host.debugWsConfig.accessToken, h.controller.wsToken);
    expect(h.host.mcpConfig.token, oldMcp);
    expect(h.host.mcpRunning, isTrue);
    expect(h.controller.lastSuccessMessage, '已轮换调试 WS Token');
  });

  test('setMode 进行中调 rotateMcpToken：排队执行不被丢弃，令牌写回宿主', () async {
    final h = await _createHarness();
    await h.controller.init();
    final oldMcp = h.controller.mcpToken;
    h.host.calls.clear();

    final switching = h.controller.setMode(AgentMode.external);
    final rotating = h.controller.rotateMcpToken();
    await Future.wait(<Future<void>>[switching, rotating]);

    expect(h.controller.mode, AgentMode.external);
    expect(h.controller.mcpToken, isNot(oldMcp));
    expect(h.host.mcpConfig.token, h.controller.mcpToken);
    expect(h.host.mcpRunning, isTrue);
    expect(h.host.calls, <String>['start', 'stop', 'updateConfigs', 'start']);
    expect(h.controller.actionError, isNull);
    expect(h.controller.lastSuccessMessage, '已轮换 MCP Token');
    expect(h.controller.busy, isFalse);
  });

  test('模式持久化写盘失败（isDegraded）→ 提示模式可能无法在重启后保留', () async {
    final root = await Directory.systemTemp.createTemp('legado_degraded_');
    addTearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });
    // 用一个已存在的文件路径当目录：Directory.create 必然失败，触发降级保存。
    final blocker = File('${root.path}${Platform.pathSeparator}blocked');
    await blocker.writeAsString('x');
    final storage = FileReaderStorage(Directory(blocker.path));
    final drafts = await buildMcpDraftTestServices(
      routes: mcpVerifyRoutes(),
      rules: mcpVerifyRules(),
    );
    final credentials = await AgentCredentialsStore.open(
      AtomicJsonStore(
        '${drafts.directory.path}${Platform.pathSeparator}tokens.v1.json',
      ),
    );
    final host = FakeAgentHost();
    final controller = AgentIntegrationController(
      host: host,
      credentials: credentials,
      draftService: drafts.draftService,
      repository: drafts.repository,
      storage: storage,
    );
    addTearDown(() async {
      controller.dispose();
      await credentials.close();
      await drafts.dispose();
    });

    await controller.init();
    await controller.setMode(AgentMode.external);

    expect(storage.isDegraded, isTrue);
    expect(controller.actionError, '存储不可持久化：模式可能无法在重启后保留');
    expect(controller.mode, AgentMode.external);
    expect(host.mcpRunning, isTrue);
  });

  test('rotate 写盘失败：令牌不变、保持启用并按旧配置重启，记录 actionError', () async {
    final h = await _createHarness();
    await h.controller.init();
    await h.controller.setEnabled(true);
    final oldMcp = h.controller.mcpToken;
    final oldWs = h.controller.wsToken;
    // 让后续令牌写盘失败（先允许首次打开时生成令牌）。
    final flaky = _FlakyWrite();
    // 重新打开一个带失败 hook 的存储验证失败路径。
    final failingStore = AtomicJsonStore(
      '${h.drafts.directory.path}${Platform.pathSeparator}tokens-fail.v1.json',
      hooks: AtomicStoreHooks(writeFile: flaky.writeFile),
    );
    final failingCreds = await AgentCredentialsStore.open(failingStore);
    // 关闭存储会把注入的写错误再次上抛，这里吞掉（测试断言的是控制器行为）。
    addTearDown(() async {
      try {
        await failingCreds.close();
      } catch (_) {}
    });
    flaky.fail = true;
    // 宿主初始配置与凭证存储当前值一致（真实接线由 AppRuntime 保证）。
    final host2 = FakeAgentHost(
      mcpConfig: McpServerConfig(token: failingCreds.current.mcpToken),
      debugWsConfig: DebugWsConfig(
        accessToken: failingCreds.current.wsToken,
        tokenRequired: true,
      ),
    );
    final c2 = AgentIntegrationController(
      host: host2,
      credentials: failingCreds,
      draftService: h.draftService,
      repository: h.repository,
      storage: h.storage,
    );
    addTearDown(c2.dispose);
    await c2.init();
    expect(c2.enabled, isTrue);
    host2.calls.clear();
    final before = c2.mcpToken;

    await c2.rotateMcpToken();

    expect(c2.actionError, isNotNull);
    expect(c2.enabled, isTrue);
    expect(c2.mcpToken, before);
    expect(host2.mcpConfig.token, before);
    expect(host2.calls, <String>['stop', 'start']);
    expect(host2.mcpRunning, isTrue);
    // 原控制器令牌保持原样（未受影响）。
    expect(h.controller.mcpToken, oldMcp);
    expect(h.controller.wsToken, oldWs);
  });

  test('confirmDraft 成功：刷新草案、触发书架刷新并保存书源', () async {
    final h = await _createHarness();
    await h.controller.init();
    final draft = await _createVerifiedDraft(h);
    await h.controller.refreshDrafts();
    expect(h.controller.drafts.single.status, DraftStatus.verified);
    expect(h.controller.isConfirmEnabled(h.controller.drafts.single), isTrue);
    expect(h.controller.pendingCount, 1);

    await h.controller.confirmDraft(h.controller.drafts.single);

    expect(h.controller.actionError, isNull);
    expect(h.controller.lastSuccessMessage, '已保存书源 候选源');
    expect(h.controller.drafts.single.status, DraftStatus.applied);
    expect(h.controller.drafts.single.applied, isTrue);
    expect(h.controller.pendingCount, 0);
    expect(h.sourcesChanged(), 1);
    expect(await h.repository.getByUrl(mcpVerifyCandidateUrl), isNotNull);
    expect(draft.id, isNotEmpty);
  });

  test('confirmDraft 遇到书源库变化：可读提示且不崩溃，草案变为 stale', () async {
    final h = await _createHarness();
    await h.controller.init();
    await _createVerifiedDraft(h);
    await h.controller.refreshDrafts();
    // 另一处修改书源库，使 revision 前进。
    await h.repository.save(mcpVerifyCandidate());
    await h.repository.deleteByUrl(mcpVerifyCandidateUrl);
    await h.repository.save(mcpVerifyCandidate());

    await h.controller.confirmDraft(h.controller.drafts.single);

    expect(h.controller.actionError, contains('书源库已变化'));
    expect(h.controller.drafts.single.status, DraftStatus.stale);
    expect(h.controller.isConfirmEnabled(h.controller.drafts.single), isFalse);
    expect(h.controller.pendingCount, 1);
    expect(h.sourcesChanged(), 1);
  });

  test('confirmDraft 对未验证草案给出原因且不崩溃', () async {
    final h = await _createHarness();
    await h.controller.init();
    await h.draftService.createDraft(mcpVerifyCandidate());
    await h.controller.refreshDrafts();

    final draft = h.controller.drafts.single;
    expect(draft.status, DraftStatus.unverified);
    expect(h.controller.isConfirmEnabled(draft), isFalse);
    expect(h.controller.confirmDisabledReason(draft), '请先完成调试验证');

    await h.controller.confirmDraft(draft);
    expect(h.controller.actionError, isNotNull);
    expect(h.controller.actionError, isNot(contains('Exception')));
    expect(h.sourcesChanged(), 0);
  });

  test('verifyDraft 后草案状态更新为已验证，未验证时不可确认', () async {
    final h = await _createHarness();
    await h.controller.init();
    final created = await h.draftService.createDraft(mcpVerifyCandidate());
    await h.controller.refreshDrafts();
    expect(h.controller.isConfirmEnabled(h.controller.drafts.single), isFalse);

    await h.controller.verifyDraft(created.id);

    final updated = h.controller.drafts.single;
    expect(updated.status, DraftStatus.verified);
    expect(updated.verification, isNotNull);
    expect(updated.verification!.verified, isTrue);
    expect(h.controller.isConfirmEnabled(updated), isTrue);
    expect(h.controller.confirmDisabledReason(updated), isNull);
    expect(h.controller.lastSuccessMessage, '调试验证通过');
  });

  test('pendingCount 与 cancelDraft：取消后草案移除、计数归零', () async {
    final h = await _createHarness();
    await h.controller.init();
    await h.draftService.createDraft(mcpVerifyCandidate());
    // 同一 URL 会被改写为删除草案，因此用另一个 URL 创建独立的删除草案。
    await h.draftService.createDeleteDraft('https://example.test/other');
    await h.controller.refreshDrafts();
    expect(h.controller.drafts, hasLength(2));
    expect(h.controller.pendingCount, 2);

    final deleteDraft = h.controller.drafts.firstWhere(
      (d) => d.operation == DraftOperation.delete,
    );
    await h.controller.cancelDraft(deleteDraft.id);

    expect(h.controller.drafts, hasLength(1));
    expect(h.controller.pendingCount, 1);
    expect(h.controller.lastSuccessMessage, '已取消草案');
  });

  test('delete 草案确认成功：提示已删除书源（名称或 URL 回退）', () async {
    final h = await _createHarness();
    await h.controller.init();
    await h.repository.save(mcpVerifyCandidate());
    final del = await h.draftService.createDeleteDraft(mcpVerifyCandidateUrl);
    await h.draftService.verifyDraft(del.id);
    await h.controller.refreshDrafts();

    await h.controller.confirmDraft(h.controller.drafts.single);

    expect(h.controller.actionError, isNull);
    expect(h.controller.lastSuccessMessage, '已删除书源 候选源');
    expect(await h.repository.getByUrl(mcpVerifyCandidateUrl), isNull);

    // 名称缺省时回退到草案的 bookSourceUrl 字段。
    const missingUrl = 'https://example.test/missing';
    final missing = await h.draftService.createDeleteDraft(missingUrl);
    await h.draftService.verifyDraft(missing.id);
    await h.controller.refreshDrafts();
    final missingDraft = h.controller.drafts.firstWhere(
      (d) => d.id == missing.id,
    );
    expect(missingDraft.name, isEmpty);
    await h.controller.confirmDraft(missingDraft);
    expect(h.controller.lastSuccessMessage, '已删除书源 $missingUrl');
  });

  test('applied 草案不可确认：isConfirmEnabled 显式为 false', () async {
    final h = await _createHarness();
    await h.controller.init();
    await _createVerifiedDraft(h);
    await h.controller.refreshDrafts();
    await h.controller.confirmDraft(h.controller.drafts.single);
    final applied = h.controller.drafts.single;
    expect(applied.applied, isTrue);
    expect(applied.status, DraftStatus.applied);
    expect(h.controller.isConfirmEnabled(applied), isFalse);
    expect(h.controller.pendingCount, 0);

    // 即使 applied 标志与 status 单独出现，也不能确认。
    final verify = applied.copyWith(
      applied: false,
      status: DraftStatus.verified,
      verification: null,
    );
    expect(h.controller.isConfirmEnabled(verify), isFalse);
    final statusOnlyApplied = verify.copyWith(
      applied: true,
      status: DraftStatus.verified,
    );
    // 无 verification 时本就不可确认；另测 status==applied 的显式分支。
    expect(
      h.controller.isConfirmEnabled(
        applied.copyWith(applied: false, status: DraftStatus.applied),
      ),
      isFalse,
    );
    expect(statusOnlyApplied.applied, isTrue);
  });

  test('findExistingSource 读取失败：设置 actionError 并抛出，不返回 null', () async {
    final h = await _createHarness();
    final controller = AgentIntegrationController(
      host: h.host,
      credentials: h.credentials,
      draftService: h.draftService,
      repository: _ThrowingRepository(),
      storage: h.storage,
    );
    addTearDown(controller.dispose);

    await expectLater(
      controller.findExistingSource(mcpVerifyCandidateUrl),
      throwsStateError,
    );
    expect(controller.actionError, contains('读取书源库失败'));
    expect(controller.actionError, contains('磁盘读取失败'));

    // 不存在时仍正常返回 null。
    expect(
      await h.controller.findExistingSource('https://example.test/none'),
      isNull,
    );
  });

  test('ServiceHost.updateConfigs：运行中抛 StateError，停止后可更新', () async {
    final drafts = await buildMcpDraftTestServices();
    addTearDown(drafts.dispose);
    final host = ServiceHost(
      services: drafts.services,
      mcpConfig: const McpServerConfig(port: 0, token: 'mcp-a'),
      debugWsConfig: const DebugWsConfig(
        port: 0,
        accessToken: 'ws-a',
        tokenRequired: true,
      ),
    );
    expect(host.mcpConfig.token, 'mcp-a');
    expect(host.debugWsConfig.accessToken, 'ws-a');
    await host.start();
    try {
      expect(host.mcpRunning, isTrue);
      expect(
        () => host.updateConfigs(
          mcpConfig: const McpServerConfig(port: 0, token: 'mcp-b'),
        ),
        throwsStateError,
      );
    } finally {
      await host.stop();
    }
    host.updateConfigs(
      mcpConfig: const McpServerConfig(port: 0, token: 'mcp-b'),
      debugWsConfig: const DebugWsConfig(
        port: 0,
        accessToken: 'ws-b',
        tokenRequired: true,
      ),
    );
    expect(host.mcpConfig.token, 'mcp-b');
    expect(host.debugWsConfig.accessToken, 'ws-b');
    // 更新后可按新配置重新启动。
    await host.start();
    expect(host.mcpRunning, isTrue);
    expect(host.debugWsRunning, isTrue);
    await host.stop();
  });

  test('refreshDrafts 并发调用：只应用最新结果且不抛错', () async {
    final h = await _createHarness();
    await h.controller.init();
    await h.draftService.createDraft(mcpVerifyCandidate());

    await Future.wait(<Future<void>>[
      h.controller.refreshDrafts(),
      h.controller.refreshDrafts(),
    ]);

    expect(h.controller.drafts, hasLength(1));
    expect(h.controller.actionError, isNull);
  });

  test('init 读取期间用户切换开关：磁盘旧值不覆盖用户操作', () async {
    final h = await _createHarness();
    final storage = _DelayedReaderStorage(raw: '{"enabled":false}');
    final host = FakeAgentHost();
    final controller = AgentIntegrationController(
      host: host,
      credentials: h.credentials,
      draftService: h.draftService,
      repository: h.repository,
      storage: storage,
    );
    addTearDown(controller.dispose);

    final initFuture = controller.init();
    await Future<void>.delayed(Duration.zero);
    expect(controller.initialized, isFalse);

    // 读取尚未返回时用户显式开启。
    await controller.setEnabled(true);
    expect(controller.enabled, isTrue);
    expect(host.mcpRunning, isTrue);

    storage.releaseRead.complete();
    await initFuture;

    expect(controller.initialized, isTrue);
    expect(controller.mode, AgentMode.external);
    expect(
      jsonDecode(storage.snapshot[AgentModeSettings.v2Key]!),
      <String, Object?>{'schemaVersion': 2, 'mode': 'external'},
    );
    expect(
      storage.snapshot.containsKey(AgentModeSettings.legacyV1Key),
      isFalse,
    );
  });

  test('confirmDraft 通用 catch：applied 落盘失败仍触发书架刷新', () async {
    final dir = await Directory.systemTemp.createTemp('legado_confirm_notify_');
    final sep = Platform.pathSeparator;
    var failApplied = false;
    final draftsStore = AtomicJsonStore(
      '${dir.path}${sep}drafts.v1.json',
      hooks: AtomicStoreHooks(
        writeFile: (file, contents) async {
          final path = file.path.replaceAll('\\', '/');
          if (failApplied &&
              path.contains('drafts.v1.json') &&
              contents.contains('"status":"applied"')) {
            throw FileSystemException('注入 applied 写盘失败', file.path);
          }
          await file.writeAsString(contents, flush: true);
        },
      ),
    );
    final sourcesStore = AtomicJsonStore('${dir.path}${sep}sources.v1.json');
    final repository = await FileBookSourceRepository.open(sourcesStore);
    final seeded = createDefaultAppServices(
      config: mcpTestServicesConfig,
      repository: repository,
      innerHttpClient: FakeSourceHttpClient(mcpVerifyRoutes()),
      ruleEngine: FakeRuleEngine(keyedRules(mcpVerifyRules())),
    );
    final draftService = await SourceDraftService.open(
      store: draftsStore,
      repository: repository,
      debugger: seeded.debugger,
      searchKeyword: mcpTestServicesConfig.checkerSearchKeyword,
    );
    final services = AppServices(
      repository: seeded.repository,
      validator: seeded.validator,
      ruleEngine: seeded.ruleEngine,
      cookieStore: seeded.cookieStore,
      httpLogStore: seeded.httpLogStore,
      httpClient: seeded.httpClient,
      parser: seeded.parser,
      debugger: seeded.debugger,
      checker: seeded.checker,
      draftService: draftService,
    );
    final credentials = await AgentCredentialsStore.open(
      AtomicJsonStore('${dir.path}${sep}tokens.v1.json'),
    );
    var bookRefreshCalls = 0;
    final controller = AgentIntegrationController(
      host: FakeAgentHost(),
      credentials: credentials,
      draftService: draftService,
      repository: repository,
      storage: InMemoryReaderStorage(),
      onSourcesChanged: () async {
        bookRefreshCalls += 1;
      },
    );
    addTearDown(() async {
      controller.dispose();
      try {
        await draftService.flush();
      } catch (_) {}
      services.close();
      await credentials.close();
      try {
        await draftsStore.close();
      } catch (_) {}
      try {
        await sourcesStore.close();
      } catch (_) {}
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    });

    final draft = await draftService.createDraft(mcpVerifyCandidate());
    await draftService.verifyDraft(draft.id);
    await controller.refreshDrafts();
    failApplied = true;

    await controller.confirmDraft(controller.drafts.single);

    expect(controller.actionError, isNotNull);
    expect(bookRefreshCalls, 1);
    // 仓库已提交但 applied 落盘失败：草案未 applied，重试可自愈。
    expect((await draftService.get(draft.id))!.applied, isFalse);
  });

  group('三态模式与内嵌 dsh 启动流程', () {
    test('旧版 v1 enabled=true 迁移为 external：写 v2、移除 v1 并启动本地服务', () async {
      final h = await _createEmbeddedHarness(
        initialStorage: <String, String>{
          AgentModeSettings.legacyV1Key: '{"enabled":true}',
        },
      );
      await h.controller.init();

      expect(h.controller.mode, AgentMode.external);
      expect(h.controller.enabled, isTrue);
      expect(h.host.mcpRunning, isTrue);
      expect(h.host.debugWsRunning, isTrue);
      expect(
        h.storage.snapshot[AgentModeSettings.v2Key],
        AgentModeSettings.encode(AgentMode.external),
      );
      expect(
        h.storage.snapshot.containsKey(AgentModeSettings.legacyV1Key),
        isFalse,
      );
    });

    test('损坏的 v2 不回落 v1：视为关闭且不启动本地服务', () async {
      final h = await _createEmbeddedHarness(
        initialStorage: <String, String>{
          AgentModeSettings.v2Key: '{bad json',
          AgentModeSettings.legacyV1Key: '{"enabled":true}',
        },
      );
      await h.controller.init();

      expect(h.controller.mode, AgentMode.off);
      expect(h.host.mcpRunning, isFalse);
      expect(h.host.calls, isEmpty);
    });

    test('embedded 启动成功：本地服务 + 运行时定位 + 启动参数（端点/令牌/路径/apiKey）', () async {
      final h = await _createEmbeddedHarness(initialApiKey: 'sk-test-key');
      await h.controller.init();
      await h.controller.setMode(AgentMode.embedded);

      expect(h.controller.mode, AgentMode.embedded);
      expect(h.controller.embeddedError, isNull);
      expect(h.controller.embeddedReady, isTrue);
      expect(h.controller.embeddedHostState, AgentHostState.ready);
      expect(h.host.mcpRunning, isTrue);
      expect(h.host.debugWsRunning, isTrue);
      expect(h.inners, hasLength(1));

      final config = h.inners.single.configs.single;
      expect(config.apiKey, 'sk-test-key');
      expect(
        config.mcpEndpoint,
        'http://127.0.0.1:${h.host.mcpPort}${h.host.mcpConfig.path}',
      );
      expect(config.mcpToken, h.credentials.current.mcpToken);
      expect(config.dshHome, h.layout.dshHomeDirectory);
      expect(config.workingDirectory, h.layout.workspaceDirectory);
      expect(config.patchesDirectory, h.layout.patchesDirectory);
      expect(
        config.environment[AgentHostEnvironmentKeys.dshHome],
        h.layout.dshHomeDirectory,
      );
      expect(
        config.environment[AgentModelConfig.defaultCredentialRef],
        'sk-test-key',
      );
      expect(
        h.storage.snapshot[AgentModeSettings.v2Key],
        AgentModeSettings.encode(AgentMode.embedded),
      );
    });

    test('未配置 API Key 仍可启动：apiKey 为空且不注入凭证环境变量', () async {
      final h = await _createEmbeddedHarness();
      await h.controller.init();
      await h.controller.setMode(AgentMode.embedded);

      expect(h.controller.embeddedReady, isTrue);
      final config = h.inners.single.configs.single;
      expect(config.apiKey, isNull);
      expect(
        config.environment.containsKey(AgentModelConfig.defaultCredentialRef),
        isFalse,
      );
    });

    test('缺少运行时清单 → embeddedError 且保留 embedded 模式可重试', () async {
      final h = await _createEmbeddedHarness(withManifest: false);
      await h.controller.init();
      await h.controller.setMode(AgentMode.embedded);

      expect(h.controller.mode, AgentMode.embedded);
      expect(h.controller.embeddedError, '缺少内嵌 Agent 运行时清单');
      expect(h.controller.embeddedReady, isFalse);
      expect(h.inners, isEmpty);

      await h.controller.retryEmbedded();
      expect(h.controller.embeddedError, '缺少内嵌 Agent 运行时清单');
      expect(h.controller.mode, AgentMode.embedded);
    });

    test('runtime 未安装：setMode(embedded) 只读不下载，仅提示待确认', () async {
      final h = await _createEmbeddedHarness();
      var installed = false;
      h.locator.onLocate = () async => installed ? _resolvedRuntime : null;
      h.installer.onInstall = (manifest, onProgress) async => installed = true;

      await h.controller.init();
      await h.controller.setMode(AgentMode.embedded);

      expect(h.installer.installCalls, 0, reason: '切换模式不得触发下载');
      expect(h.controller.mode, AgentMode.embedded);
      expect(h.controller.embeddedReady, isFalse);
      expect(h.controller.embeddedError, '尚未安装内嵌 Agent 运行时，请确认下载并安装');
      expect(h.controller.installNeedsConfirmation, isTrue);
      final condition = h.controller.installCondition;
      expect(condition, isNotNull);
      expect(condition!.status, AgentInstallStatus.installable);
      expect(condition.canInstall, isTrue);
      expect(condition.installed, isFalse);
      expect(condition.targetVersion, '0.3.0-rc.2');
      expect(condition.targetPlatform, 'win');
      expect(condition.targetArch, 'x64');
      expect(condition.downloadBytes, 91234085);
      expect(h.inners, isEmpty);
      expect(h.controller.runtimeInstallProgress, isNull);
    });

    test('确认后首装：confirmEmbeddedInstall 安装、报告进度并启动内嵌宿主', () async {
      final h = await _createEmbeddedHarness();
      var installed = false;
      h.locator.onLocate = () async => installed ? _resolvedRuntime : null;
      h.installer.onInstall = (manifest, onProgress) async {
        onProgress?.call(
          const AgentRuntimeInstallProgress(
            phase: AgentRuntimeInstallPhase.downloading,
            receivedBytes: 512,
            totalBytes: 2048,
            message: '正在下载运行时',
          ),
        );
        onProgress?.call(
          const AgentRuntimeInstallProgress(
            phase: AgentRuntimeInstallPhase.extracting,
            message: '正在解压运行时',
          ),
        );
        installed = true;
      };
      final seen = <AgentRuntimeInstallProgress>[];
      h.controller.addListener(() {
        final progress = h.controller.runtimeInstallProgress;
        if (progress != null) seen.add(progress);
      });
      await h.controller.init();
      await h.controller.setMode(AgentMode.embedded);
      expect(h.installer.installCalls, 0, reason: '确认前不得下载');

      await h.controller.confirmEmbeddedInstall();

      expect(h.installer.installCalls, 1);
      expect(h.locator.calls, 3);
      expect(h.controller.embeddedReady, isTrue);
      expect(h.controller.embeddedError, isNull);
      expect(h.controller.installNeedsConfirmation, isFalse);
      final condition = h.controller.installCondition!;
      expect(condition.status, AgentInstallStatus.installed);
      expect(condition.installed, isTrue);
      expect(condition.installedVersion, '0.3.0');
      expect(condition.targetPlatform, 'win');
      expect(h.controller.runtimeInstallProgress, isNull);
      expect(seen.any((p) => p.fraction == 0.25), isTrue);
      expect(seen.any((p) => p.message == '正在解压运行时'), isTrue);
      expect(h.inners, hasLength(1));
    });

    test('确认首装失败 → embeddedError 脱敏且可重试；再次确认后安装并启动成功', () async {
      final h = await _createEmbeddedHarness();
      var installed = false;
      h.locator.onLocate = () async => installed ? _resolvedRuntime : null;
      h.installer.onInstall = (manifest, onProgress) async {
        if (h.installer.installCalls == 1) {
          throw AgentHostException(
            AgentHostErrorCode.runtimeDownloadFailed,
            '下载失败 token=${h.credentials.current.mcpToken}',
          );
        }
        installed = true;
      };

      await h.controller.init();
      await h.controller.setMode(AgentMode.embedded);
      expect(h.installer.installCalls, 0);

      await h.controller.confirmEmbeddedInstall();

      expect(h.installer.installCalls, 1);
      expect(h.controller.embeddedReady, isFalse);
      final error = h.controller.embeddedError!;
      expect(error, contains('下载内嵌 Agent 运行时失败'));
      expect(error, contains('下载失败 token=***'));
      expect(error, isNot(contains(h.credentials.current.mcpToken)));
      expect(h.controller.runtimeInstallProgress, isNull);
      expect(h.controller.installingRuntime, isFalse);
      expect(h.controller.installNeedsConfirmation, isTrue);
      expect(h.controller.installCondition!.canInstall, isTrue);
      expect(h.inners, isEmpty);

      await h.controller.confirmEmbeddedInstall();
      expect(h.installer.installCalls, 2);
      expect(h.controller.embeddedError, isNull);
      expect(h.controller.embeddedReady, isTrue);
      expect(h.controller.installNeedsConfirmation, isFalse);
      expect(h.controller.installCondition!.installed, isTrue);
    });

    test('locator 抛环境变量无效 → embeddedError 且不触发自动安装', () async {
      final h = await _createEmbeddedHarness();
      h.locator.error = AgentHostException(
        AgentHostErrorCode.runtimeEnvironmentPathInvalid,
        r'C:\missing\dsh.exe 不存在',
      );
      await h.controller.init();
      await h.controller.setMode(AgentMode.embedded);

      expect(h.installer.installCalls, 0);
      expect(h.controller.embeddedError, contains('LEGADO_DSH_PATH 无效'));
      expect(h.controller.embeddedError, contains(r'C:\missing\dsh.exe'));
      expect(h.controller.embeddedReady, isFalse);
    });

    test('能力可用但清单平台与当前平台不匹配 → 提示清单不匹配且不下载', () async {
      final json = File('assets/dsh/runtime-manifest.json')
          .readAsStringSync()
          .replaceFirst('"platform": "win"', '"platform": "plan9"');
      final h = await _createEmbeddedHarness(manifestJson: json);
      h.locator.result = null;
      await h.controller.init();
      await h.controller.setMode(AgentMode.embedded);

      expect(h.installer.installCalls, 0);
      expect(
        h.controller.embeddedError,
        '内嵌 Agent 运行时清单与当前平台不匹配（平台：plan9，架构：x64）',
      );
      expect(h.inners, isEmpty);
    });

    test('模拟 Linux 平台 + Windows x64 清单 → 拒绝安装且 installer 不执行', () async {
      final h = await _createEmbeddedHarness(operatingSystem: 'linux');
      h.locator.result = null;
      await h.controller.init();
      await h.controller.setMode(AgentMode.embedded);

      expect(h.installer.installCalls, 0);
      expect(
        h.controller.embeddedError,
        '当前平台暂无内嵌 Agent 运行时（支持 Android 与 Windows x64）',
      );
      expect(h.controller.embeddedReady, isFalse);
      expect(h.inners, isEmpty);
    });

    test('macOS/Linux 已安装运行时或环境变量命中都不得启动内嵌宿主', () async {
      for (final os in <String>['macos', 'linux']) {
        // 场景一：locator 能定位到「已安装」的运行时。
        final installed = await _createEmbeddedHarness(operatingSystem: os);
        installed.locator.result = _resolvedRuntime;
        await installed.controller.init();
        await installed.controller.setMode(AgentMode.embedded);

        expect(installed.controller.embeddedReady, isFalse, reason: os);
        expect(
          installed.controller.embeddedError,
          '当前平台暂无内嵌 Agent 运行时（支持 Android 与 Windows x64）',
          reason: os,
        );
        expect(installed.locator.calls, 0, reason: '$os 不做 locate 判定');
        expect(installed.installer.installCalls, 0, reason: os);
        expect(installed.inners, isEmpty, reason: os);

        // 场景二：LEGADO_DSH_PATH 指向的运行时本可命中（locator 抛环境变量错）。
        final envHit = await _createEmbeddedHarness(operatingSystem: os);
        envHit.locator.error = AgentHostException(
          AgentHostErrorCode.runtimeEnvironmentPathInvalid,
          r'/missing/dsh 不存在',
        );
        await envHit.controller.init();
        await envHit.controller.setMode(AgentMode.embedded);

        expect(envHit.controller.embeddedReady, isFalse, reason: os);
        expect(
          envHit.controller.embeddedError,
          '当前平台暂无内嵌 Agent 运行时（支持 Android 与 Windows x64）',
          reason: os,
        );
        expect(
          envHit.controller.embeddedError,
          isNot(contains('LEGADO_DSH_PATH')),
        );
        expect(envHit.locator.calls, 0, reason: '$os 不做 locate 判定');
        expect(envHit.installer.installCalls, 0, reason: os);
        expect(envHit.inners, isEmpty, reason: os);
      }
    });

    test('宿主启动失败 → embeddedError；重试后成功', () async {
      final h = await _createEmbeddedHarness();
      h.pendingStartError = AgentHostException(
        AgentHostErrorCode.unknown,
        '模拟启动失败',
      );
      await h.controller.init();
      await h.controller.setMode(AgentMode.embedded);

      expect(h.controller.embeddedReady, isFalse);
      expect(h.controller.embeddedError, contains('启动内嵌 Agent 失败'));
      expect(h.controller.embeddedError, contains('模拟启动失败'));
      expect(h.controller.mode, AgentMode.embedded);
      expect(h.inners, hasLength(1));

      await h.controller.retryEmbedded();
      expect(h.controller.embeddedError, isNull);
      expect(h.controller.embeddedReady, isTrue);
      expect(h.inners, hasLength(2));
    });

    test('模型配置读取失败 → embeddedError 且不启动宿主', () async {
      final h = await _createEmbeddedHarness(
        configStore: _ThrowingConfigStore(),
      );
      await h.controller.init();
      await h.controller.setMode(AgentMode.embedded);

      expect(h.controller.embeddedError, contains('读取内嵌 Agent 模型配置失败'));
      expect(h.controller.embeddedError, contains('配置损坏'));
      expect(h.inners, isEmpty);
    });

    test('离开 embedded：停止内嵌宿主并释放会话控制器；本地服务随模式启停', () async {
      final h = await _createEmbeddedHarness(initialApiKey: 'sk-1');
      await h.controller.init();
      await h.controller.setMode(AgentMode.embedded);
      final chat = h.controller.ensureChatController();
      expect(h.controller.chatController, same(chat));
      expect(h.controller.ensureChatController(), same(chat));
      final inner = h.inners.single;

      await h.controller.setMode(AgentMode.external);
      expect(h.controller.mode, AgentMode.external);
      expect(h.controller.chatController, isNull);
      expect(h.controller.embeddedHostState, AgentHostState.stopped);
      expect(h.controller.embeddedError, isNull);
      expect(inner.calls, contains('close'));
      expect(h.host.mcpRunning, isTrue);

      await h.controller.setMode(AgentMode.off);
      expect(h.controller.mode, AgentMode.off);
      expect(h.host.mcpRunning, isFalse);
      expect(h.host.calls, contains('stop'));
    });

    test('模型配置保存后按新 apiKey 重启内嵌宿主；重启失败写回 errorText', () async {
      final h = await _createEmbeddedHarness(initialApiKey: 'sk-old');
      await h.controller.init();
      await h.controller.setMode(AgentMode.embedded);
      final chat = h.controller.ensureChatController();

      await chat.applyModelConfig(
        const AgentModelConfig(model: 'deepseek-v4-flash'),
        newApiKey: 'sk-new',
      );
      expect(h.inners, hasLength(2));
      expect(h.inners.first.calls, contains('close'));
      expect(h.inners.last.configs.single.apiKey, 'sk-new');
      expect(h.controller.embeddedReady, isTrue);
      expect(chat.errorText, isNull);

      // 再次保存但重启失败：7G 把错误写入 errorText，配置仍已保存。
      h.pendingStartError = AgentHostException(
        AgentHostErrorCode.unknown,
        '模拟重启失败',
      );
      await chat.applyModelConfig(
        const AgentModelConfig(model: 'deepseek-v4-flash'),
        newApiKey: 'sk-newer',
      );
      expect(chat.errorText, isNotNull);
      expect(chat.errorText, contains('重启内嵌 Agent 失败'));
      expect(h.controller.embeddedError, contains('模拟重启失败'));
    });

    test('并发 setMode 串行：embedded 后紧跟 off，最终为 off 且宿主已停止', () async {
      final h = await _createEmbeddedHarness(initialApiKey: 'sk-1');
      await h.controller.init();
      final first = h.controller.setMode(AgentMode.embedded);
      final second = h.controller.setMode(AgentMode.off);
      await Future.wait(<Future<void>>[first, second]);

      expect(h.controller.mode, AgentMode.off);
      expect(h.host.mcpRunning, isFalse);
      expect(h.controller.embeddedHostState, AgentHostState.stopped);
      expect(h.controller.embeddedError, isNull);
      expect(
        h.storage.snapshot[AgentModeSettings.v2Key],
        AgentModeSettings.encode(AgentMode.off),
      );
    });

    test('重复 setMode(embedded) 幂等：已就绪时不重复启动', () async {
      final h = await _createEmbeddedHarness(initialApiKey: 'sk-1');
      await h.controller.init();
      await h.controller.setMode(AgentMode.embedded);
      await h.controller.setMode(AgentMode.embedded);

      expect(h.inners, hasLength(1));
      expect(h.inners.single.configs, hasLength(1));
      expect(h.controller.embeddedReady, isTrue);
    });

    test('retry() 在内嵌模式下重跑内嵌启动流程', () async {
      final h = await _createEmbeddedHarness(initialApiKey: 'sk-1');
      h.pendingStartError = AgentHostException(
        AgentHostErrorCode.unknown,
        '模拟启动失败',
      );
      await h.controller.init();
      await h.controller.setMode(AgentMode.embedded);
      expect(h.controller.embeddedReady, isFalse);
      expect(h.inners, hasLength(1));

      await h.controller.retry();

      expect(h.controller.embeddedError, isNull);
      expect(h.controller.embeddedReady, isTrue);
      expect(h.inners, hasLength(2));
      expect(h.controller.busy, isFalse);
      expect(h.controller.actionError, isNull);
    });

    test('首装进行中 retry 与重复确认被操作锁忽略：不并发安装，完成后内嵌就绪', () async {
      final h = await _createEmbeddedHarness();
      final release = Completer<void>();
      var installed = false;
      h.locator.result = null;
      h.locator.onLocate = () async => installed ? _resolvedRuntime : null;
      h.installer.onInstall = (manifest, onProgress) async {
        onProgress?.call(
          const AgentRuntimeInstallProgress(
            phase: AgentRuntimeInstallPhase.downloading,
            message: '下载中…',
          ),
        );
        await release.future;
      };
      await h.controller.init();
      await h.controller.setMode(AgentMode.embedded);
      expect(h.installer.installCalls, 0);

      final confirming = h.controller.confirmEmbeddedInstall();
      for (var i = 0; i < 50 && h.installer.installCalls == 0; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      expect(h.installer.installCalls, 1);
      expect(h.controller.installingRuntime, isTrue);
      expect(h.controller.busy, isTrue);

      // 安装进行中：重试与重复确认均被操作锁忽略，不排队重复安装。
      await h.controller.retry();
      await h.controller.retryEmbedded();
      await h.controller.confirmEmbeddedInstall();
      expect(h.installer.installCalls, 1);

      installed = true;
      release.complete();
      await confirming;

      expect(h.controller.mode, AgentMode.embedded);
      expect(h.controller.busy, isFalse);
      expect(h.controller.installingRuntime, isFalse);
      expect(h.installer.installCalls, 1, reason: '操作锁期间不重复安装');
      expect(h.controller.embeddedReady, isTrue);
      expect(h.controller.embeddedError, isNull);
    });

    test('dispose 后不再启动内嵌宿主、不再就绪', () async {
      final h = await _createEmbeddedHarness();
      final release = Completer<void>();
      var installed = false;
      h.locator.onLocate = () async => installed ? _resolvedRuntime : null;
      h.installer.onInstall = (manifest, onProgress) async {
        await release.future;
      };
      await h.controller.init();
      await h.controller.setMode(AgentMode.embedded);

      final confirming = h.controller.confirmEmbeddedInstall();
      for (var i = 0; i < 50 && h.installer.installCalls == 0; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      expect(h.installer.installCalls, 1);

      h.controller.dispose();
      installed = true;
      release.complete();
      await confirming;

      expect(h.inners, isEmpty, reason: '释放后不再拉起内嵌宿主进程');
      expect(h.controller.embeddedReady, isFalse);
      expect(h.controller.mode, AgentMode.embedded);
    });

    test('仅调试 WS 启动失败：内嵌仍按 MCP 可用启动（保留部分失败语义）', () async {
      final h = await _createEmbeddedHarness(initialApiKey: 'sk-1');
      h.host.failDebugWsStart = true;
      await h.controller.init();
      await h.controller.setMode(AgentMode.embedded);

      expect(h.controller.embeddedError, isNull);
      expect(h.controller.embeddedReady, isTrue);
      expect(h.inners, hasLength(1));
      expect(h.host.mcpRunning, isTrue);
      expect(h.host.debugWsRunning, isFalse);
    });

    test('Android 内嵌：无清单也能首装，ensureInstalled 报告进度且不要求配对', () async {
      final backend = _FakeAndroidRuntimeBackend();
      final h = await _createEmbeddedHarness(
        withManifest: false,
        androidBackend: backend,
      );
      final seen = <AgentRuntimeInstallProgress>[];
      h.controller.addListener(() {
        final progress = h.controller.runtimeInstallProgress;
        if (progress != null) seen.add(progress);
      });

      await h.controller.init();
      await h.controller.setMode(AgentMode.embedded);

      expect(backend.isMobile, isTrue);
      expect(h.controller.embeddedAndroid, isTrue);
      expect(h.controller.mobileRuntime, isFalse);
      expect(h.controller.runtimeUpdatesSupported, isTrue);
      expect(h.controller.mobilePaired, isFalse);
      expect(
        backend.locateCalls,
        0,
        reason: 'Android 直接以 ensureInstalled 启动，不经 locate',
      );
      expect(backend.ensureCalls, 1);
      expect(h.controller.embeddedReady, isTrue);
      expect(h.controller.embeddedError, isNull);
      expect(h.controller.runtimeInstallProgress, isNull);
      expect(seen.any((p) => p.fraction == 0.5), isTrue);
      expect(seen.any((p) => p.message == '正在安装内嵌运行时'), isTrue);
      expect(h.installer.installCalls, 0, reason: '不得访问桌面 installer');
      expect(h.inners, hasLength(1));
      final config = h.inners.single.configs.single;
      expect(config.runtime.platform, 'android');
      expect(config.runtime.arch, 'js');
      expect(config.dshHome, h.layout.dshHomeDirectory);
      expect(config.workingDirectory, h.layout.workspaceDirectory);
    });

    test('Android 内嵌：首装失败可重试，错误脱敏且不误报仅 Windows 或伴侣', () async {
      final backend = _FakeAndroidRuntimeBackend();
      final h = await _createEmbeddedHarness(
        withManifest: false,
        androidBackend: backend,
      );
      backend.ensureError = AgentHostException(
        AgentHostErrorCode.runtimeDownloadFailed,
        '下载失败 token=${h.credentials.current.mcpToken}',
      );
      await h.controller.init();
      await h.controller.setMode(AgentMode.embedded);

      expect(h.controller.embeddedReady, isFalse);
      final error = h.controller.embeddedError!;
      expect(error, contains('下载内嵌 Agent 运行时失败'));
      expect(error, contains('下载失败 token=***'));
      expect(error, isNot(contains(h.credentials.current.mcpToken)));
      expect(error, isNot(contains('Windows')));
      expect(error, isNot(contains('伴侣')));
      expect(h.controller.runtimeInstallProgress, isNull);
      expect(h.controller.installingRuntime, isFalse);
      expect(h.inners, isEmpty);

      backend.ensureError = null;
      await h.controller.retryEmbedded();
      expect(backend.ensureCalls, 2);
      expect(h.controller.embeddedError, isNull);
      expect(h.controller.embeddedReady, isTrue);
      expect(h.inners, hasLength(1));
    });

    test('Android 内嵌：自定义凭据引用提示中文且不泄漏键/值', () async {
      final backend = _FakeAndroidRuntimeBackend(
        current: _androidCurrentRuntime,
      );
      final h = await _createEmbeddedHarness(
        withManifest: false,
        androidBackend: backend,
      );
      await h.controller.agentHostConfigStore!.write(
        const AgentHostConfig(
          model: AgentModelConfig(credentialRef: 'CUSTOM_DSH_KEY'),
        ),
      );
      await h.controller.modelCredentialsStore!.write(
        'CUSTOM_DSH_KEY',
        'sk-custom-secret-value',
      );
      await h.controller.init();
      await h.controller.setMode(AgentMode.embedded);

      final error = h.controller.embeddedError!;
      expect(error, contains('当前安卓内嵌运行时只支持默认 DEEPSEEK_API_KEY'));
      expect(error, isNot(contains('CUSTOM_DSH_KEY')));
      expect(error, isNot(contains('sk-custom-secret-value')));
      expect(error, isNot(contains('Windows')));
      expect(error, isNot(contains('伴侣')));
      expect(h.controller.mobileRuntime, isFalse);
      expect(h.controller.embeddedAndroid, isTrue);
      expect(h.inners, isEmpty);
    });

    test('Windows 内嵌：非默认档案使用自身派生 Key，仅以 DEEPSEEK_API_KEY 注入 active', () async {
      final h = await _createEmbeddedHarness();
      const active = AgentModelProfile(
        id: 'profile-1',
        model: AgentModelConfig(model: 'custom-model'),
      );
      final storageRef = active.credentialStorageRef;
      expect(storageRef, isNot(AgentModelConfig.defaultCredentialRef));
      await h.controller.agentHostConfigStore!.write(
        AgentHostConfig(
          activeId: active.id,
          modelProfiles: const <AgentModelProfile>[
            AgentModelProfile(
              id: 'default',
              model: AgentModelConfig(model: 'deepseek-v4-flash'),
            ),
            active,
          ],
        ),
      );
      await h.controller.modelCredentialsStore!.write(
        AgentModelConfig.defaultCredentialRef,
        'sk-default-other',
      );
      await h.controller.modelCredentialsStore!.write(
        storageRef,
        'sk-active-profile',
      );
      await h.controller.init();
      await h.controller.setMode(AgentMode.embedded);

      expect(h.controller.embeddedError, isNull);
      final config = h.inners.single.configs.single;
      expect(config.apiKey, 'sk-active-profile');
      expect(
        config.environment[AgentModelConfig.defaultCredentialRef],
        'sk-active-profile',
      );
      expect(
        config.environment.containsKey(storageRef),
        isFalse,
        reason: '存储标识不能作为运行时环境变量名',
      );
      expect(
        config.environment.values,
        isNot(contains('sk-default-other')),
        reason: '非 active 档案的默认 Key 不应注入',
      );
    });

    test('Android 内嵌：非默认档案使用自身派生 Key，仅以 DEEPSEEK_API_KEY 注入 active', () async {
      final backend = _FakeAndroidRuntimeBackend(
        current: _androidCurrentRuntime,
      );
      final h = await _createEmbeddedHarness(
        withManifest: false,
        androidBackend: backend,
      );
      const active = AgentModelProfile(
        id: 'profile-1',
        model: AgentModelConfig(model: 'custom-model'),
      );
      final storageRef = active.credentialStorageRef;
      expect(storageRef, isNot(AgentModelConfig.defaultCredentialRef));
      await h.controller.agentHostConfigStore!.write(
        AgentHostConfig(
          activeId: active.id,
          modelProfiles: const <AgentModelProfile>[
            AgentModelProfile(
              id: 'default',
              model: AgentModelConfig(model: 'deepseek-v4-flash'),
            ),
            active,
          ],
        ),
      );
      await h.controller.modelCredentialsStore!.write(
        AgentModelConfig.defaultCredentialRef,
        'sk-default-other',
      );
      await h.controller.modelCredentialsStore!.write(
        storageRef,
        'sk-active-profile',
      );
      await h.controller.init();
      await h.controller.setMode(AgentMode.embedded);

      expect(h.controller.embeddedError, isNull);
      expect(h.controller.embeddedAndroid, isTrue);
      final config = h.inners.single.configs.single;
      expect(config.apiKey, 'sk-active-profile');
      expect(
        config.environment[AgentModelConfig.defaultCredentialRef],
        'sk-active-profile',
      );
      expect(config.environment.containsKey(storageRef), isFalse);
      expect(config.environment.values, isNot(contains('sk-default-other')));
    });

    test('v1 升级后新增 B 切换再切回 A：普通启动与运行时失败回退均使用 A 的 Key', () async {
      final backend = _FakeAndroidRuntimeBackend(
        current: _androidCurrentRuntime,
        release: _androidRelease(),
      );
      final h = await _createEmbeddedHarness(
        withManifest: false,
        androidBackend: backend,
        initialStorage: const <String, String>{
          'reader.agent.runtimeUpdate.policy': 'manual',
        },
      );
      File(h.layout.legacyConfigFile).writeAsStringSync(
        '{"schemaVersion":1,"model":{"provider":"deepseek","model":"deepseek-chat","credentialRef":"DEEPSEEK_API_KEY"}}',
      );
      await h.controller.modelCredentialsStore!.write(
        'DEEPSEEK_API_KEY',
        'sk-v1-default',
      );
      await h.controller.init();
      await h.controller.setMode(AgentMode.embedded);
      expect(h.controller.embeddedError, isNull);
      final migrated = await h.controller.agentHostConfigStore!.read();
      expect(migrated.activeId, AgentHostConfig.defaultProfileId);

      final chat = h.controller.ensureChatController();
      const b = AgentModelProfile(
        id: 'profile-1',
        name: 'B',
        model: AgentModelConfig(model: 'deepseek-chat'),
      );
      final added = AgentHostConfig(
        activeId: migrated.activeId,
        modelProfiles: <AgentModelProfile>[...migrated.modelProfiles, b],
      );
      expect(
        await chat.applyHostConfig(
          added,
          newApiKey: 'sk-b-profile',
          apiKeyCredentialRef: b.credentialStorageRef,
        ),
        isNull,
      );
      expect(
        await chat.applyHostConfig(
          AgentHostConfig(activeId: b.id, modelProfiles: added.modelProfiles),
        ),
        isNull,
      );
      expect(
        await chat.applyHostConfig(
          AgentHostConfig(
            activeId: migrated.activeId,
            modelProfiles: added.modelProfiles,
          ),
        ),
        isNull,
      );

      // 普通宿主启动：当前 A 取回 v1 默认 Key，不带入 B 的 Key。
      var config = h.inners.last.configs.single;
      expect(config.apiKey, 'sk-v1-default');
      expect(
        config.environment[AgentModelConfig.defaultCredentialRef],
        'sk-v1-default',
      );
      expect(config.environment.values, isNot(contains('sk-b-profile')));
      expect(config.environment.containsKey(b.credentialStorageRef), isFalse);

      // 运行时更新激活失败回退：恢复的旧宿主同样按当前 A 的档案取 Key。
      await h.controller.checkRuntimeUpdate();
      expect(h.controller.runtimeUpdateAvailable, isTrue);
      backend.activateError = AgentHostException(
        AgentHostErrorCode.unknown,
        'activate failed',
      );
      await h.controller.applyRuntimeUpdate();
      expect(h.controller.runtimeUpdateMessage, contains('已恢复当前版本'));
      config = h.inners.last.configs.single;
      expect(config.runtime.version, _androidCurrentRuntime.version);
      expect(config.apiKey, 'sk-v1-default');
      expect(
        config.environment[AgentModelConfig.defaultCredentialRef],
        'sk-v1-default',
      );
      expect(config.environment.values, isNot(contains('sk-b-profile')));
      expect(config.environment.containsKey(b.credentialStorageRef), isFalse);
    });

    test('Android 内嵌：通知发现 androidNpm 更新（严格校验）、手动应用激活并回退', () async {
      final backend = _FakeAndroidRuntimeBackend(
        current: _androidCurrentRuntime,
        release: _androidRelease(),
        previousRuntime: _androidPreviousRuntime,
      );
      final h = await _createEmbeddedHarness(
        withManifest: false,
        androidBackend: backend,
      );
      await h.controller.init();
      await h.controller.setMode(AgentMode.embedded);

      // 默认 notify：宿主就绪后后台检查发现更新，仅提示不自动下载。
      for (
        var i = 0;
        i < 200 &&
            !(h.controller.runtimeUpdateAvailable && !h.controller.updateBusy);
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      expect(backend.ensureCalls, 1);
      expect(backend.checkCalls, 1);
      expect(backend.stageCalls, 0);
      expect(h.controller.availableRuntimeVersion, '2.0.0');
      expect(h.controller.runtimeUpdateMessage, contains('发现新版本 2.0.0'));
      expect(h.controller.runtimeUpdateMessage, contains('可手动更新'));
      expect(h.controller.runtimeUpdateAvailable, isTrue);

      final progressSeen = <AgentRuntimeInstallProgress>[];
      h.controller.addListener(() {
        final progress = h.controller.updateProgress;
        if (progress != null) progressSeen.add(progress);
      });
      await h.controller.applyRuntimeUpdate();
      expect(backend.stageCalls, 1);
      expect(backend.activateCalls, 1);
      expect(backend.activated, _androidCandidateRuntime);
      expect(progressSeen.any((p) => p.fraction == 0.1), isTrue);
      expect(h.controller.currentRuntimeVersion, '2.0.0');
      expect(h.controller.runtimeUpdateMessage, '已更新到运行时 2.0.0');
      expect(h.controller.runtimeUpdateAvailable, isFalse);
      expect(h.inners, hasLength(2));
      expect(h.inners.last.configs.single.runtime.version, '2.0.0');

      await h.controller.rollbackRuntimeUpdate();
      expect(backend.rollbackCalls, 1);
      expect(h.controller.currentRuntimeVersion, '1.4.0');
      expect(h.controller.runtimeUpdateMessage, '已回退到运行时 1.4.0');
      expect(h.inners, hasLength(3));
      expect(h.inners.last.configs.single.runtime.version, '1.4.0');
    });

    test('Android 内嵌：stage 失败后不残留旧进度，旧版本仍在且可重试', () async {
      final backend = _FakeAndroidRuntimeBackend(
        current: _androidCurrentRuntime,
        release: _androidRelease(),
        previousRuntime: _androidPreviousRuntime,
      );
      // 失败前的进度：先下载主包（带字节），再核对依赖到 33/56 时失败。
      backend.stageProgressEvents = const <AgentRuntimeInstallProgress>[
        AgentRuntimeInstallProgress(
          phase: AgentRuntimeInstallPhase.downloading,
          receivedBytes: 5862840,
          totalBytes: 5862840,
          message: '下载 dsh 主包',
        ),
        AgentRuntimeInstallProgress(
          phase: AgentRuntimeInstallPhase.verifyingArtifact,
          message: '核对依赖 33/56',
        ),
      ];
      backend.stageError = AgentHostException(
        AgentHostErrorCode.runtimeDownloadFailed,
        'dsh metadata request failed: HandshakeException: '
        'Connection terminated during handshake',
      );
      final h = await _createEmbeddedHarness(
        withManifest: false,
        androidBackend: backend,
        initialStorage: const <String, String>{
          'reader.agent.runtimeUpdate.policy': 'manual',
        },
      );
      await h.controller.init();
      await h.controller.setMode(AgentMode.embedded);
      await h.controller.checkRuntimeUpdate();
      expect(h.controller.runtimeUpdateAvailable, isTrue);

      await h.controller.applyRuntimeUpdate();

      expect(backend.stageCalls, 1);
      expect(
        h.controller.updateProgress,
        isNull,
        reason: '失败后不得残留「核对依赖 33/56」这类失败前进度',
      );
      expect(
        h.controller.runtimeDownloadBytes,
        isNull,
        reason: '失败后不得残留失败前的下载字节',
      );
      expect(h.controller.updateBusy, isFalse);
      expect(h.controller.runtimeUpdateMessage, contains('失败'));
      expect(
        h.controller.currentRuntimeVersion,
        '1.5.0',
        reason: 'stage 失败后当前仍是旧版本',
      );
      expect(
        h.controller.runtimeUpdateAvailable,
        isTrue,
        reason: '失败后仍保留可用更新，可原地重试',
      );

      // 重试：故障排除后再次应用成功。
      backend.stageError = null;
      await h.controller.applyRuntimeUpdate();
      expect(backend.stageCalls, 2);
      expect(h.controller.currentRuntimeVersion, '2.0.0');
      expect(h.controller.runtimeUpdateMessage, '已更新到运行时 2.0.0');
      expect(h.controller.updateProgress, isNull);
    });

    test('Android 内嵌：无可用更新时提示已是最新兼容版本', () async {
      final backend = _FakeAndroidRuntimeBackend(
        current: _androidCurrentRuntime,
      );
      final h = await _createEmbeddedHarness(
        withManifest: false,
        androidBackend: backend,
        initialStorage: const <String, String>{
          'reader.agent.runtimeUpdate.policy': 'manual',
        },
      );
      await h.controller.init();
      await h.controller.setMode(AgentMode.embedded);
      await h.controller.checkRuntimeUpdate();

      expect(backend.checkCalls, 1);
      expect(h.controller.runtimeUpdateAvailable, isFalse);
      expect(h.controller.runtimeUpdateMessage, '已是最新兼容版本（1.5.0）');
    });

    test('Android 内嵌：automatic 策略发现 androidNpm 更新后自动安装激活', () async {
      final backend = _FakeAndroidRuntimeBackend(
        current: _androidCurrentRuntime,
        release: _androidRelease(),
        previousRuntime: _androidPreviousRuntime,
      );
      final h = await _createEmbeddedHarness(
        withManifest: false,
        androidBackend: backend,
        initialStorage: const <String, String>{
          'reader.agent.runtimeUpdate.policy': 'automatic',
        },
      );
      await h.controller.init();
      await h.controller.setMode(AgentMode.embedded);
      for (
        var i = 0;
        i < 400 && h.controller.currentRuntimeVersion != '2.0.0';
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      expect(backend.activateCalls, 1);
      expect(h.controller.currentRuntimeVersion, '2.0.0');
      expect(h.controller.runtimeUpdateMessage, '已更新到运行时 2.0.0');
    });

    test('Android 内嵌：不合法的 androidNpm 更新元数据被严格校验拒绝', () async {
      final backend = _FakeAndroidRuntimeBackend(
        current: _androidCurrentRuntime,
        release: RuntimeRelease.androidNpm(
          version: '2.0.0',
          integrity: 'sha512-invalid',
        ),
      );
      final h = await _createEmbeddedHarness(
        withManifest: false,
        androidBackend: backend,
        initialStorage: const <String, String>{
          'reader.agent.runtimeUpdate.policy': 'manual',
        },
      );
      await h.controller.init();
      await h.controller.setMode(AgentMode.embedded);
      await h.controller.checkRuntimeUpdate();

      expect(backend.checkCalls, 1);
      expect(h.controller.runtimeUpdateAvailable, isFalse);
      expect(h.controller.runtimeUpdateMessage, startsWith('检查运行时更新失败：'));
    });

    test('Android 内嵌：首装进行中重复点内嵌/重试不重复启宿主', () async {
      final backend = _FakeAndroidRuntimeBackend();
      final gate = Completer<void>();
      backend.ensureGate = gate;
      final h = await _createEmbeddedHarness(
        withManifest: false,
        androidBackend: backend,
      );
      await h.controller.init();
      final first = h.controller.setMode(AgentMode.embedded);
      await Future<void>.delayed(Duration.zero);
      expect(h.controller.installingRuntime, isTrue);
      expect(backend.activeEnsures, 1);

      // 首装进行中：重复点内嵌、重试（排队后不得重启刚就绪的宿主）。
      final again = h.controller.setMode(AgentMode.embedded);
      await h.controller.retryEmbedded();
      final retryFuture = h.controller.retry();
      gate.complete();
      await first;
      await again;
      await retryFuture;
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(backend.maxConcurrentEnsures, 1);
      expect(h.inners, hasLength(1), reason: '宿主只启动一次');
      expect(h.controller.embeddedReady, isTrue);
      expect(h.controller.embeddedError, isNull);
      expect(h.controller.mode, AgentMode.embedded);
    });

    test('Android 内嵌：首装中途切到 off，首装结束不启动宿主也不覆盖关停', () async {
      final backend = _FakeAndroidRuntimeBackend();
      final gate = Completer<void>();
      backend.ensureGate = gate;
      final h = await _createEmbeddedHarness(
        withManifest: false,
        androidBackend: backend,
      );
      await h.controller.init();
      final install = h.controller.setMode(AgentMode.embedded);
      await Future<void>.delayed(Duration.zero);
      expect(h.controller.installingRuntime, isTrue);
      final off = h.controller.setMode(AgentMode.off);
      gate.complete();
      await install;
      await off;
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(h.controller.mode, AgentMode.off);
      expect(h.controller.embeddedHostState, AgentHostState.stopped);
      expect(h.controller.embeddedReady, isFalse);
      expect(h.controller.embeddedError, isNull);
      expect(h.controller.installingRuntime, isFalse);
      expect(h.controller.runtimeInstallProgress, isNull);
      expect(h.inners, isEmpty, reason: '切到 off 后首装结束不得再启动宿主');
      expect(h.host.mcpRunning, isFalse);
    });

    test('Android 内嵌：首装中途切到 off，自动更新不抢跑也不激活', () async {
      final backend = _FakeAndroidRuntimeBackend(
        current: _androidCurrentRuntime,
        release: _androidRelease(),
        previousRuntime: _androidPreviousRuntime,
      );
      final gate = Completer<void>();
      backend.ensureGate = gate;
      final h = await _createEmbeddedHarness(
        withManifest: false,
        androidBackend: backend,
        initialStorage: const <String, String>{
          'reader.agent.runtimeUpdate.policy': 'automatic',
        },
      );
      await h.controller.init();
      final install = h.controller.setMode(AgentMode.embedded);
      await Future<void>.delayed(Duration.zero);
      expect(h.controller.installingRuntime, isTrue);
      // 首装进行中手动触发一次检查，发现可用更新并调度自动应用。
      await h.controller.checkRuntimeUpdate();
      expect(h.controller.runtimeUpdateAvailable, isTrue);
      expect(backend.checkCalls, 1);
      expect(backend.stageCalls, 0);
      expect(backend.activateCalls, 0);

      final off = h.controller.setMode(AgentMode.off);
      gate.complete();
      await install;
      await off;
      await Future<void>.delayed(const Duration(milliseconds: 150));

      expect(h.controller.mode, AgentMode.off);
      expect(backend.stageCalls, 0);
      expect(backend.activateCalls, 0);
      expect(backend.rollbackCalls, 0);
      expect(h.inners, isEmpty);
      expect(h.controller.embeddedReady, isFalse);
      expect(h.controller.currentRuntimeVersion, isNot('2.0.0'));
    });

    test('Android 内嵌：首装期间自动更新等待首宿主就绪后再应用，不抢跑', () async {
      final backend = _FakeAndroidRuntimeBackend(
        current: _androidCurrentRuntime,
        release: _androidRelease(),
        previousRuntime: _androidPreviousRuntime,
      );
      final gate = Completer<void>();
      backend.ensureGate = gate;
      final h = await _createEmbeddedHarness(
        withManifest: false,
        androidBackend: backend,
        initialStorage: const <String, String>{
          'reader.agent.runtimeUpdate.policy': 'automatic',
        },
      );
      bool? hostReadyAtStage;
      bool? hostReadyAtActivate;
      int? innersAtStage;
      int? innersAtActivate;
      backend.onStage = () {
        hostReadyAtStage =
            h.controller.embeddedHostState == AgentHostState.ready;
        innersAtStage = h.inners.length;
      };
      backend.onActivate = () {
        hostReadyAtActivate =
            h.controller.embeddedHostState == AgentHostState.ready;
        innersAtActivate = h.inners.length;
      };
      await h.controller.init();
      final install = h.controller.setMode(AgentMode.embedded);
      await Future<void>.delayed(Duration.zero);
      expect(h.controller.installingRuntime, isTrue);
      await h.controller.checkRuntimeUpdate();
      expect(h.controller.runtimeUpdateAvailable, isTrue);
      // 首装仍挂起：自动应用不得抢跑。
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(backend.stageCalls, 0);
      expect(backend.activateCalls, 0);

      gate.complete();
      await install;
      for (
        var i = 0;
        i < 400 && h.controller.currentRuntimeVersion != '2.0.0';
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }

      expect(backend.stageCalls, 1);
      expect(backend.activateCalls, 1);
      expect(hostReadyAtStage, isTrue, reason: '首宿主就绪后才 stage 更新');
      expect(innersAtStage, 1, reason: 'stage 时只有首装启动的宿主');
      expect(hostReadyAtActivate, isTrue, reason: '激活前候选宿主已就绪');
      expect(innersAtActivate, 2, reason: '激活前先以候选运行时验证重启一次');
      expect(h.controller.currentRuntimeVersion, '2.0.0');
      expect(h.inners, hasLength(2));
      expect(h.inners.first.configs.single.runtime.version, '1.5.0');
      expect(h.inners.last.configs.single.runtime.version, '2.0.0');
    });
  });

  group('首装入口与安装条件', () {
    test('AgentInstallCondition：installed/canInstall 与 toString 语义', () {
      const installable = AgentInstallCondition(
        status: AgentInstallStatus.installable,
        targetVersion: '0.3.0-rc.2',
        targetPlatform: 'win',
        targetArch: 'x64',
        downloadBytes: 91234085,
      );
      expect(installable.canInstall, isTrue);
      expect(installable.installed, isFalse);
      expect(installable.toString(), contains('installable'));

      const installed = AgentInstallCondition(
        status: AgentInstallStatus.installed,
        installedVersion: '0.3.0',
      );
      expect(installed.installed, isTrue);
      expect(installed.canInstall, isFalse);

      const unsupported = AgentInstallCondition(
        status: AgentInstallStatus.unsupportedPlatform,
        reason: '当前平台不支持内嵌 Agent 运行时',
      );
      expect(unsupported.canInstall, isFalse);
      expect(unsupported.installed, isFalse);

      const unavailable = AgentInstallCondition(
        status: AgentInstallStatus.unavailable,
        reason: '缺少安装器',
      );
      expect(unavailable.canInstall, isFalse);
      expect(unavailable.toString(), contains('unavailable'));
    });

    test('已安装时只读检查返回 installed，且不下载、不启动宿主', () async {
      final h = await _createEmbeddedHarness();
      await h.controller.init();
      expect(h.inners, isEmpty);

      final condition = await h.controller.checkInstallCondition();

      expect(condition.status, AgentInstallStatus.installed);
      expect(condition.installed, isTrue);
      expect(condition.canInstall, isFalse);
      expect(condition.installedVersion, '0.3.0');
      expect(condition.targetVersion, '0.3.0');
      expect(condition.targetPlatform, 'win');
      expect(condition.targetArch, 'x64');
      expect(h.installer.installCalls, 0);
      expect(h.inners, isEmpty, reason: '只读检查不启动宿主');
      expect(h.controller.installNeedsConfirmation, isFalse);
      expect(h.controller.installCondition!.installed, isTrue);
    });

    test('未安装时只读检查返回 installable，且不触发下载', () async {
      final h = await _createEmbeddedHarness();
      h.locator.result = null;
      await h.controller.init();

      final condition = await h.controller.checkInstallCondition();

      expect(condition.status, AgentInstallStatus.installable);
      expect(condition.canInstall, isTrue);
      expect(condition.installed, isFalse);
      expect(condition.targetVersion, '0.3.0-rc.2');
      expect(condition.targetPlatform, 'win');
      expect(condition.targetArch, 'x64');
      expect(condition.downloadBytes, 91234085);
      expect(h.installer.installCalls, 0);
      expect(h.inners, isEmpty);
      expect(h.controller.installNeedsConfirmation, isTrue);
    });

    test('平台不支持时只读检查返回 unsupportedPlatform 且不下载', () async {
      final h = await _createEmbeddedHarness(operatingSystem: 'linux');
      h.locator.result = null;
      await h.controller.init();

      final condition = await h.controller.checkInstallCondition();

      expect(condition.status, AgentInstallStatus.unsupportedPlatform);
      expect(condition.canInstall, isFalse);
      expect(condition.reason, '当前平台暂无内嵌 Agent 运行时（支持 Android 与 Windows x64）');
      expect(h.installer.installCalls, 0);
      expect(h.inners, isEmpty);
    });

    test('macOS/Linux 已安装运行时也不报 installed：只读检查直接 unsupportedPlatform', () async {
      for (final os in <String>['macos', 'linux']) {
        final h = await _createEmbeddedHarness(operatingSystem: os);
        // 本机「已安装」可定位：能力门禁必须先于 locate/installed 判定。
        h.locator.result = _resolvedRuntime;
        await h.controller.init();

        final condition = await h.controller.checkInstallCondition();

        expect(condition.status, AgentInstallStatus.unsupportedPlatform, reason: os);
        expect(condition.installed, isFalse, reason: os);
        expect(condition.canInstall, isFalse, reason: os);
        expect(
          condition.reason,
          '当前平台暂无内嵌 Agent 运行时（支持 Android 与 Windows x64）',
          reason: os,
        );
        expect(h.locator.calls, 0, reason: '$os 能力不可用时不做 locate 判定');
        expect(h.installer.installCalls, 0, reason: os);
        expect(h.inners, isEmpty, reason: os);
      }
    });

    test('macOS/Linux 命中 LEGADO_DSH_PATH 也不报已安装：仍返回 unsupportedPlatform', () async {
      for (final os in <String>['macos', 'linux']) {
        final h = await _createEmbeddedHarness(operatingSystem: os);
        h.locator.error = AgentHostException(
          AgentHostErrorCode.runtimeEnvironmentPathInvalid,
          r'/missing/dsh 不存在',
        );
        await h.controller.init();

        final condition = await h.controller.checkInstallCondition();

        expect(condition.status, AgentInstallStatus.unsupportedPlatform, reason: os);
        expect(condition.reason, isNot(contains('LEGADO_DSH_PATH')), reason: os);
        expect(h.locator.calls, 0, reason: '$os 能力不可用时不做 locate 判定');
        expect(h.installer.installCalls, 0, reason: os);
        expect(h.inners, isEmpty, reason: os);
      }
    });

    test('locator 抛错时只读检查返回 unavailable 并给出脱敏原因', () async {
      final h = await _createEmbeddedHarness();
      h.locator.error = AgentHostException(
        AgentHostErrorCode.runtimeEnvironmentPathInvalid,
        r'C:\missing\dsh.exe 不存在',
      );
      await h.controller.init();

      final condition = await h.controller.checkInstallCondition();

      expect(condition.status, AgentInstallStatus.unavailable);
      expect(condition.canInstall, isFalse);
      expect(condition.reason, contains('LEGADO_DSH_PATH 无效'));
      expect(condition.reason, contains(r'C:\missing\dsh.exe'));
      expect(h.installer.installCalls, 0);
      expect(h.controller.installNeedsConfirmation, isFalse);
    });

    test('缺少运行时清单时只读检查返回 unavailable', () async {
      final h = await _createEmbeddedHarness(withManifest: false);
      await h.controller.init();

      final condition = await h.controller.checkInstallCondition();

      expect(condition.status, AgentInstallStatus.unavailable);
      expect(condition.reason, '缺少内嵌 Agent 运行时清单');
      expect(condition.canInstall, isFalse);
      expect(h.installer.installCalls, 0);
      expect(h.inners, isEmpty);
    });

    test('未确认时 retry/retryEmbedded 不绕过确认触发下载', () async {
      final h = await _createEmbeddedHarness();
      h.locator.result = null;
      await h.controller.init();
      await h.controller.setMode(AgentMode.embedded);
      expect(h.installer.installCalls, 0);

      await h.controller.retryEmbedded();
      await h.controller.retry();

      expect(h.installer.installCalls, 0);
      expect(h.controller.installNeedsConfirmation, isTrue);
      expect(h.controller.embeddedReady, isFalse);
      expect(h.controller.embeddedError, '尚未安装内嵌 Agent 运行时，请确认下载并安装');
      expect(h.inners, isEmpty);
    });
  });
}

// ---------------------------------------------------------------------------
// 内嵌 dsh 测试装配
// ---------------------------------------------------------------------------

/// 记录启动配置与生命周期的 fake 内部宿主。
class _RecordingInnerHost implements AgentHost {
  _RecordingInnerHost({this.startError});

  AgentHostException? startError;
  final List<String> calls = <String>[];
  final List<ResolvedAgentLaunchConfig> configs = <ResolvedAgentLaunchConfig>[];
  final StreamController<AgentHostEvent> _events =
      StreamController<AgentHostEvent>.broadcast();
  AgentHostState _state = AgentHostState.stopped;

  @override
  Stream<AgentHostEvent> get events => _events.stream;

  @override
  AgentCapabilities get capabilities => AgentCapabilities.sdkProfile;

  @override
  AgentHostState get state => _state;

  @override
  Future<HostStartInfo> start(ResolvedAgentLaunchConfig config) async {
    calls.add('start');
    configs.add(config);
    final error = startError;
    if (error != null) {
      _state = AgentHostState.stopped;
      throw error;
    }
    _state = AgentHostState.ready;
    return _fakeStartInfo();
  }

  @override
  Future<void> close() async {
    calls.add('close');
    _state = AgentHostState.closed;
  }

  @override
  Future<HostStartInfo> stopAndRestart() async {
    calls.add('stopAndRestart');
    _state = AgentHostState.ready;
    return _fakeStartInfo();
  }

  @override
  Future<List<AgentSessionSummary>> listSessions() async {
    calls.add('listSessions');
    return const <AgentSessionSummary>[];
  }

  @override
  Future<SessionOpenResult> newSession() async =>
      throw UnimplementedError('fake inner host');

  @override
  Future<SessionOpenResult> openSession(String sessionId) async =>
      throw UnimplementedError('fake inner host');

  @override
  Future<PromptReceipt> prompt(String sessionId, String text) async =>
      throw UnimplementedError('fake inner host');

  @override
  Future<void> respondApproval(
    RpcRequestId requestId,
    ApprovalDecision answer,
  ) async {}

  @override
  Future<void> answerQuestion(
    RpcRequestId requestId,
    QuestionAnswer answer,
  ) async {}

  Future<void> disposeStream() async {
    if (!_events.isClosed) await _events.close();
  }
}

class _FakeLocator implements AgentRuntimeLocator {
  ResolvedRuntime? result = _resolvedRuntime;
  AgentHostException? error;
  Future<ResolvedRuntime?> Function()? onLocate;
  int calls = 0;

  @override
  Future<ResolvedRuntime?> locate() async {
    calls += 1;
    final hook = onLocate;
    if (hook != null) return hook();
    final failure = error;
    if (failure != null) throw failure;
    return result;
  }
}

/// Android 单 APK 内嵌后端 fake：isMobile=true 但不是旧伴侣
/// （不实现 [MobileRuntimeBackend]，无配对方法）。
class _FakeAndroidRuntimeBackend implements EmbeddedAndroidRuntime {
  _FakeAndroidRuntimeBackend({
    this.current,
    this.release,
    this.previousRuntime,
  });

  @override
  bool get isMobile => true;

  ResolvedRuntime? current;
  RuntimeRelease? release;
  ResolvedRuntime? previousRuntime;
  Object? ensureError;
  Object? checkError;
  Object? stageError;
  Object? activateError;
  Object? rollbackError;

  /// stage 前置进度（如「核对依赖 33/56」）；非空时先按序回调再继续。
  List<AgentRuntimeInstallProgress> stageProgressEvents =
      const <AgentRuntimeInstallProgress>[];

  /// 非空时 ensureInstalled 挂起直到 complete，用于模拟首装进行中。
  Completer<void>? ensureGate;
  void Function()? onStage;
  void Function()? onActivate;
  int activeEnsures = 0;
  int maxConcurrentEnsures = 0;

  int locateCalls = 0;
  int ensureCalls = 0;
  int checkCalls = 0;
  int stageCalls = 0;
  int activateCalls = 0;
  int previousCalls = 0;
  int rollbackCalls = 0;
  ResolvedRuntime? activated;

  @override
  Future<ResolvedRuntime?> locate() async {
    locateCalls += 1;
    return current;
  }

  @override
  Future<ResolvedRuntime> ensureInstalled({
    void Function(AgentRuntimeInstallProgress progress)? onProgress,
  }) async {
    ensureCalls += 1;
    activeEnsures += 1;
    if (activeEnsures > maxConcurrentEnsures) {
      maxConcurrentEnsures = activeEnsures;
    }
    try {
      final gate = ensureGate;
      if (gate != null) await gate.future;
      final failure = ensureError;
      if (failure != null) throw failure;
      if (current == null) {
        onProgress?.call(
          const AgentRuntimeInstallProgress(
            phase: AgentRuntimeInstallPhase.downloading,
            receivedBytes: 5,
            totalBytes: 10,
            message: '正在安装内嵌运行时',
          ),
        );
        onProgress?.call(
          const AgentRuntimeInstallProgress(
            phase: AgentRuntimeInstallPhase.completed,
            receivedBytes: 10,
            totalBytes: 10,
          ),
        );
        current = _androidCurrentRuntime;
      }
      return current!;
    } finally {
      activeEnsures -= 1;
    }
  }

  @override
  Future<RuntimeRelease?> check(ResolvedRuntime current) async {
    checkCalls += 1;
    final failure = checkError;
    if (failure != null) throw failure;
    return release;
  }

  @override
  Future<ResolvedRuntime> stage(
    RuntimeRelease release, {
    void Function(AgentRuntimeInstallProgress progress)? onProgress,
  }) async {
    stageCalls += 1;
    onStage?.call();
    for (final progress in stageProgressEvents) {
      onProgress?.call(progress);
    }
    final failure = stageError;
    if (failure != null) throw failure;
    onProgress?.call(
      const AgentRuntimeInstallProgress(
        phase: AgentRuntimeInstallPhase.downloading,
        receivedBytes: 10,
        totalBytes: 100,
      ),
    );
    return _androidCandidateRuntime;
  }

  @override
  Future<void> activate(ResolvedRuntime candidate) async {
    activateCalls += 1;
    onActivate?.call();
    final failure = activateError;
    if (failure != null) throw failure;
    activated = candidate;
    current = candidate;
  }

  @override
  Future<ResolvedRuntime?> previous() async {
    previousCalls += 1;
    return previousRuntime;
  }

  @override
  Future<ResolvedRuntime?> rollback() async {
    rollbackCalls += 1;
    final failure = rollbackError;
    if (failure != null) throw failure;
    final target = previousRuntime;
    if (target != null) current = target;
    return target;
  }
}

class _FakeInstaller implements AgentRuntimeInstaller {
  Future<void> Function(
    AgentRuntimeManifest manifest,
    void Function(AgentRuntimeInstallProgress progress)? onProgress,
  )?
  onInstall;
  int installCalls = 0;

  @override
  Future<ResolvedRuntime?> findInstalled(AgentRuntimeManifest manifest) async =>
      null;

  @override
  Future<void> install(
    AgentRuntimeManifest manifest, {
    void Function(AgentRuntimeInstallProgress progress)? onProgress,
  }) async {
    installCalls += 1;
    await onInstall?.call(manifest, onProgress);
  }
}

class _ThrowingConfigStore implements AgentHostConfigStore {
  @override
  Future<AgentHostConfig> read() async =>
      throw AgentHostException(AgentHostErrorCode.invalidConfig, '配置损坏');

  @override
  Future<void> write(AgentHostConfig config) async {}

  @override
  Future<void> close() async {}
}

const ResolvedRuntime _resolvedRuntime = ResolvedRuntime(
  source: AgentRuntimeSource.downloaded,
  platform: 'win',
  arch: 'x64',
  executablePath: r'C:\fake\runtime\dsh.exe',
  version: '0.3.0',
  verification: AgentRuntimeVerification.verified,
);

const ResolvedRuntime _androidCurrentRuntime = ResolvedRuntime(
  source: AgentRuntimeSource.downloaded,
  platform: 'android',
  arch: 'js',
  executablePath: '/data/fake/runtimes/android-js/1.5.0/index.js',
  version: '1.5.0',
  distributionVersion: '1.5.0',
  verification: AgentRuntimeVerification.verified,
);

const ResolvedRuntime _androidCandidateRuntime = ResolvedRuntime(
  source: AgentRuntimeSource.downloaded,
  platform: 'android',
  arch: 'js',
  executablePath: '/data/fake/runtimes/android-js/2.0.0/index.js',
  version: '2.0.0',
  distributionVersion: '2.0.0',
  verification: AgentRuntimeVerification.verified,
);

const ResolvedRuntime _androidPreviousRuntime = ResolvedRuntime(
  source: AgentRuntimeSource.downloaded,
  platform: 'android',
  arch: 'js',
  executablePath: '/data/fake/runtimes/android-js/1.4.0/index.js',
  version: '1.4.0',
  distributionVersion: '1.4.0',
  verification: AgentRuntimeVerification.verified,
);

RuntimeRelease _androidRelease() => RuntimeRelease.androidNpm(
  version: '2.0.0',
  integrity: 'sha512-${base64Encode(List<int>.filled(64, 7))}',
  unpackedBytes: 1234567,
);

HostStartInfo _fakeStartInfo() => HostStartInfo(
  process: const AgentHostProcessInfo(
    processId: 4321,
    executablePath: r'C:\fake\runtime\dsh.exe',
    source: AgentRuntimeSource.downloaded,
    spawnViaShell: false,
    runtimeVersion: '0.3.0',
  ),
  serverName: 'fake-dsh',
  serverVersion: '0.3.0',
  capabilities: AgentCapabilities.sdkProfile,
  startedAt: DateTime.utc(2026, 12, 23, 10),
  initializeElapsed: const Duration(milliseconds: 10),
);

class _EmbeddedHarness {
  _EmbeddedHarness({
    required this.host,
    required this.credentials,
    required this.storage,
    required this.controller,
    required this.embeddedHost,
    required this.inners,
    required this.locator,
    required this.installer,
    required this.androidBackend,
    required this.layout,
    required this.startErrorBox,
  });

  final FakeAgentHost host;
  final AgentCredentialsStore credentials;
  final InMemoryReaderStorage storage;
  final AgentIntegrationController controller;
  final EmbeddedAgentHost embeddedHost;
  final List<_RecordingInnerHost> inners;
  final _FakeLocator locator;
  final _FakeInstaller installer;
  final _FakeAndroidRuntimeBackend? androidBackend;
  final AgentHostLayout layout;
  final _StartErrorBox startErrorBox;

  /// 下一次 [EmbeddedAgentHost.start] 内部实例的启动错误（一次性）。
  set pendingStartError(AgentHostException? error) =>
      startErrorBox.value = error;
}

class _StartErrorBox {
  AgentHostException? value;
}

Future<_EmbeddedHarness> _createEmbeddedHarness({
  String? manifestJson,
  bool withManifest = true,
  _FakeLocator? locator,
  _FakeInstaller? installer,
  _FakeAndroidRuntimeBackend? androidBackend,
  AgentHostConfigStore? configStore,
  ModelCredentialsStore? credentialsStore,
  AgentSessionStore? sessionStore,
  String? initialApiKey,
  Map<String, String> initialStorage = const <String, String>{},
  String operatingSystem = 'windows',
}) async {
  final dir = await Directory.systemTemp.createTemp('legado_embedded_ctrl_');
  final layout = AgentHostLayout(dir.path);
  final drafts = await buildMcpDraftTestServices(
    routes: mcpVerifyRoutes(),
    rules: mcpVerifyRules(),
  );
  final tokenStore = AtomicJsonStore(
    '${drafts.directory.path}${Platform.pathSeparator}tokens.v1.json',
  );
  final credentials = await AgentCredentialsStore.open(tokenStore);
  final host = FakeAgentHost();
  final storage = InMemoryReaderStorage();
  for (final entry in initialStorage.entries) {
    await storage.writeString(entry.key, entry.value);
  }
  final manifest = withManifest
      ? AgentRuntimeManifest.parse(
          manifestJson ??
              File('assets/dsh/runtime-manifest.json').readAsStringSync(),
        )
      : null;
  final loc = locator ?? _FakeLocator();
  final inst = installer ?? _FakeInstaller();
  final cfgStore =
      configStore ??
      FileAgentHostConfigStore(
        store: AtomicJsonStore(layout.configFile),
        legacyStore: AtomicJsonStore(layout.legacyConfigFile),
      );
  final credStore =
      credentialsStore ??
      FileModelCredentialsStore(
        store: AtomicJsonStore(layout.modelCredentialsFile),
      );
  final sessStore = sessionStore ?? FileAgentSessionStore(layout: layout);
  if (initialApiKey != null) {
    await credStore.write(AgentModelConfig.defaultCredentialRef, initialApiKey);
  }

  final inners = <_RecordingInnerHost>[];
  final startErrorBox = _StartErrorBox();
  final embeddedHost = EmbeddedAgentHost(
    hostFactory: () {
      final inner = _RecordingInnerHost(startError: startErrorBox.value);
      startErrorBox.value = null;
      inners.add(inner);
      return inner;
    },
  );
  final controller = AgentIntegrationController(
    host: host,
    credentials: credentials,
    draftService: drafts.draftService,
    repository: drafts.repository,
    storage: storage,
    embeddedAgentHost: embeddedHost,
    runtimeManifest: manifest,
    runtimeLocator: androidBackend ?? (manifest == null ? null : loc),
    runtimeInstaller: androidBackend != null || manifest == null ? null : inst,
    agentHostConfigStore: cfgStore,
    modelCredentialsStore: credStore,
    agentSessionStore: sessStore,
    agentHostLayout: layout,
    operatingSystem: operatingSystem,
  );
  addTearDown(() async {
    controller.dispose();
    await embeddedHost.close();
    for (final inner in inners) {
      await inner.disposeStream();
    }
    await drafts.dispose();
    try {
      await credentials.close();
    } catch (_) {}
    try {
      await cfgStore.close();
    } catch (_) {}
    try {
      await credStore.close();
    } catch (_) {}
    try {
      await sessStore.close();
    } catch (_) {}
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  });
  return _EmbeddedHarness(
    host: host,
    credentials: credentials,
    storage: storage,
    controller: controller,
    embeddedHost: embeddedHost,
    inners: inners,
    locator: loc,
    installer: inst,
    androidBackend: androidBackend,
    layout: layout,
    startErrorBox: startErrorBox,
  );
}
