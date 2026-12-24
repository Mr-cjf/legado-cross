import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/agent_host/agent_host.dart';

final DateTime _at = DateTime.utc(2026, 1, 2, 3, 4, 5);
final String _sha = List<String>.filled(64, 'a').join();
final String _shaB = List<String>.filled(64, 'b').join();

Matcher _throwsErrorCode(AgentHostErrorCode code) => throwsA(
  isA<AgentHostException>().having((error) => error.code, 'code', code),
);

Matcher _throwsStoreFailure() => throwsA(
  isA<AgentStoreException>().having(
    (error) => error.code,
    'code',
    AgentHostErrorCode.storeFailure,
  ),
);

Matcher _throwsCredentialsFailure() => throwsA(
  isA<ModelCredentialsException>().having(
    (error) => error.code,
    'code',
    AgentHostErrorCode.storeFailure,
  ),
);

ResolvedRuntime _runtime() => ResolvedRuntime(
  source: AgentRuntimeSource.downloaded,
  platform: 'win',
  arch: 'x64',
  executablePath: r'C:\data\runtimes\win-x64\0.3.0-rc.2\dsh.exe',
  version: '0.3.0-rc.2',
  distributionVersion: '0.3.0rc2',
  verification: AgentRuntimeVerification.verified,
);

ResolvedAgentLaunchConfig _buildLaunch({
  AgentModelConfig model = const AgentModelConfig(),
  String? apiKey = 'sk-test',
  String dshHome = 'C:/data/agent_store/agent_host/dsh_home',
  String workingDirectory = 'C:/data/agent_store/agent_host/workspace',
  String patchesDirectory = 'C:/data/agent_store/agent_host/patches',
  String mcpEndpoint = 'http://127.0.0.1:1236/mcp',
  String mcpToken = 'mcp-token',
}) {
  return buildResolvedAgentLaunchConfig(
    runtime: _runtime(),
    model: model,
    apiKey: apiKey,
    dshHome: dshHome,
    workingDirectory: workingDirectory,
    patchesDirectory: patchesDirectory,
    mcpEndpoint: mcpEndpoint,
    mcpToken: mcpToken,
  );
}

HostStartInfo _startInfo() => HostStartInfo(
  process: AgentHostProcessInfo(
    processId: 123,
    executablePath: r'C:\rt\dsh.exe',
    source: AgentRuntimeSource.downloaded,
    spawnViaShell: false,
    runtimeVersion: '0.3.0-rc.2',
  ),
  serverName: 'deepseek-harness-sdk-runtime',
  serverVersion: '0.0.1',
  capabilities: AgentCapabilities.sdkProfile,
  startedAt: _at,
  initializeElapsed: const Duration(seconds: 3),
);

AgentSessionSummary _summary({
  String id = 'session-a',
  String title = 't',
  AgentSessionContextState state = AgentSessionContextState.active,
  AgentSessionLastStatus lastStatus = AgentSessionLastStatus.idle,
}) {
  return AgentSessionSummary(
    id: id,
    title: title,
    createdAt: _at,
    updatedAt: _at,
    runtimeVersion: '0.3.0-rc.2',
    model: 'deepseek-v4-flash',
    contextState: state,
    draftRefs: const <String>['draft-1'],
    lastStatus: lastStatus,
  );
}

Map<String, Object?> _minimalManifestMap() => <String, Object?>{
  'schemaVersion': 1,
  'distributionVersion': '1.0.0',
  'runtimeVersion': '1.2.3',
  'platform': 'win',
  'arch': 'x64',
  'artifact': <String, Object?>{
    'kind': 'pypi-wheel',
    'packageName': 'pkg',
    'version': '1.0.0',
    'fileName': 'pkg-1.0.0-py3-none-any.whl',
    'url': 'https://example.test/pkg-1.0.0-py3-none-any.whl',
    'sizeBytes': 10,
    'sha256': _sha,
  },
  'entry': <String, Object?>{
    'path': 'pkg/runtime.exe',
    'sizeBytes': 5,
    'sha256': _sha,
  },
  'companions': <Object?>[
    <String, Object?>{'path': 'pkg/rg.exe', 'sizeBytes': 4, 'sha256': _shaB},
  ],
  'payload': <Object?>[
    <String, Object?>{
      'path': 'pkg/runtime.exe',
      'sizeBytes': 5,
      'sha256': _sha,
    },
    <String, Object?>{'path': 'pkg/LICENSE'},
  ],
  'licenses': <String, Object?>{
    'expression': 'MIT',
    'licensePath': 'pkg/LICENSE',
    'thirdPartyNoticesPath': 'pkg/THIRD_PARTY_NOTICES.md',
  },
  'source': <String, Object?>{
    'registry': 'pypi',
    'indexUrl': 'https://example.test/pkg/json',
  },
};

class _FakeAgentHost implements AgentHost {
  @override
  Stream<AgentHostEvent> get events => const Stream<AgentHostEvent>.empty();

  @override
  AgentCapabilities get capabilities => AgentCapabilities.none;

  @override
  AgentHostState get state => AgentHostState.stopped;

  @override
  Future<HostStartInfo> start(ResolvedAgentLaunchConfig config) async =>
      throw UnimplementedError();

  @override
  Future<List<AgentSessionSummary>> listSessions() async =>
      const <AgentSessionSummary>[];

  @override
  Future<SessionOpenResult> newSession() async => throw UnimplementedError();

  @override
  Future<SessionOpenResult> openSession(String sessionId) async =>
      throw UnimplementedError();

  @override
  Future<PromptReceipt> prompt(String sessionId, String text) async =>
      throw UnimplementedError();

  @override
  Future<void> respondApproval(
    RpcRequestId requestId,
    ApprovalDecision answer,
  ) async => throw UnimplementedError();

  @override
  Future<void> answerQuestion(
    RpcRequestId requestId,
    QuestionAnswer answer,
  ) async => throw UnimplementedError();

  @override
  Future<HostStartInfo> stopAndRestart() async => throw UnimplementedError();

  @override
  Future<void> close() async {}
}

class _FakeSessionStore implements AgentSessionStore {
  @override
  Future<List<AgentSessionSummary>> listSessions() async =>
      const <AgentSessionSummary>[];

  @override
  Future<AgentSessionSummary?> findSession(String sessionId) async => null;

  @override
  Future<AgentSessionSummary> createSession(
    AgentSessionSummary summary,
  ) async => summary;

  @override
  Future<AgentSessionSummary> updateSession(
    String sessionId,
    AgentSessionSummary Function(AgentSessionSummary current) mutate,
  ) async => mutate(_summary(id: sessionId));

  @override
  Future<List<AgentSessionEventRecord>> appendHostEvent(
    AgentHostEvent event,
  ) async => const <AgentSessionEventRecord>[];

  @override
  Future<AgentSessionEventRecord> appendDraft(
    AgentSessionEventDraft draft,
  ) async => throw UnimplementedError();

  @override
  Future<List<AgentSessionEventRecord>> readEvents(
    String sessionId, {
    int afterSeq = 0,
    int? limit,
  }) async => const <AgentSessionEventRecord>[];

  @override
  Future<void> close() async {}
}

class _FakeCredentialsStore implements ModelCredentialsStore {
  @override
  Future<ModelCredentialEntry?> read(String credentialRef) async => null;

  @override
  Future<void> write(
    String credentialRef,
    String value, {
    DateTime? now,
  }) async {}

  @override
  Future<void> delete(String credentialRef) async {}

  @override
  Future<void> close() async {}
}

class _FakeConfigStore implements AgentHostConfigStore {
  @override
  Future<AgentHostConfig> read() async => AgentHostConfig.defaults();

  @override
  Future<void> write(AgentHostConfig config) async {}

  @override
  Future<void> close() async {}
}

class _FakeLocator implements AgentRuntimeLocator {
  @override
  Future<ResolvedRuntime?> locate() async => null;
}

class _FakeInstaller implements AgentRuntimeInstaller {
  @override
  Future<ResolvedRuntime?> findInstalled(AgentRuntimeManifest manifest) async =>
      null;

  @override
  Future<void> install(
    AgentRuntimeManifest manifest, {
    void Function(AgentRuntimeInstallProgress progress)? onProgress,
  }) async {}
}

void main() {
  group('(a) 错误类型', () {
    test('AgentHostException 与错误码', () {
      final error = AgentHostException(
        AgentHostErrorCode.invalidConfig,
        'boom',
      );
      expect(error.code, AgentHostErrorCode.invalidConfig);
      expect(error.message, 'boom');
      expect(error.cause, isNull);
      expect(error.toString(), 'AgentHostException(invalidConfig): boom');
      final cause = StateError('root');
      final withCause = AgentHostException(
        AgentHostErrorCode.storeFailure,
        'x',
        cause: cause,
      );
      expect(withCause.cause, same(cause));
      expect(AgentHostErrorCode.values, hasLength(21));
    });

    test('AgentHostExitedException', () {
      final ex = AgentHostExitedException(
        exitCode: 1,
        signal: 'terminate',
        expected: false,
      );
      expect(ex.code, AgentHostErrorCode.hostExited);
      expect(ex.exitCode, 1);
      expect(ex.signal, 'terminate');
      expect(ex.expected, isFalse);
      expect(ex.stderrTail, isNull);
      expect(ex.toString(), contains('exitCode: 1'));
      expect(ex.toString(), contains('expected: false'));
      expect(ex, isA<AgentHostException>());
      final custom = AgentHostExitedException(
        exitCode: null,
        signal: null,
        expected: true,
        stderrTail: 'tail',
        message: 'custom',
      );
      expect(custom.toString(), contains('custom'));
      expect(custom.stderrTail, 'tail');
      expect(custom.expected, isTrue);
    });

    test('AgentRpcException', () {
      final ex = AgentRpcException(
        rpcCode: -32603,
        rpcMessage: 'not found',
        method: 'session/resume',
      );
      expect(ex.code, AgentHostErrorCode.rpcError);
      expect(ex.rpcCode, -32603);
      expect(ex.rpcMessage, 'not found');
      expect(ex.method, 'session/resume');
      expect(ex.rpcData, isNull);
      expect(ex.toString(), contains('-32603'));
      expect(ex.toString(), contains('session/resume'));
      final noMethod = AgentRpcException(rpcCode: -32000, rpcMessage: 'x');
      expect(
        noMethod.toString(),
        'AgentHostException(rpcError): JSON-RPC error -32000: x',
      );
    });

    test('AgentTimeoutException', () {
      final ex = AgentTimeoutException(
        operation: 'prompt',
        timeout: AgentHostTimeouts.shortRpc,
      );
      expect(ex.code, AgentHostErrorCode.rpcTimeout);
      expect(ex.operation, 'prompt');
      expect(ex.timeout, const Duration(seconds: 30));
      expect(ex.toString(), contains('prompt'));
      expect(ex.toString(), contains('30000 ms'));
    });

    test('协议/运行时/存储/凭据异常与超时常量', () {
      final protocol = AgentProtocolException(
        AgentHostErrorCode.protocolIncompatible,
        'bad schema',
      );
      expect(protocol.code, AgentHostErrorCode.protocolIncompatible);
      expect(protocol.message, 'bad schema');

      final runtime = AgentRuntimeException(
        AgentHostErrorCode.runtimeDownloadFailed,
        'net down',
      );
      expect(runtime.code, AgentHostErrorCode.runtimeDownloadFailed);
      expect(runtime.runtimeCode, AgentHostErrorCode.runtimeDownloadFailed);
      expect(runtime, isA<AgentHostException>());

      final store = AgentStoreException('io');
      expect(store.code, AgentHostErrorCode.storeFailure);
      expect(store.message, 'io');
      expect(store, isA<AgentHostException>());

      final creds = ModelCredentialsException(
        AgentHostErrorCode.credentialsInvalid,
        'bad key',
      );
      expect(creds.code, AgentHostErrorCode.credentialsInvalid);
      expect(creds.message, 'bad key');

      expect(AgentHostTimeouts.initialize, const Duration(seconds: 60));
      expect(AgentHostTimeouts.shortRpc, const Duration(seconds: 30));
      expect(AgentHostTimeouts.shutdown, const Duration(seconds: 5));
      expect(AgentHostTimeouts.terminateGrace, const Duration(seconds: 3));
      expect(AgentHostTimeouts.killWait, const Duration(seconds: 5));
    });
  });

  group('(b) 限制与字符串工具', () {
    test('AgentHostLimits 常量', () {
      expect(AgentHostLimits.maxFrameBytes, 16 * 1024 * 1024);
      expect(AgentHostLimits.stderrRingBytes, 64 * 1024);
      expect(AgentHostLimits.maxDisplayTextChars, 8192);
      expect(AgentHostLimits.maxPreviewChars, 1024);
      expect(AgentHostLimits.maxPromptTitleChars, 32);
      expect(AgentHostLimits.maxUnknownEventPreviewChars, 512);
      expect(AgentHostLimits.maxStderrTailChars, 2048);
      expect(AgentHostLimits.maxProtocolFramePreviewChars, 200);
    });

    test('truncateForDisplay', () {
      expect(truncateForDisplay('abcdef', 3), 'abc…');
      expect(truncateForDisplay('abc', 3), 'abc');
      expect(truncateForDisplay('ab', 5), 'ab');
      expect(truncateForDisplay('', 5), '');
      expect(truncateForDisplay('abc', 0), '');
      expect(truncateForDisplay('abc', -1), '');
      expect(truncateForDisplay('😀😃😄😀', 2), '😀😃…');
      expect(truncateForDisplay('😀😃', 2), '😀😃');
      expect(truncateForDisplay('a😀b', 2), 'a😀…');
      final long = List<String>.filled(9000, 'x').join();
      final truncated = truncateForDisplay(long, 8192);
      expect(truncated.runes.length, 8193);
      expect(truncated.endsWith('…'), isTrue);
    });

    test('redactSecrets', () {
      expect(
        redactSecrets('key sk-abc rest', <String>['sk-abc']),
        'key *** rest',
      );
      expect(redactSecrets('abcdef', <String>['abc', 'abcdef']), '***');
      expect(redactSecrets('abcdef', <String>['abcdef', 'abc']), '***');
      expect(redactSecrets('xabcdefy', <String>['abc', 'abcdef']), 'x***y');
      expect(redactSecrets('nothing', <String>['']), 'nothing');
      expect(redactSecrets('nothing', const <String>[]), 'nothing');
      expect(redactSecrets('', <String>['secret']), '');
    });
  });

  group('(c) RpcRequestId', () {
    test('合法 id 与类型保留', () {
      final stringId = RpcRequestId.fromWire('abc');
      expect(stringId.raw, 'abc');
      expect(stringId.value, 'abc');
      expect(stringId.toJson(), 'abc');

      final intId = RpcRequestId.fromWire(42);
      expect(intId.raw, 42);
      expect(intId.value, '42');
      expect(intId.toJson(), 42);
      expect(intId.toJson(), isA<int>());

      final doubleId = RpcRequestId.fromWire(42.5);
      expect(doubleId.raw, 42.5);
      expect(doubleId.value, '42.5');
      expect(doubleId.toJson(), 42.5);

      expect(RpcRequestId.fromWire(0).value, '0');
    });

    test('相等性区分 String 与 num', () {
      expect(
        RpcRequestId.fromWire('42'),
        isNot(equals(RpcRequestId.fromWire(42))),
      );
      expect(RpcRequestId.fromWire(42), equals(RpcRequestId.fromWire(42)));
      expect(
        RpcRequestId.fromWire(42).hashCode,
        RpcRequestId.fromWire(42).hashCode,
      );
      expect(
        RpcRequestId.fromWire(42),
        isNot(equals(RpcRequestId.fromWire(42.0))),
      );
      expect(RpcRequestId.fromWire('a'), equals(RpcRequestId.fromWire('a')));
    });

    test('非法 id 抛 invalidArgument', () {
      expect(
        () => RpcRequestId.fromWire(''),
        _throwsErrorCode(AgentHostErrorCode.invalidArgument),
      );
      expect(
        () => RpcRequestId.fromWire(null),
        _throwsErrorCode(AgentHostErrorCode.invalidArgument),
      );
      expect(
        () => RpcRequestId.fromWire(true),
        _throwsErrorCode(AgentHostErrorCode.invalidArgument),
      );
      expect(
        () => RpcRequestId.fromWire(<Object?>[1]),
        _throwsErrorCode(AgentHostErrorCode.invalidArgument),
      );
      expect(
        () => RpcRequestId.fromWire(<String, Object?>{}),
        _throwsErrorCode(AgentHostErrorCode.invalidArgument),
      );
    });
  });

  group('(d) AgentModelConfig', () {
    test('默认值与显式默认构造', () {
      const defaults = AgentModelConfig();
      expect(defaults.provider, 'deepseek-official');
      expect(defaults.model, 'deepseek-v4-flash');
      expect(defaults.credentialRef, 'DEEPSEEK_API_KEY');
      expect(defaults.baseURL, isNull);
      expect(defaults.proxyURL, isNull);
      expect(defaults.reasoningEffort, isNull);
      expect(defaults.maxTokens, isNull);
      expect(AgentModelConfig.defaultProvider, 'deepseek-official');
      expect(AgentModelConfig.defaultModel, 'deepseek-v4-flash');
      expect(AgentModelConfig.defaultCredentialRef, 'DEEPSEEK_API_KEY');
      expect(AgentModelConfig.supportedReasoningEfforts, <String>[
        'off',
        'low',
        'high',
        'max',
      ]);
      expect(() => defaults.validate(), returnsNormally);
      expect(defaults.toJson().keys.toSet(), <String>{
        'provider',
        'model',
        'credentialRef',
      });
      expect(const AgentModelConfig(), equals(defaults));
      expect(
        AgentModelConfig(
          baseURL: 'https://api.test',
          proxyURL: 'http://127.0.0.1:7890',
          reasoningEffort: 'high',
          maxTokens: 4096,
        ),
        const AgentModelConfig(
          baseURL: 'https://api.test',
          proxyURL: 'http://127.0.0.1:7890',
          reasoningEffort: 'high',
          maxTokens: 4096,
        ),
      );
    });

    test('JSON 往返', () {
      const config = AgentModelConfig(
        baseURL: 'https://api.deepseek.com',
        proxyURL: 'http://127.0.0.1:7890',
        reasoningEffort: 'high',
        maxTokens: 4096,
      );
      final json = config.toJson();
      expect(json['provider'], 'deepseek-official');
      expect(json['baseURL'], 'https://api.deepseek.com');
      expect(json['proxyURL'], 'http://127.0.0.1:7890');
      expect(json['reasoningEffort'], 'high');
      expect(json['maxTokens'], 4096);
      final decoded = AgentModelConfig.fromJson(json);
      expect(decoded, config);
      expect(decoded.hashCode, config.hashCode);
      expect(
        AgentModelConfig.fromJson(<String, Object?>{}),
        const AgentModelConfig(),
      );
    });

    test('copyWith 保留未指定字段', () {
      const base = AgentModelConfig(baseURL: 'https://api.test', maxTokens: 10);
      final copied = base.copyWith(
        model: 'deepseek-v3',
        reasoningEffort: 'max',
      );
      expect(copied.model, 'deepseek-v3');
      expect(copied.reasoningEffort, 'max');
      expect(copied.provider, 'deepseek-official');
      expect(copied.baseURL, 'https://api.test');
      expect(copied.maxTokens, 10);
      expect(copied.credentialRef, 'DEEPSEEK_API_KEY');
    });

    test('baseURL 合法变体', () {
      for (final url in <String>[
        'https://api.test',
        'https://api.test/',
        'https://api.test:8443',
        'http://api.test',
      ]) {
        expect(
          () => AgentModelConfig(baseURL: url).validate(),
          returnsNormally,
          reason: url,
        );
      }
    });

    test('baseURL 非法变体', () {
      final badBaseURLs = <String>[
        '',
        'api.test',
        'ftp://api.test',
        'https://api.test/v1',
        'https://api.test/?a=1',
        'https://api.test/#frag',
        'https://user:pass@api.test',
        'https://api.test/?',
        'https://api.test/#',
      ];
      for (final url in badBaseURLs) {
        expect(
          () => AgentModelConfig(baseURL: url).validate(),
          _throwsErrorCode(AgentHostErrorCode.invalidConfig),
          reason: url,
        );
      }
    });

    test('proxyURL 非法变体', () {
      final badProxyURLs = <String>[
        '',
        '127.0.0.1:7890',
        'ftp://127.0.0.1:7890',
        'http://127.0.0.1:7890/?x=1',
        'http://127.0.0.1:7890/#x',
        'http://user:pass@127.0.0.1:7890',
      ];
      for (final url in badProxyURLs) {
        expect(
          () => AgentModelConfig(proxyURL: url).validate(),
          _throwsErrorCode(AgentHostErrorCode.invalidConfig),
          reason: url,
        );
      }
      expect(
        () =>
            const AgentModelConfig(proxyURL: 'http://127.0.0.1:7890/proxy')
                .validate(),
        returnsNormally,
      );
    });

    test('provider/model/credentialRef/reasoningEffort/maxTokens 校验', () {
      expect(
        () => const AgentModelConfig(provider: '').validate(),
        _throwsErrorCode(AgentHostErrorCode.invalidConfig),
      );
      expect(
        () => const AgentModelConfig(provider: '   ').validate(),
        _throwsErrorCode(AgentHostErrorCode.invalidConfig),
      );
      expect(
        () => const AgentModelConfig(model: '').validate(),
        _throwsErrorCode(AgentHostErrorCode.invalidConfig),
      );
      expect(
        () => const AgentModelConfig(model: '  ').validate(),
        _throwsErrorCode(AgentHostErrorCode.invalidConfig),
      );
      for (final ref in <String>[
        '',
        'deepseek_api_key',
        '1KEY',
        'DEEPSEEK-API-KEY',
        'DEEPSEEK API',
        'DEEPSEEK_API_KEY_EXTRA_EXTRA_EXTRA_EXTRA_EXTRA_EXTRA_EXTRA_EXTRA_EXTRA',
      ]) {
        expect(
          () => AgentModelConfig(credentialRef: ref).validate(),
          _throwsErrorCode(AgentHostErrorCode.invalidConfig),
          reason: ref,
        );
      }
      expect(
        () =>
            const AgentModelConfig(credentialRef: 'DEEPSEEK_API_KEY')
                .validate(),
        returnsNormally,
      );
      expect(
        () => const AgentModelConfig(reasoningEffort: 'medium').validate(),
        _throwsErrorCode(AgentHostErrorCode.invalidConfig),
      );
      expect(
        () => const AgentModelConfig(reasoningEffort: '').validate(),
        _throwsErrorCode(AgentHostErrorCode.invalidConfig),
      );
      for (final effort in AgentModelConfig.supportedReasoningEfforts) {
        expect(
          () => AgentModelConfig(reasoningEffort: effort).validate(),
          returnsNormally,
          reason: effort,
        );
      }
      expect(
        () => const AgentModelConfig(maxTokens: 0).validate(),
        _throwsErrorCode(AgentHostErrorCode.invalidConfig),
      );
      expect(
        () => const AgentModelConfig(maxTokens: -1).validate(),
        _throwsErrorCode(AgentHostErrorCode.invalidConfig),
      );
      expect(
        () =>
            const AgentModelConfig(maxTokens: AgentModelConfig.maxTokensLimit)
                .validate(),
        returnsNormally,
      );
      expect(
        () => const AgentModelConfig(maxTokens: 1).validate(),
        returnsNormally,
      );
      expect(
        () => const AgentModelConfig(
          maxTokens: AgentModelConfig.maxTokensLimit + 1,
        ).validate(),
        _throwsErrorCode(AgentHostErrorCode.invalidConfig),
      );
    });

    test('fromJson 类型与语义错误', () {
      expect(
        () => AgentModelConfig.fromJson(<String, Object?>{'provider': 1}),
        _throwsErrorCode(AgentHostErrorCode.invalidConfig),
      );
      expect(
        () => AgentModelConfig.fromJson(<String, Object?>{'model': 5}),
        _throwsErrorCode(AgentHostErrorCode.invalidConfig),
      );
      expect(
        () => AgentModelConfig.fromJson(<String, Object?>{'baseURL': 5}),
        _throwsErrorCode(AgentHostErrorCode.invalidConfig),
      );
      expect(
        () => AgentModelConfig.fromJson(<String, Object?>{'proxyURL': true}),
        _throwsErrorCode(AgentHostErrorCode.invalidConfig),
      );
      expect(
        () => AgentModelConfig.fromJson(<String, Object?>{'credentialRef': 7}),
        _throwsErrorCode(AgentHostErrorCode.invalidConfig),
      );
      expect(
        () =>
            AgentModelConfig.fromJson(<String, Object?>{'reasoningEffort': 1}),
        _throwsErrorCode(AgentHostErrorCode.invalidConfig),
      );
      expect(
        () => AgentModelConfig.fromJson(<String, Object?>{'maxTokens': 'x'}),
        _throwsErrorCode(AgentHostErrorCode.invalidConfig),
      );
      expect(
        () => AgentModelConfig.fromJson(<String, Object?>{'maxTokens': 1.5}),
        _throwsErrorCode(AgentHostErrorCode.invalidConfig),
      );
      expect(
        () =>
            AgentModelConfig.fromJson(<String, Object?>{'baseURL': 'ftp://x'}),
        _throwsErrorCode(AgentHostErrorCode.invalidConfig),
      );
      expect(
        () => AgentModelConfig.fromJson(<String, Object?>{
          'reasoningEffort': 'medium',
        }),
        _throwsErrorCode(AgentHostErrorCode.invalidConfig),
      );
      expect(
        () => AgentModelConfig.fromJson(<String, Object?>{
          'maxTokens': AgentModelConfig.maxTokensLimit + 1,
        }),
        _throwsErrorCode(AgentHostErrorCode.invalidConfig),
      );
      final boundary = AgentModelConfig.fromJson(<String, Object?>{
        'maxTokens': AgentModelConfig.maxTokensLimit,
      });
      expect(boundary.maxTokens, AgentModelConfig.maxTokensLimit);
      final parsed = AgentModelConfig.fromJson(<String, Object?>{
        'provider': 'p',
        'model': 'm',
        'credentialRef': 'MY_KEY',
        'reasoningEffort': 'low',
        'maxTokens': 8,
      });
      expect(parsed.provider, 'p');
      expect(parsed.model, 'm');
      expect(parsed.credentialRef, 'MY_KEY');
      expect(parsed.reasoningEffort, 'low');
      expect(parsed.maxTokens, 8);
    });
  });

  group('(e) AgentHostConfig', () {
    test('defaults 与多档案往返', () {
      final defaults = AgentHostConfig.defaults();
      expect(defaults.model, const AgentModelConfig());
      expect(defaults.activeId, AgentHostConfig.defaultProfileId);
      expect(defaults.modelProfiles.length, 1);
      expect(AgentHostConfig.schemaVersion, 2);
      expect(AgentHostConfig.fileName, 'config.v2.json');
      expect(AgentHostConfig.legacyFileName, 'config.v1.json');
      expect(defaults.toJson(), <String, Object?>{
        'schemaVersion': 2,
        'model': const AgentModelConfig().toJson(),
        'modelProfiles': <Object?>[
          <String, Object?>{
            'id': AgentHostConfig.defaultProfileId,
            'model': const AgentModelConfig().toJson(),
          },
        ],
        'activeId': AgentHostConfig.defaultProfileId,
      });
      final restored = AgentHostConfig.fromJson(defaults.toJson());
      expect(restored, defaults);
      expect(restored.hashCode, defaults.hashCode);

      final multi = AgentHostConfig(
        modelProfiles: const <AgentModelProfile>[
          AgentModelProfile(
            id: 'default',
            model: AgentModelConfig(provider: 'deepseek'),
          ),
          AgentModelProfile(
            id: 'profile-1',
            name: '备用',
            model: AgentModelConfig(model: 'deepseek-v4-pro', maxTokens: 8),
          ),
        ],
        activeId: 'profile-1',
        extra: const <String, Object?>{
          'future': <String, Object?>{'x': 1},
        },
      );
      expect(multi.model.model, 'deepseek-v4-pro');
      expect(multi.activeProfile.id, 'profile-1');
      final parsed = AgentHostConfig.fromJson(multi.toJson());
      expect(parsed, multi);
      expect(parsed.toJson()['model'], multi.activeProfile.model.toJson());
      expect(parsed.extra, <String, Object?>{
        'future': <String, Object?>{'x': 1},
      });
    });

    test('非法 v2 输入抛 invalidConfig', () {
      for (final json in <Map<String, Object?>>[
        <String, Object?>{'schemaVersion': 1, 'model': <String, Object?>{}},
        <String, Object?>{'model': <String, Object?>{}},
        <String, Object?>{'schemaVersion': '2'},
        <String, Object?>{'schemaVersion': 2},
        <String, Object?>{'schemaVersion': 2, 'modelProfiles': <Object?>[]},
        <String, Object?>{'schemaVersion': 2, 'modelProfiles': 'x'},
        <String, Object?>{
          'schemaVersion': 2,
          'modelProfiles': <Object?>[
            <String, Object?>{'id': 'default', 'model': <String, Object?>{}},
          ],
        },
        <String, Object?>{
          'schemaVersion': 2,
          'modelProfiles': <Object?>[
            <String, Object?>{'id': 'default', 'model': <String, Object?>{}},
          ],
          'activeId': 'missing',
        },
        <String, Object?>{
          'schemaVersion': 2,
          'modelProfiles': <Object?>[
            <String, Object?>{'id': 'default', 'model': <String, Object?>{}},
            <String, Object?>{'id': 'default', 'model': <String, Object?>{}},
          ],
          'activeId': 'default',
        },
        <String, Object?>{
          'schemaVersion': 2,
          'modelProfiles': <Object?>[
            <String, Object?>{
              'id': 'default',
              'model': <String, Object?>{'baseURL': 'ftp://x'},
            },
          ],
          'activeId': 'default',
        },
        <String, Object?>{
          'schemaVersion': 2,
          'modelProfiles': <Object?>[
            <String, Object?>{
              'id': 'default',
              'model': <String, Object?>{'reasoningEffort': 'medium'},
            },
          ],
          'activeId': 'default',
        },
      ]) {
        expect(
          () => AgentHostConfig.fromJson(json),
          _throwsErrorCode(AgentHostErrorCode.invalidConfig),
          reason: json.toString(),
        );
      }
    });

    test('旧版 v1 解析为单个默认档案并保留未知字段', () {
      final legacy = AgentHostConfig.fromLegacyJson(<String, Object?>{
        'schemaVersion': 1,
        'model': <String, Object?>{
          'provider': 'deepseek',
          'model': 'legacy-model',
          'maxTokens': 16,
        },
        'unknownKey': 'keep-me',
      });
      expect(legacy.modelProfiles.length, 1);
      expect(legacy.activeId, AgentHostConfig.defaultProfileId);
      expect(legacy.activeProfile.id, 'default');
      expect(legacy.model.model, 'legacy-model');
      expect(legacy.model.maxTokens, 16);
      expect(legacy.extra, <String, Object?>{'unknownKey': 'keep-me'});
      expect(legacy.toJson()['schemaVersion'], 2);
      expect(legacy.toJson()['unknownKey'], 'keep-me');

      for (final json in <Map<String, Object?>>[
        <String, Object?>{'schemaVersion': 2, 'model': <String, Object?>{}},
        <String, Object?>{'model': <String, Object?>{}},
        <String, Object?>{'schemaVersion': '1'},
        <String, Object?>{'schemaVersion': 1},
        <String, Object?>{'schemaVersion': 1, 'model': <Object?>[]},
        <String, Object?>{
          'schemaVersion': 1,
          'model': <String, Object?>{'credentialRef': 'lower'},
        },
      ]) {
        expect(
          () => AgentHostConfig.fromLegacyJson(json),
          _throwsErrorCode(AgentHostErrorCode.invalidConfig),
          reason: json.toString(),
        );
      }
    });

    test('凭据存储标识与运行时环境变量名分离且稳定', () {
      final pattern = RegExp(r'^[A-Z][A-Z0-9_]{0,63}$');
      const defaultProfile = AgentModelProfile(
        id: 'default',
        model: AgentModelConfig(),
      );
      const nameA = AgentModelProfile(
        id: 'profile-1',
        model: AgentModelConfig(model: 'deepseek-v4-pro'),
      );
      const nameB = AgentModelProfile(
        id: 'profile-2',
        model: AgentModelConfig(model: 'deepseek-v4-pro'),
      );
      const customProfile = AgentModelProfile(
        id: 'profile-3',
        model: AgentModelConfig(
          provider: 'openrouter',
          model: 'x/y',
          credentialRef: 'OPENROUTER_API_KEY',
        ),
      );
      const customDefault = AgentModelProfile(
        id: 'default',
        model: AgentModelConfig(credentialRef: 'LEGACY_CUSTOM_KEY'),
      );

      // v1/default 与旧自定义 ref 保持原有存储标识。
      expect(defaultProfile.credentialStorageRef, 'DEEPSEEK_API_KEY');
      expect(customDefault.credentialStorageRef, 'LEGACY_CUSTOM_KEY');
      expect(customProfile.credentialStorageRef, 'OPENROUTER_API_KEY');
      // 非默认档案不共享默认 Key，按 profile id 派生且合法、稳定。
      expect(nameA.credentialStorageRef, isNot('DEEPSEEK_API_KEY'));
      expect(nameA.credentialStorageRef, matches(pattern));
      expect(nameA.credentialStorageRef, nameA.credentialStorageRef);
      expect(nameA.credentialStorageRef, isNot(nameB.credentialStorageRef));
      // 运行时环境变量名不因存储标识改变。
      expect(nameA.model.credentialRef, AgentModelConfig.defaultCredentialRef);
      expect(customProfile.model.credentialRef, 'OPENROUTER_API_KEY');

      final config = AgentHostConfig(
        modelProfiles: const [defaultProfile, nameA, nameB],
        activeId: 'profile-1',
      );
      expect(config.activeCredentialStorageRef, nameA.credentialStorageRef);
      expect(
        config.copyWith(activeId: 'default').activeCredentialStorageRef,
        'DEEPSEEK_API_KEY',
      );
    });

    test('v2 下 copyWith(model:) 仅更新当前档案且不丢其他档案', () {
      final config = AgentHostConfig(
        modelProfiles: const [
          AgentModelProfile(
            id: 'default',
            model: AgentModelConfig(provider: 'deepseek'),
          ),
          AgentModelProfile(
            id: 'profile-1',
            name: '备用',
            model: AgentModelConfig(
              provider: 'openrouter',
              model: 'x/y',
              credentialRef: 'OPENROUTER_API_KEY',
            ),
          ),
          AgentModelProfile(
            id: 'profile-2',
            model: AgentModelConfig(model: 'deepseek-v4-pro'),
          ),
        ],
        activeId: 'profile-1',
      );
      final updated = config.copyWith(
        model: const AgentModelConfig(
          provider: 'openrouter',
          model: 'x/z',
          credentialRef: 'OPENROUTER_API_KEY',
        ),
      );
      expect(updated.modelProfiles.length, 3);
      expect(updated.activeId, 'profile-1');
      expect(updated.activeProfile.name, '备用');
      expect(updated.activeProfile.model.model, 'x/z');
      expect(updated.modelProfiles[0], config.modelProfiles[0]);
      expect(updated.modelProfiles[2], config.modelProfiles[2]);

      // 同时切换 activeId 时，新 active 档案采用传入 model。
      final switched = config.copyWith(
        model: const AgentModelConfig(model: 'deepseek-v4-pro'),
        activeId: 'profile-2',
      );
      expect(switched.activeProfile.model.model, 'deepseek-v4-pro');
      expect(switched.modelProfiles[1], config.modelProfiles[1]);
    });

    test('非法 activeId 不在构造或序列化时静默纠正', () {
      final invalid = AgentHostConfig(
        modelProfiles: const [
          AgentModelProfile(id: 'default', model: AgentModelConfig()),
          AgentModelProfile(id: 'profile-1', model: AgentModelConfig()),
        ],
        activeId: 'missing',
      );
      expect(invalid.activeId, 'missing');
      expect(
        invalid.toJson,
        _throwsErrorCode(AgentHostErrorCode.invalidConfig),
      );
      final renamed = invalid.copyWith(
        model: const AgentModelConfig(model: 'deepseek-v4-pro'),
      );
      expect(renamed.activeId, 'missing');
      expect(
        renamed.toJson,
        _throwsErrorCode(AgentHostErrorCode.invalidConfig),
      );
    });
  });

  group('(f) AgentModeSettings', () {
    test('三态往返与 encode', () {
      expect(AgentModeSettings.v2Key, 'reader.agent.v2');
      expect(AgentModeSettings.legacyV1Key, 'reader.agent.v1');
      expect(AgentModeSettings.schemaVersion, 2);
      expect(
        AgentModeSettings.encode(AgentMode.off),
        '{"schemaVersion":2,"mode":"off"}',
      );
      expect(
        AgentModeSettings.encode(AgentMode.external),
        '{"schemaVersion":2,"mode":"external"}',
      );
      expect(
        AgentModeSettings.encode(AgentMode.embedded),
        contains('"mode":"embedded"'),
      );
      for (final mode in AgentMode.values) {
        expect(
          AgentModeSettings.decode(v2Value: AgentModeSettings.encode(mode)),
          mode,
          reason: mode.name,
        );
      }
    });

    test('v1 回落与 v2 优先', () {
      expect(
        AgentModeSettings.decode(legacyV1Value: '{"enabled":true}'),
        AgentMode.external,
      );
      expect(
        AgentModeSettings.decode(legacyV1Value: '{"enabled":false}'),
        AgentMode.off,
      );
      expect(
        AgentModeSettings.decode(
          v2Value: AgentModeSettings.encode(AgentMode.off),
          legacyV1Value: '{"enabled":true}',
        ),
        AgentMode.off,
      );
      expect(
        AgentModeSettings.decode(
          v2Value: AgentModeSettings.encode(AgentMode.embedded),
          legacyV1Value: '{"enabled":false}',
        ),
        AgentMode.embedded,
      );
    });

    test('v2 损坏或未知 → off（不回落 v1）', () {
      for (final v2 in <String>[
        'not-json',
        '{"schemaVersion":1,"mode":"external"}',
        '{"schemaVersion":2,"mode":"turbo"}',
        '{"mode":"external"}',
        '[]',
        'null',
      ]) {
        expect(
          AgentModeSettings.decode(
            v2Value: v2,
            legacyV1Value: '{"enabled":true}',
          ),
          AgentMode.off,
          reason: v2,
        );
      }
    });

    test('v1 损坏 / 空 → off', () {
      expect(AgentModeSettings.decode(legacyV1Value: 'broken'), AgentMode.off);
      expect(
        AgentModeSettings.decode(legacyV1Value: '{"enabled":"yes"}'),
        AgentMode.off,
      );
      expect(AgentModeSettings.decode(legacyV1Value: '{}'), AgentMode.off);
      expect(AgentModeSettings.decode(), AgentMode.off);
    });
  });

  group('(g) buildResolvedAgentLaunchConfig', () {
    test('environment 键与值', () {
      final launch = _buildLaunch();
      expect(launch.apiKey, 'sk-test');
      expect(launch.environment, <String, String>{
        'DSH_HOME': 'C:/data/agent_store/agent_host/dsh_home',
        'DSH_TELEMETRY_MODE': 'DISABLED',
        'DEEPSEEK_API_KEY': 'sk-test',
      });
      expect(launch.environment.length, 3);
      expect(launch.dshHome, 'C:/data/agent_store/agent_host/dsh_home');
      expect(
        launch.workingDirectory,
        'C:/data/agent_store/agent_host/workspace',
      );
      expect(launch.patchesDirectory, 'C:/data/agent_store/agent_host/patches');
      expect(launch.mcpEndpoint, 'http://127.0.0.1:1236/mcp');
      expect(launch.mcpToken, 'mcp-token');
      expect(launch.runtime, _runtime());
      expect(launch.model, const AgentModelConfig());
    });

    test('baseURL 与 proxyURL 双写', () {
      final launch = _buildLaunch(
        model: const AgentModelConfig(
          baseURL: 'https://api.deepseek.com',
          proxyURL: 'http://127.0.0.1:7890',
        ),
      );
      expect(
        launch.environment['DEEPSEEK_BASE_URL'],
        'https://api.deepseek.com',
      );
      expect(launch.environment['HTTPS_PROXY'], 'http://127.0.0.1:7890');
      expect(launch.environment['HTTP_PROXY'], 'http://127.0.0.1:7890');
      expect(launch.environment.length, 6);
    });

    test('apiKey absent（null 或空白）与自定义 credentialRef', () {
      final absent = _buildLaunch(apiKey: null);
      expect(absent.apiKey, isNull);
      expect(absent.environment.containsKey('DEEPSEEK_API_KEY'), isFalse);
      expect(absent.environment.length, 2);

      final blank = _buildLaunch(apiKey: '   ');
      expect(blank.apiKey, isNull);
      expect(blank.environment.containsKey('DEEPSEEK_API_KEY'), isFalse);

      final customRef = _buildLaunch(
        model: const AgentModelConfig(credentialRef: 'MY_AGENT_KEY'),
      );
      expect(customRef.environment['MY_AGENT_KEY'], 'sk-test');
      expect(customRef.environment.containsKey('DEEPSEEK_API_KEY'), isFalse);
    });

    test('apiKey 控制字符抛 invalidArgument', () {
      for (final key in <String>[
        'sk-a\nb',
        'sk-a\rb',
        'sk-a\x00b',
        'sk-\u0007',
      ]) {
        expect(
          () => _buildLaunch(apiKey: key),
          _throwsErrorCode(AgentHostErrorCode.invalidArgument),
          reason: key,
        );
      }
      expect(
        () => _buildLaunch(apiKey: '  sk-padded  ').apiKey,
        returnsNormally,
      );
      expect(_buildLaunch(apiKey: '  sk-padded  ').apiKey, 'sk-padded');
    });

    test('mcpToken 非法抛 invalidArgument', () {
      for (final token in <String>['', 'a\rb', 'a\nb', 'a\x00b']) {
        expect(
          () => _buildLaunch(mcpToken: token),
          _throwsErrorCode(AgentHostErrorCode.invalidArgument),
          reason: token,
        );
      }
    });

    test('mcpEndpoint 必须为回环 http(s) URL', () {
      for (final endpoint in <String>[
        '',
        'not-a-url',
        'ftp://127.0.0.1:1236/mcp',
        'http://192.168.1.10:1236/mcp',
        'https://example.com/mcp',
        'http://127.0.0.1.evil.test/mcp',
      ]) {
        expect(
          () => _buildLaunch(mcpEndpoint: endpoint),
          _throwsErrorCode(AgentHostErrorCode.invalidArgument),
          reason: endpoint,
        );
      }
      expect(
        _buildLaunch(mcpEndpoint: 'http://localhost:1236/mcp').mcpEndpoint,
        'http://localhost:1236/mcp',
      );
      expect(
        _buildLaunch(mcpEndpoint: 'http://[::1]:1236/mcp').mcpEndpoint,
        'http://[::1]:1236/mcp',
      );
    });

    test('三路径必须为非空绝对路径', () {
      for (final path in <String>['', 'relative/path', '   ']) {
        expect(
          () => _buildLaunch(dshHome: path),
          _throwsErrorCode(AgentHostErrorCode.invalidArgument),
          reason: 'dshHome: $path',
        );
        expect(
          () => _buildLaunch(workingDirectory: path),
          _throwsErrorCode(AgentHostErrorCode.invalidArgument),
          reason: 'workingDirectory: $path',
        );
        expect(
          () => _buildLaunch(patchesDirectory: path),
          _throwsErrorCode(AgentHostErrorCode.invalidArgument),
          reason: 'patchesDirectory: $path',
        );
      }
      expect(
        () => _buildLaunch(
          dshHome: '/abs/dsh_home',
          workingDirectory: '/abs/workspace',
          patchesDirectory: '/abs/patches',
        ),
        returnsNormally,
      );
      expect(
        () => _buildLaunch(
          dshHome: r'C:\data\dsh_home',
          workingDirectory: r'C:\data\workspace',
          patchesDirectory: r'C:\data\patches',
        ),
        returnsNormally,
      );
    });

    test('model 非法抛 invalidConfig', () {
      expect(
        () => _buildLaunch(model: const AgentModelConfig(provider: '')),
        _throwsErrorCode(AgentHostErrorCode.invalidConfig),
      );
      expect(
        () => _buildLaunch(model: const AgentModelConfig(baseURL: 'ftp://x')),
        _throwsErrorCode(AgentHostErrorCode.invalidConfig),
      );
    });

    test('toString 不泄露凭据与环境值', () {
      final launch = _buildLaunch(
        model: const AgentModelConfig(baseURL: 'https://api.deepseek.com'),
      );
      final text = launch.toString();
      expect(text, contains('downloaded:0.3.0-rc.2'));
      expect(text, contains('model: deepseek-official/deepseek-v4-flash'));
      expect(text, contains('mcpToken: ***'));
      expect(text, contains('apiKey: ***'));
      expect(
        text,
        contains(
          'environment keys: [DSH_HOME, DSH_TELEMETRY_MODE, DEEPSEEK_API_KEY, DEEPSEEK_BASE_URL]',
        ),
      );
      expect(text, isNot(contains('sk-test')));
      expect(text, isNot(contains('mcp-token')));
      expect(text, isNot(contains('https://api.deepseek.com')));
      expect(text, contains('C:/data/agent_store/agent_host/dsh_home'));
      expect(_buildLaunch(apiKey: null).toString(), contains('apiKey: absent'));
    });

    test('相等性', () {
      expect(_buildLaunch(), equals(_buildLaunch()));
      expect(_buildLaunch().hashCode, _buildLaunch().hashCode);
      expect(_buildLaunch(apiKey: 'x'), isNot(equals(_buildLaunch())));
      expect(_buildLaunch(mcpToken: 'other'), isNot(equals(_buildLaunch())));
    });
  });

  group('(h) 审批与提问', () {
    test('ApprovalDecision / ApprovalOutcome', () {
      expect(ApprovalDecision.allowedOnce.wireValue, 'allowed-once');
      expect(ApprovalDecision.rejected.wireValue, 'rejected');
      expect(ApprovalDecision.values, hasLength(2));
      expect(
        ApprovalOutcome.parse('allowed-once'),
        ApprovalOutcome.allowedOnce,
      );
      expect(ApprovalOutcome.parse('rejected'), ApprovalOutcome.rejected);
      expect(ApprovalOutcome.parse('cancelled'), ApprovalOutcome.cancelled);
      expect(ApprovalOutcome.parse('unknown'), ApprovalOutcome.unknown);
      expect(ApprovalOutcome.parse('wat'), ApprovalOutcome.unknown);
      expect(ApprovalOutcome.parse(''), ApprovalOutcome.unknown);
      expect(ApprovalOutcome.parse('ALLOWED-ONCE'), ApprovalOutcome.unknown);
      expect(ApprovalOutcome.parse(' allowed-once '), ApprovalOutcome.unknown);
    });

    test('QuestionAnswerItem.toJson', () {
      expect(
        const QuestionAnswerItem(
          id: 'q1',
          selected: <String>['a', 'b'],
          custom: 'hi',
        ).toJson(),
        <String, Object?>{
          'id': 'q1',
          'selected': <String>['a', 'b'],
          'custom': 'hi',
        },
      );
      expect(const QuestionAnswerItem(id: 'q2').toJson(), <String, Object?>{
        'id': 'q2',
        'selected': <String>[],
      });
      expect(
        const QuestionAnswerItem(
          id: 'q3',
          custom: '',
        ).toJson().containsKey('custom'),
        isFalse,
      );
      expect(
        const QuestionAnswerItem(
          id: 'q4',
          selected: <String>['x'],
          custom: 'c',
        ),
        isNot(
          equals(
            const QuestionAnswerItem(
              id: 'q4',
              selected: <String>['x'],
              custom: 'd',
            ),
          ),
        ),
      );
      expect(
        const QuestionAnswerItem(id: 'q5', selected: <String>['x', 'y']),
        equals(
          const QuestionAnswerItem(id: 'q5', selected: <String>['x', 'y']),
        ),
      );
    });

    test('QuestionAnswer 序列化与校验', () {
      const item = QuestionAnswerItem(
        id: 'q1',
        selected: <String>['a'],
        custom: 'hi',
      );
      const answer = QuestionAnswer(answers: <QuestionAnswerItem>[item]);
      expect(answer.toJson(), <String, Object?>{
        'answers': <Map<String, Object?>>[
          <String, Object?>{
            'id': 'q1',
            'selected': <String>['a'],
            'custom': 'hi',
          },
        ],
      });
      final restored = QuestionAnswer.fromJsonMap(answer.toJson());
      expect(restored, answer);
      expect(restored.hashCode, answer.hashCode);
      expect(restored.answers.first.selected, <String>['a']);
      expect(restored.answers.first.custom, 'hi');

      final cancelled = QuestionAnswer.cancelled();
      expect(cancelled.cancelled, isTrue);
      expect(cancelled.answers, isEmpty);
      expect(cancelled.toJson(), <String, Object?>{'cancelled': true});
      final restoredCancelled = QuestionAnswer.fromJsonMap(cancelled.toJson());
      expect(restoredCancelled.cancelled, isTrue);
      expect(restoredCancelled.answers, isEmpty);
      expect(restoredCancelled, cancelled);

      final empty = QuestionAnswer.fromJsonMap(<String, Object?>{
        'answers': <Object?>[],
      });
      expect(empty.cancelled, isFalse);
      expect(empty.answers, isEmpty);

      expect(
        () => QuestionAnswer.fromJsonMap(<String, Object?>{
          'cancelled': true,
          'answers': <Object?>[
            <String, Object?>{'id': 'q'},
          ],
        }),
        _throwsErrorCode(AgentHostErrorCode.invalidArgument),
      );
      expect(
        () => QuestionAnswer.fromJsonMap(<String, Object?>{'cancelled': 'yes'}),
        _throwsErrorCode(AgentHostErrorCode.invalidArgument),
      );
      expect(
        () => QuestionAnswer.fromJsonMap(<String, Object?>{'answers': 'x'}),
        _throwsErrorCode(AgentHostErrorCode.invalidArgument),
      );
      expect(
        () => QuestionAnswer.fromJsonMap(<String, Object?>{
          'answers': <Object?>['bad'],
        }),
        _throwsErrorCode(AgentHostErrorCode.invalidArgument),
      );
      expect(
        () => QuestionAnswer.fromJsonMap(<String, Object?>{
          'answers': <Object?>[
            <String, Object?>{'id': 1},
          ],
        }),
        _throwsErrorCode(AgentHostErrorCode.invalidArgument),
      );
      expect(
        () => QuestionAnswer.fromJsonMap(<String, Object?>{
          'answers': <Object?>[
            <String, Object?>{
              'id': 'a',
              'selected': <Object?>[1],
            },
          ],
        }),
        _throwsErrorCode(AgentHostErrorCode.invalidArgument),
      );
    });
  });

  group('(i) 事件与值模型', () {
    test('AgentCapabilities / AgentHostProcessInfo / HostStartInfo', () {
      expect(AgentCapabilities.none.approvals, isFalse);
      expect(AgentCapabilities.none.userQuestions, isFalse);
      expect(AgentCapabilities.none.sessionResume, isFalse);
      expect(AgentCapabilities.sdkProfile.approvals, isTrue);
      expect(AgentCapabilities.sdkProfile.userQuestions, isTrue);
      expect(AgentCapabilities.sdkProfile.sessionResume, isTrue);
      expect(
        const AgentCapabilities(
          approvals: true,
          userQuestions: true,
          sessionResume: true,
        ),
        AgentCapabilities.sdkProfile,
      );
      expect(
        AgentCapabilities.sdkProfile.hashCode,
        const AgentCapabilities(
          approvals: true,
          userQuestions: true,
          sessionResume: true,
        ).hashCode,
      );
      expect(_startInfo(), _startInfo());
      expect(_startInfo().hashCode, _startInfo().hashCode);
      expect(_startInfo().process.processId, 123);
      expect(_startInfo().process.source, AgentRuntimeSource.downloaded);
      expect(_startInfo().process.spawnViaShell, isFalse);
      expect(_startInfo().process.runtimeVersion, '0.3.0-rc.2');
      expect(_startInfo().serverVersion, '0.0.1');
      expect(_startInfo().initializeElapsed, const Duration(seconds: 3));
    });

    test('AgentHostStarted / AgentHostExited / ProtocolError', () {
      final started = AgentHostStarted(_startInfo(), at: _at);
      expect(started.at, _at);
      expect(started.info.serverVersion, '0.0.1');
      expect(AgentHostStarted(_startInfo(), at: _at), started);
      expect(
        started.hashCode,
        AgentHostStarted(_startInfo(), at: _at).hashCode,
      );
      expect(
        AgentHostStarted(_startInfo(), at: DateTime.utc(2026, 1, 2, 3, 4, 6)),
        isNot(equals(started)),
      );

      final exited = AgentHostExited(
        at: _at,
        exitCode: 0,
        signal: null,
        expected: true,
        stderrTail: null,
      );
      expect(
        AgentHostExited(
          at: _at,
          exitCode: 0,
          signal: null,
          expected: true,
          stderrTail: null,
        ),
        exited,
      );
      expect(
        AgentHostExited(at: _at, exitCode: 1, expected: true),
        isNot(equals(exited)),
      );
      expect(
        AgentHostExited(at: _at, exitCode: 0, expected: false),
        isNot(equals(exited)),
      );

      final proto = AgentHostProtocolError(
        at: _at,
        code: AgentHostErrorCode.protocolError,
        message: 'bad',
        method: 'x',
        framePreview: 'y',
      );
      expect(proto.code, AgentHostErrorCode.protocolError);
      expect(
        AgentHostProtocolError(
          at: _at,
          code: AgentHostErrorCode.protocolError,
          message: 'bad',
          method: 'x',
          framePreview: 'y',
        ),
        proto,
      );
      expect(
        AgentHostProtocolError(
          at: _at,
          code: AgentHostErrorCode.protocolError,
          message: 'bad',
        ),
        isNot(equals(proto)),
      );
    });

    test('回合 / 消息 / 工具 / 上下文 / 状态事件', () {
      const toolCall = AssistantToolCall(
        callId: 'c1',
        name: 'mcp__legado__debug_source',
        argumentsPreview: '{}',
      );
      const usage = TokenUsage(
        inputTokens: 10,
        outputTokens: 5,
        totalTokens: 15,
      );
      final message = AssistantMessage(
        at: _at,
        sessionId: 'session-a',
        turn: 1,
        step: 1,
        messageId: 'm1',
        text: 'hi',
        toolCalls: const <AssistantToolCall>[toolCall],
        usage: usage,
      );
      expect(message.toolCalls.first.name, 'mcp__legado__debug_source');
      expect(message.usage, usage);
      expect(
        AssistantMessage(
          at: _at,
          sessionId: 'session-a',
          turn: 1,
          step: 1,
          messageId: 'm1',
          text: 'hi',
          toolCalls: const <AssistantToolCall>[
            AssistantToolCall(
              callId: 'c1',
              name: 'mcp__legado__debug_source',
              argumentsPreview: '{}',
            ),
          ],
          usage: const TokenUsage(
            inputTokens: 10,
            outputTokens: 5,
            totalTokens: 15,
          ),
        ),
        message,
      );
      expect(
        AssistantMessage(
          at: _at,
          sessionId: 'session-a',
          turn: 1,
          step: 1,
          messageId: 'm1',
          text: 'other',
          toolCalls: const <AssistantToolCall>[toolCall],
          usage: usage,
        ),
        isNot(equals(message)),
      );
      expect(
        const TokenUsage(inputTokens: 1, outputTokens: 2, totalTokens: 3),
        const TokenUsage(inputTokens: 1, outputTokens: 2, totalTokens: 3),
      );
      expect(
        const TokenUsage(inputTokens: 1, outputTokens: 2, totalTokens: 3),
        isNot(
          equals(
            const TokenUsage(inputTokens: 1, outputTokens: 2, totalTokens: 4),
          ),
        ),
      );
      expect(
        SessionTurnStarted(at: _at, sessionId: 'session-a', turn: 2),
        SessionTurnStarted(at: _at, sessionId: 'session-a', turn: 2),
      );
      expect(
        ToolCallStarted(
          at: _at,
          sessionId: 'session-a',
          turn: 1,
          step: 1,
          callId: 'c1',
          toolName: 'pwsh',
          argumentsPreview: '{}',
        ),
        ToolCallStarted(
          at: _at,
          sessionId: 'session-a',
          turn: 1,
          step: 1,
          callId: 'c1',
          toolName: 'pwsh',
          argumentsPreview: '{}',
        ),
      );
      expect(
        ToolResultReceived(
          at: _at,
          sessionId: 'session-a',
          turn: 1,
          step: 1,
          callId: 'c1',
          isError: true,
          textPreview: 'fail',
        ),
        isNot(
          equals(
            ToolResultReceived(
              at: _at,
              sessionId: 'session-a',
              turn: 1,
              step: 1,
              callId: 'c1',
              isError: false,
              textPreview: 'fail',
            ),
          ),
        ),
      );
      expect(
        SessionContextResolved(
          at: _at,
          sessionId: 'session-a',
          provider: 'deepseek-official',
          model: 'deepseek-v4-flash',
          contextWindow: 128000,
        ),
        SessionContextResolved(
          at: _at,
          sessionId: 'session-a',
          provider: 'deepseek-official',
          model: 'deepseek-v4-flash',
          contextWindow: 128000,
        ),
      );
      expect(
        SessionTurnEnded(
          at: _at,
          sessionId: 'session-a',
          turn: 1,
          kind: SessionTurnEndKind.error,
          rawKind: 'turn/error',
          errorCode: 'auth',
          errorMessage: 'x',
        ),
        isNot(
          equals(
            SessionTurnEnded(
              at: _at,
              sessionId: 'session-a',
              turn: 1,
              kind: SessionTurnEndKind.completed,
            ),
          ),
        ),
      );
      expect(
        SessionStatusChanged(
          at: _at,
          sessionId: 'session-a',
          status: SessionStatus.running,
          rawStatus: 'busy',
        ),
        SessionStatusChanged(
          at: _at,
          sessionId: 'session-a',
          status: SessionStatus.running,
          rawStatus: 'busy',
        ),
      );
    });

    test('审批 / 提问 / 未知事件与收据模型', () {
      final approval = ApprovalRequested(
        at: _at,
        requestId: RpcRequestId.fromWire(7),
        approvalEventId: 'ap-1',
        sessionId: 'session-a',
        toolName: 'pwsh',
        callId: 'c1',
        reason: 'danger',
      );
      expect(approval.requestId.value, '7');
      expect(
        ApprovalRequested(
          at: _at,
          requestId: RpcRequestId.fromWire(7),
          approvalEventId: 'ap-1',
          sessionId: 'session-a',
          toolName: 'pwsh',
          callId: 'c1',
          reason: 'danger',
        ),
        approval,
      );
      expect(
        ApprovalRequested(
          at: _at,
          requestId: RpcRequestId.fromWire('7'),
          approvalEventId: 'ap-1',
          sessionId: 'session-a',
          toolName: 'pwsh',
          callId: 'c1',
          reason: 'danger',
        ),
        isNot(equals(approval)),
      );
      expect(
        ApprovalResolved(
          at: _at,
          approvalEventId: 'ap-1',
          callId: 'c1',
          toolName: 'pwsh',
          outcome: ApprovalOutcome.rejected,
          rawOutcome: 'rejected',
          sessionId: 'session-a',
        ),
        ApprovalResolved(
          at: _at,
          approvalEventId: 'ap-1',
          callId: 'c1',
          toolName: 'pwsh',
          outcome: ApprovalOutcome.rejected,
          rawOutcome: 'rejected',
          sessionId: 'session-a',
        ),
      );

      const question = AgentQuestion(
        id: 'q1',
        question: '选择?',
        header: 'h',
        detail: 'd',
        multiSelect: true,
        options: <AgentQuestionOption>[
          AgentQuestionOption(label: 'A', description: 'a'),
          AgentQuestionOption(label: 'B'),
        ],
      );
      expect(
        question,
        const AgentQuestion(
          id: 'q1',
          question: '选择?',
          header: 'h',
          detail: 'd',
          multiSelect: true,
          options: <AgentQuestionOption>[
            AgentQuestionOption(label: 'A', description: 'a'),
            AgentQuestionOption(label: 'B'),
          ],
        ),
      );
      expect(
        question,
        isNot(
          equals(
            const AgentQuestion(
              id: 'q1',
              question: '选择?',
              header: 'h',
              detail: 'd',
              multiSelect: false,
              options: <AgentQuestionOption>[
                AgentQuestionOption(label: 'A', description: 'a'),
                AgentQuestionOption(label: 'B'),
              ],
            ),
          ),
        ),
      );
      final asked = QuestionAsked(
        at: _at,
        requestId: RpcRequestId.fromWire('req-1'),
        businessRequestId: 'q-001',
        sessionId: 'session-a',
        questions: const <AgentQuestion>[question],
      );
      expect(asked.requestId.value, 'req-1');
      expect(
        QuestionAsked(
          at: _at,
          requestId: RpcRequestId.fromWire('req-1'),
          businessRequestId: 'q-001',
          sessionId: 'session-a',
          questions: const <AgentQuestion>[question],
        ),
        asked,
      );
      expect(
        QuestionAsked(
          at: _at,
          requestId: RpcRequestId.fromWire('req-2'),
          businessRequestId: 'q-001',
          sessionId: 'session-a',
          questions: const <AgentQuestion>[question],
        ),
        isNot(equals(asked)),
      );
      final answered = QuestionAnswered(
        at: _at,
        requestId: RpcRequestId.fromWire('req-1'),
        businessRequestId: 'q-001',
        sessionId: 'session-a',
        cancelled: false,
        answers: const <QuestionAnswerItem>[
          QuestionAnswerItem(id: 'q1', selected: <String>['A']),
        ],
      );
      expect(
        QuestionAnswered(
          at: _at,
          requestId: RpcRequestId.fromWire('req-1'),
          businessRequestId: 'q-001',
          sessionId: 'session-a',
          cancelled: false,
          answers: const <QuestionAnswerItem>[
            QuestionAnswerItem(id: 'q1', selected: <String>['A']),
          ],
        ),
        answered,
      );
      expect(
        UnknownSessionEvent(
          at: _at,
          sessionId: 'session-a',
          type: 'mystery',
          seq: 3,
          dataPreview: '{}',
          truncated: false,
        ),
        UnknownSessionEvent(
          at: _at,
          sessionId: 'session-a',
          type: 'mystery',
          seq: 3,
          dataPreview: '{}',
          truncated: false,
        ),
      );
      expect(
        PromptReceipt(
          sessionId: 'session-a',
          kind: PromptKind.prompt,
          messageId: 'm1',
          acceptedAt: _at,
        ),
        PromptReceipt(
          sessionId: 'session-a',
          kind: PromptKind.prompt,
          messageId: 'm1',
          acceptedAt: _at,
        ),
      );
      expect(
        PromptReceipt(
          sessionId: 'session-a',
          kind: PromptKind.command,
          commandId: 'cmd-1',
          acceptedAt: _at,
        ),
        PromptReceipt(
          sessionId: 'session-a',
          kind: PromptKind.command,
          commandId: 'cmd-1',
          acceptedAt: _at,
        ),
      );
      expect(
        SessionOpenResult(
          session: _summary(),
          contextState: AgentSessionContextState.active,
          resumed: false,
          notice: null,
        ),
        SessionOpenResult(
          session: _summary(),
          contextState: AgentSessionContextState.active,
          resumed: false,
        ),
      );
      expect(
        SessionOpenResult(
          session: _summary(),
          contextState: AgentSessionContextState.active,
          resumed: true,
        ),
        isNot(
          equals(
            SessionOpenResult(
              session: _summary(),
              contextState: AgentSessionContextState.active,
              resumed: false,
            ),
          ),
        ),
      );
    });

    test('sealed AgentHostEvent 全部子类可携带 at', () {
      final events = <AgentHostEvent>[
        AgentHostStarted(_startInfo(), at: _at),
        AgentHostExited(at: _at, expected: false),
        AgentHostProtocolError(
          at: _at,
          code: AgentHostErrorCode.protocolError,
          message: 'bad frame',
        ),
        SessionTurnStarted(at: _at, sessionId: 's', turn: 1),
        AssistantMessage(
          at: _at,
          sessionId: 's',
          turn: 1,
          step: 0,
          messageId: 'm',
          text: '',
          toolCalls: const <AssistantToolCall>[],
        ),
        ToolCallStarted(
          at: _at,
          sessionId: 's',
          turn: 1,
          step: 0,
          callId: 'c',
          toolName: 't',
          argumentsPreview: '{}',
        ),
        ToolResultReceived(
          at: _at,
          sessionId: 's',
          turn: 1,
          step: 0,
          callId: 'c',
          isError: false,
          textPreview: '',
        ),
        SessionContextResolved(
          at: _at,
          sessionId: 's',
          provider: 'p',
          model: 'm',
        ),
        SessionTurnEnded(
          at: _at,
          sessionId: 's',
          turn: 1,
          kind: SessionTurnEndKind.completed,
        ),
        SessionStatusChanged(
          at: _at,
          sessionId: 's',
          status: SessionStatus.idle,
        ),
        ApprovalRequested(
          at: _at,
          requestId: RpcRequestId.fromWire('1'),
          sessionId: 's',
          toolName: 't',
          reason: 'r',
        ),
        ApprovalResolved(
          at: _at,
          sessionId: 's',
          outcome: ApprovalOutcome.cancelled,
        ),
        QuestionAsked(
          at: _at,
          requestId: RpcRequestId.fromWire(2),
          businessRequestId: 'b',
          sessionId: 's',
          questions: const <AgentQuestion>[],
        ),
        QuestionAnswered(
          at: _at,
          requestId: RpcRequestId.fromWire(3),
          businessRequestId: 'b',
          sessionId: 's',
          cancelled: true,
          answers: const <QuestionAnswerItem>[],
        ),
        UnknownSessionEvent(
          at: _at,
          sessionId: 's',
          type: 'mystery',
          seq: 2,
          dataPreview: '{}',
          truncated: false,
        ),
      ];
      expect(events, hasLength(15));
      for (final event in events) {
        expect(event.at, _at);
        expect(event, isA<AgentHostEvent>());
      }
    });
  });

  group('(j) draftSessionEventFor 映射', () {
    test('user.message factory 截断到 8192', () {
      final draft = AgentSessionEventDraft.userMessage(
        sessionId: 's',
        text: 'hello',
        at: _at,
      );
      expect(draft.type.wireValue, 'user.message');
      expect(draft.type, AgentSessionEventType.userMessage);
      expect(draft.sessionId, 's');
      expect(draft.at, _at);
      expect(draft.payload, <String, Object?>{'text': 'hello'});

      final long = AgentSessionEventDraft.userMessage(
        sessionId: 's',
        text: List<String>.filled(9000, 'w').join(),
        at: _at,
      );
      expect((long.payload['text']! as String).runes.length, 8193);
      expect(
        AgentSessionEventDraft.userMessage(
          sessionId: 's',
          text: 'hello',
          at: _at,
        ),
        draft,
      );
    });

    test('turn.started', () {
      final draft = draftSessionEventFor(
        SessionTurnStarted(at: _at, sessionId: 'session-a', turn: 2),
      );
      expect(draft, isNotNull);
      expect(draft!.type.wireValue, 'turn.started');
      expect(draft.sessionId, 'session-a');
      expect(draft.at, _at);
      expect(draft.payload, <String, Object?>{'turn': 2});
    });

    test('assistant.message', () {
      final draft = draftSessionEventFor(
        AssistantMessage(
          at: _at,
          sessionId: 's',
          turn: 1,
          step: 2,
          messageId: 'm1',
          text: 'hello',
          toolCalls: const <AssistantToolCall>[
            AssistantToolCall(callId: 'c1', name: 'n', argumentsPreview: 'p'),
          ],
        ),
      )!;
      expect(draft.type.wireValue, 'assistant.message');
      expect(draft.payload.keys.toSet(), <String>{
        'turn',
        'step',
        'messageId',
        'text',
        'toolCalls',
      });
      expect(draft.payload['turn'], 1);
      expect(draft.payload['step'], 2);
      expect(draft.payload['messageId'], 'm1');
      expect(draft.payload['text'], 'hello');
      expect(draft.payload['toolCalls'], <Map<String, Object?>>[
        <String, Object?>{'callId': 'c1', 'name': 'n', 'argumentsPreview': 'p'},
      ]);

      final withUsage = draftSessionEventFor(
        AssistantMessage(
          at: _at,
          sessionId: 's',
          turn: 1,
          step: 0,
          messageId: 'm',
          text: '',
          toolCalls: const <AssistantToolCall>[],
          usage: const TokenUsage(
            inputTokens: 1,
            outputTokens: 2,
            totalTokens: 3,
          ),
        ),
      )!;
      expect(withUsage.payload.keys, contains('usage'));
      expect(withUsage.payload['usage'], <String, Object?>{
        'inputTokens': 1,
        'outputTokens': 2,
        'totalTokens': 3,
      });

      final truncated = draftSessionEventFor(
        AssistantMessage(
          at: _at,
          sessionId: 's',
          turn: 1,
          step: 0,
          messageId: 'm',
          text: List<String>.filled(9000, 'x').join(),
          toolCalls: const <AssistantToolCall>[],
        ),
      )!;
      expect((truncated.payload['text']! as String).runes.length, 8193);
    });

    test('tool.call / tool.result', () {
      final call = draftSessionEventFor(
        ToolCallStarted(
          at: _at,
          sessionId: 's',
          turn: 1,
          step: 2,
          callId: 'c1',
          toolName: 'pwsh',
          argumentsPreview: '{"command":"ls"}',
        ),
      )!;
      expect(call.type.wireValue, 'tool.call');
      expect(call.payload.keys.toSet(), <String>{
        'turn',
        'step',
        'callId',
        'toolName',
        'argumentsPreview',
      });
      expect(call.payload['turn'], 1);
      expect(call.payload['step'], 2);
      expect(call.payload['callId'], 'c1');
      expect(call.payload['toolName'], 'pwsh');
      expect(call.payload['argumentsPreview'], '{"command":"ls"}');

      final result = draftSessionEventFor(
        ToolResultReceived(
          at: _at,
          sessionId: 's',
          turn: 1,
          step: 2,
          callId: 'c1',
          isError: true,
          textPreview: 'boom',
        ),
      )!;
      expect(result.type.wireValue, 'tool.result');
      expect(result.payload.keys.toSet(), <String>{
        'turn',
        'step',
        'callId',
        'isError',
        'textPreview',
      });
      expect(result.payload['isError'], isTrue);
      expect(result.payload['textPreview'], 'boom');
    });

    test('approval.requested 不含传输 requestId 且 reason 截断到 1024', () {
      final draft = draftSessionEventFor(
        ApprovalRequested(
          at: _at,
          requestId: RpcRequestId.fromWire('rpc-1'),
          approvalEventId: 'ap-1',
          sessionId: 's',
          toolName: 'pwsh',
          callId: 'c1',
          reason: List<String>.filled(2000, 'y').join(),
        ),
      )!;
      expect(draft.type.wireValue, 'approval.requested');
      expect(draft.payload.keys.toSet(), <String>{
        'approvalEventId',
        'toolName',
        'callId',
        'reason',
      });
      expect(draft.payload.containsKey('requestId'), isFalse);
      expect(draft.payload['approvalEventId'], 'ap-1');
      expect(draft.payload['toolName'], 'pwsh');
      expect(draft.payload['callId'], 'c1');
      expect((draft.payload['reason']! as String).runes.length, 1025);
    });

    test('approval.resolved 使用 rawOutcome 回落 wireValue', () {
      final draft = draftSessionEventFor(
        ApprovalResolved(
          at: _at,
          approvalEventId: 'ap-1',
          callId: 'c1',
          toolName: 'pwsh',
          outcome: ApprovalOutcome.unknown,
          rawOutcome: 'weird',
          sessionId: 's',
        ),
      )!;
      expect(draft.type.wireValue, 'approval.resolved');
      expect(draft.payload, <String, Object?>{
        'approvalEventId': 'ap-1',
        'callId': 'c1',
        'toolName': 'pwsh',
        'outcome': 'weird',
      });
      expect(draft.payload.containsKey('requestId'), isFalse);

      final rejected = draftSessionEventFor(
        ApprovalResolved(
          at: _at,
          outcome: ApprovalOutcome.rejected,
          rawOutcome: null,
          sessionId: 's',
        ),
      )!;
      expect(rejected.payload, <String, Object?>{
        'approvalEventId': null,
        'callId': null,
        'toolName': null,
        'outcome': 'rejected',
      });
    });

    test('question.asked 不含传输 requestId 且字段完整', () {
      final draft = draftSessionEventFor(
        QuestionAsked(
          at: _at,
          requestId: RpcRequestId.fromWire('rpc-req'),
          businessRequestId: 'biz-1',
          sessionId: 's',
          questions: const <AgentQuestion>[
            AgentQuestion(
              id: 'q1',
              question: '选?',
              header: null,
              detail: null,
              multiSelect: false,
              options: null,
            ),
          ],
        ),
      )!;
      expect(draft.type.wireValue, 'question.asked');
      expect(draft.payload.keys.toSet(), <String>{
        'businessRequestId',
        'questions',
      });
      expect(draft.payload.containsKey('requestId'), isFalse);
      expect(draft.payload['businessRequestId'], 'biz-1');
      final questions =
          draft.payload['questions']! as List<Map<String, Object?>>;
      expect(questions, hasLength(1));
      expect(questions.first.keys.toSet(), <String>{
        'id',
        'question',
        'header',
        'detail',
        'multiSelect',
        'options',
      });
      expect(questions.first['id'], 'q1');
      expect(questions.first['question'], '选?');
      expect(questions.first['header'], isNull);
      expect(questions.first['detail'], isNull);
      expect(questions.first['multiSelect'], isFalse);
      expect(questions.first['options'], isNull);

      final withOptions = draftSessionEventFor(
        QuestionAsked(
          at: _at,
          requestId: RpcRequestId.fromWire(9),
          businessRequestId: 'biz-2',
          sessionId: 's',
          questions: const <AgentQuestion>[
            AgentQuestion(
              id: 'q2',
              question: 'q',
              options: <AgentQuestionOption>[
                AgentQuestionOption(label: 'A', description: 'desc'),
                AgentQuestionOption(label: 'B'),
              ],
            ),
          ],
        ),
      )!;
      final firstQuestion =
          (withOptions.payload['questions']! as List<Map<String, Object?>>)
              .first;
      final options = firstQuestion['options']! as List<Map<String, Object?>>;
      expect(options, hasLength(2));
      expect(options.first.keys.toSet(), <String>{'label', 'description'});
      expect(options.first['label'], 'A');
      expect(options.first['description'], 'desc');
      expect(options.last['description'], isNull);
    });

    test('question.answered', () {
      final draft = draftSessionEventFor(
        QuestionAnswered(
          at: _at,
          requestId: RpcRequestId.fromWire(9),
          businessRequestId: 'biz-1',
          sessionId: 's',
          cancelled: false,
          answers: const <QuestionAnswerItem>[
            QuestionAnswerItem(id: 'q1', selected: <String>['a'], custom: 'hi'),
          ],
        ),
      )!;
      expect(draft.type.wireValue, 'question.answered');
      expect(draft.payload.keys.toSet(), <String>{
        'businessRequestId',
        'cancelled',
        'answers',
      });
      expect(draft.payload.containsKey('requestId'), isFalse);
      expect(draft.payload['businessRequestId'], 'biz-1');
      expect(draft.payload['cancelled'], isFalse);
      final answers = draft.payload['answers']! as List<Map<String, Object?>>;
      expect(answers, hasLength(1));
      expect(answers.first, <String, Object?>{
        'id': 'q1',
        'selected': <String>['a'],
        'custom': 'hi',
      });

      final cancelled = draftSessionEventFor(
        QuestionAnswered(
          at: _at,
          requestId: RpcRequestId.fromWire(10),
          businessRequestId: 'biz-1',
          sessionId: 's',
          cancelled: true,
          answers: const <QuestionAnswerItem>[],
        ),
      )!;
      expect(cancelled.payload, <String, Object?>{
        'businessRequestId': 'biz-1',
        'cancelled': true,
        'answers': <Map<String, Object?>>[],
      });
    });

    test('turn.ended（含 rawKind/errorCode/errorMessage 与截断）', () {
      final draft = draftSessionEventFor(
        SessionTurnEnded(
          at: _at,
          sessionId: 's',
          turn: 1,
          kind: SessionTurnEndKind.error,
          rawKind: 'turn/error',
          errorCode: 'E_AUTH',
          errorMessage: 'bad key',
        ),
      )!;
      expect(draft.type.wireValue, 'turn.ended');
      expect(draft.payload, <String, Object?>{
        'turn': 1,
        'kind': 'error',
        'rawKind': 'turn/error',
        'errorCode': 'E_AUTH',
        'errorMessage': 'bad key',
      });

      final truncated = draftSessionEventFor(
        SessionTurnEnded(
          at: _at,
          sessionId: 's',
          turn: 1,
          kind: SessionTurnEndKind.error,
          errorMessage: List<String>.filled(2000, 'z').join(),
        ),
      )!;
      expect((truncated.payload['errorMessage']! as String).runes.length, 1025);
      expect(truncated.payload['rawKind'], isNull);
    });

    test('session.status 透传 rawStatus', () {
      final draft = draftSessionEventFor(
        SessionStatusChanged(
          at: _at,
          sessionId: 's',
          status: SessionStatus.running,
          rawStatus: 'busy',
        ),
      )!;
      expect(draft.type.wireValue, 'session.status');
      expect(draft.payload, <String, Object?>{'status': 'busy'});
      final fallback = draftSessionEventFor(
        SessionStatusChanged(
          at: _at,
          sessionId: 's',
          status: SessionStatus.running,
          rawStatus: null,
        ),
      )!;
      expect(fallback.payload, <String, Object?>{'status': 'running'});
    });

    test('context.resolved', () {
      final draft = draftSessionEventFor(
        SessionContextResolved(
          at: _at,
          sessionId: 's',
          provider: 'deepseek-official',
          model: 'deepseek-v4-flash',
          contextWindow: 128000,
        ),
      )!;
      expect(draft.type.wireValue, 'context.resolved');
      expect(draft.payload, <String, Object?>{
        'provider': 'deepseek-official',
        'model': 'deepseek-v4-flash',
        'contextWindow': 128000,
      });
    });

    test('不可映射事件返回 null', () {
      expect(
        draftSessionEventFor(AgentHostStarted(_startInfo(), at: _at)),
        isNull,
      );
      expect(
        draftSessionEventFor(AgentHostExited(at: _at, expected: true)),
        isNull,
      );
      expect(
        draftSessionEventFor(
          AgentHostProtocolError(
            at: _at,
            code: AgentHostErrorCode.protocolError,
            message: 'x',
          ),
        ),
        isNull,
      );
      expect(
        draftSessionEventFor(
          UnknownSessionEvent(
            at: _at,
            sessionId: 's',
            type: 'mystery',
            seq: 1,
            dataPreview: '',
            truncated: false,
          ),
        ),
        isNull,
      );
    });
  });

  group('(k) 会话存储模型', () {
    test('AgentSessionEventRecord JSON 往返与相等性', () {
      final record = AgentSessionEventRecord(
        seq: 1,
        at: _at,
        sessionId: 's',
        type: AgentSessionEventType.turnStarted,
        payload: <String, Object?>{
          'turn': 1,
          'nested': <String, Object?>{
            'a': <int>[1, 2],
          },
        },
      );
      expect(record.toJson(), <String, Object?>{
        'schemaVersion': 1,
        'seq': 1,
        'at': '2026-01-02T03:04:05.000Z',
        'sessionId': 's',
        'type': 'turn.started',
        'payload': <String, Object?>{
          'turn': 1,
          'nested': <String, Object?>{
            'a': <int>[1, 2],
          },
        },
      });
      final restored = AgentSessionEventRecord.fromJson(record.toJson());
      expect(restored, record);
      expect(restored.hashCode, record.hashCode);
      expect(restored.at, _at);
      expect(restored.type, AgentSessionEventType.turnStarted);

      final other = AgentSessionEventRecord(
        seq: 1,
        at: _at,
        sessionId: 's',
        type: AgentSessionEventType.turnStarted,
        payload: <String, Object?>{'turn': 2},
      );
      expect(other, isNot(equals(record)));
      expect(AgentSessionEventType.values, hasLength(12));
    });

    test('AgentSessionEventRecord 非法输入抛 AgentStoreException', () {
      Map<String, Object?> valid() => <String, Object?>{
        'schemaVersion': 1,
        'seq': 1,
        'at': '2026-01-02T03:04:05Z',
        'sessionId': 's',
        'type': 'turn.started',
        'payload': <String, Object?>{},
      };
      expect(
        () => AgentSessionEventRecord.fromJson(valid()..['schemaVersion'] = 2),
        _throwsStoreFailure(),
      );
      expect(
        () => AgentSessionEventRecord.fromJson(valid()..['seq'] = 0),
        _throwsStoreFailure(),
      );
      expect(
        () => AgentSessionEventRecord.fromJson(valid()..['seq'] = '1'),
        _throwsStoreFailure(),
      );
      expect(
        () => AgentSessionEventRecord.fromJson(valid()..['at'] = 'nope'),
        _throwsStoreFailure(),
      );
      expect(
        () => AgentSessionEventRecord.fromJson(valid()..['sessionId'] = 3),
        _throwsStoreFailure(),
      );
      expect(
        () => AgentSessionEventRecord.fromJson(valid()..['type'] = 'nope'),
        _throwsStoreFailure(),
      );
      expect(
        () => AgentSessionEventRecord.fromJson(
          valid()..['payload'] = <Object?>[],
        ),
        _throwsStoreFailure(),
      );
      expect(
        () => AgentSessionEventRecord.fromJson(<String, Object?>{
          'schemaVersion': 1,
          'seq': 1,
          'at': '2026-01-02T03:04:05Z',
          'sessionId': 's',
          'type': 'turn.started',
        }),
        _throwsStoreFailure(),
      );
    });

    test('AgentSessionSummary 序列化、copyWith 与非法输入', () {
      final summary = _summary();
      expect(summary.toJson(), <String, Object?>{
        'id': 'session-a',
        'title': 't',
        'createdAt': '2026-01-02T03:04:05.000Z',
        'updatedAt': '2026-01-02T03:04:05.000Z',
        'runtimeVersion': '0.3.0-rc.2',
        'model': 'deepseek-v4-flash',
        'contextState': 'active',
        'draftRefs': <String>['draft-1'],
        'lastStatus': 'idle',
      });
      final restored = AgentSessionSummary.fromJson(summary.toJson());
      expect(restored, summary);
      expect(restored.hashCode, summary.hashCode);
      expect(restored.draftRefs, <String>['draft-1']);

      final copied = summary.copyWith(
        title: 'new',
        lastStatus: AgentSessionLastStatus.running,
      );
      expect(copied.title, 'new');
      expect(copied.lastStatus, AgentSessionLastStatus.running);
      expect(copied.id, 'session-a');
      expect(copied.contextState, AgentSessionContextState.active);
      expect(copied.draftRefs, <String>['draft-1']);

      expect(
        () => AgentSessionSummary.fromJson(
          summary.toJson()..['contextState'] = 'gone',
        ),
        _throwsStoreFailure(),
      );
      expect(
        () => AgentSessionSummary.fromJson(
          summary.toJson()..['lastStatus'] = 'weird',
        ),
        _throwsStoreFailure(),
      );
      expect(
        () => AgentSessionSummary.fromJson(
          summary.toJson()..['draftRefs'] = <Object?>[1],
        ),
        _throwsStoreFailure(),
      );
      expect(
        () => AgentSessionSummary.fromJson(
          summary.toJson()..['createdAt'] = 'nope',
        ),
        _throwsStoreFailure(),
      );
      expect(
        () =>
            AgentSessionSummary.fromJson(summary.toJson()..['updatedAt'] = 12),
        _throwsStoreFailure(),
      );
      expect(
        () => AgentSessionSummary.fromJson(summary.toJson()..remove('id')),
        _throwsStoreFailure(),
      );
      expect(
        () => AgentSessionSummary.fromJson(summary.toJson()..['model'] = 1),
        _throwsStoreFailure(),
      );
    });

    test('AgentSessionIndex 序列化与非法输入', () {
      expect(const AgentSessionIndex().sessions, isEmpty);
      final index = AgentSessionIndex(
        sessions: <AgentSessionSummary>[
          _summary(),
          _summary(id: 'session-b', title: 'second'),
        ],
      );
      final json = index.toJson();
      expect(json['schemaVersion'], 1);
      expect(json['sessions'], hasLength(2));
      final restored = AgentSessionIndex.fromJson(json);
      expect(restored, index);
      expect(restored.hashCode, index.hashCode);
      expect(restored.sessions.last.id, 'session-b');

      expect(
        () => AgentSessionIndex.fromJson(<String, Object?>{
          'schemaVersion': 2,
          'sessions': <Object?>[],
        }),
        _throwsStoreFailure(),
      );
      expect(
        () => AgentSessionIndex.fromJson(<String, Object?>{'schemaVersion': 1}),
        _throwsStoreFailure(),
      );
      expect(
        () => AgentSessionIndex.fromJson(<String, Object?>{
          'schemaVersion': 1,
          'sessions': 'x',
        }),
        _throwsStoreFailure(),
      );
      expect(
        () => AgentSessionIndex.fromJson(<String, Object?>{
          'schemaVersion': 1,
          'sessions': <Object?>['x'],
        }),
        _throwsStoreFailure(),
      );
    });
  });

  group('(l) 会话 ID、标题与布局', () {
    test('AgentSessionId', () {
      expect(AgentSessionId.isValid('session-abc'), isTrue);
      expect(AgentSessionId.isValid('A'), isTrue);
      expect(AgentSessionId.isValid('a.b-c_1'), isTrue);
      expect(AgentSessionId.isValid('1abc'), isTrue);
      expect(
        AgentSessionId.isValid(List<String>.filled(128, 'a').join()),
        isTrue,
      );
      expect(
        AgentSessionId.isValid(List<String>.filled(129, 'a').join()),
        isFalse,
      );
      for (final invalid in <String>[
        '',
        '../x',
        'a/b',
        r'a\b',
        '-abc',
        '.abc',
        '_abc',
        'a b',
        '会话',
        'a#b',
      ]) {
        expect(AgentSessionId.isValid(invalid), isFalse, reason: invalid);
      }
      expect(
        AgentSessionId.pattern.pattern,
        r'^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$',
      );
      final id = AgentSessionId.generate();
      expect(AgentSessionId.isValid(id), isTrue);
      expect(id.startsWith('session-'), isTrue);
      expect(id.length, 40);
      expect(RegExp(r'^session-[0-9a-f]{32}$').hasMatch(id), isTrue);
      expect(AgentSessionId.generate(), isNot(equals(id)));
    });

    test('sessionTitleFromPrompt', () {
      expect(sessionTitleFromPrompt('  hello   world  '), 'hello world');
      expect(sessionTitleFromPrompt('a\n\tb  c'), 'a b c');
      expect(sessionTitleFromPrompt('   '), '');
      expect(sessionTitleFromPrompt(''), '');
      expect(sessionTitleFromPrompt('short'), 'short');
      final cjk = sessionTitleFromPrompt(List<String>.filled(40, '龙').join());
      expect(cjk.runes.length, 32);
      expect(cjk.endsWith('…'), isFalse);
      expect(cjk, List<String>.filled(32, '龙').join());
      final emojiChars = List<String>.filled(40, '😀').join();
      final emojiResult = sessionTitleFromPrompt(emojiChars);
      expect(emojiResult.runes.length, 32);
      expect(emojiResult, List<String>.filled(32, '😀').join());
    });

    test('AgentHostLayout', () {
      const layout = AgentHostLayout('/data/app/agent_store/agent_host');
      expect(layout.rootDirectory, '/data/app/agent_store/agent_host');
      expect(
        layout.configFile,
        '/data/app/agent_store/agent_host/config.v2.json',
      );
      expect(
        layout.legacyConfigFile,
        '/data/app/agent_store/agent_host/config.v1.json',
      );
      expect(
        layout.modelCredentialsFile,
        '/data/app/agent_store/agent_host/model-credentials.v1.json',
      );
      expect(
        layout.runtimesDirectory,
        '/data/app/agent_store/agent_host/runtimes',
      );
      expect(
        layout.runtimeDirectory('win', 'x64', '0.3.0-rc.2'),
        '/data/app/agent_store/agent_host/runtimes/win-x64/0.3.0-rc.2',
      );
      expect(
        layout.downloadsDirectory,
        '/data/app/agent_store/agent_host/downloads',
      );
      expect(
        layout.patchesDirectory,
        '/data/app/agent_store/agent_host/patches',
      );
      expect(
        layout.defaultPatchFile,
        '/data/app/agent_store/agent_host/patches/legado-mcp.patch.yml',
      );
      expect(
        layout.workspaceDirectory,
        '/data/app/agent_store/agent_host/workspace',
      );
      expect(
        layout.dshHomeDirectory,
        '/data/app/agent_store/agent_host/dsh_home',
      );
      expect(
        layout.resourceCacheDirectory,
        '/data/app/agent_store/agent_host/resource_cache',
      );
      expect(
        layout.sessionsDirectory,
        '/data/app/agent_store/agent_host/sessions',
      );
      expect(
        layout.sessionIndexFile,
        '/data/app/agent_store/agent_host/sessions/index.v1.json',
      );
      expect(
        layout.sessionEventsFile('session-abc'),
        '/data/app/agent_store/agent_host/sessions/session-abc.events.v1.jsonl',
      );
      expect(
        () => layout.sessionEventsFile('../evil'),
        _throwsErrorCode(AgentHostErrorCode.invalidArgument),
      );
      expect(
        () => layout.sessionEventsFile('a/b'),
        _throwsErrorCode(AgentHostErrorCode.invalidArgument),
      );
      expect(
        () => layout.sessionEventsFile(''),
        _throwsErrorCode(AgentHostErrorCode.invalidArgument),
      );
      expect(
        () => layout.sessionEventsFile(r'a\b'),
        _throwsErrorCode(AgentHostErrorCode.invalidArgument),
      );

      const trailing = AgentHostLayout('/data/root/');
      expect(trailing.configFile, '/data/root/config.v2.json');
      expect(trailing.legacyConfigFile, '/data/root/config.v1.json');
      expect(
        trailing.sessionEventsFile('session-a'),
        '/data/root/sessions/session-a.events.v1.jsonl',
      );

      final windows = AgentHostLayout(
        r'C:\Users\me\AppData\legado\agent_store\agent_host',
      );
      expect(
        windows.configFile,
        'C:/Users/me/AppData/legado/agent_store/agent_host/config.v2.json',
      );
      expect(
        windows.legacyConfigFile,
        'C:/Users/me/AppData/legado/agent_store/agent_host/config.v1.json',
      );
    });
  });

  group('(m) 模型凭据', () {
    test('ModelCredentialEntry', () {
      final entry = ModelCredentialEntry(value: 'secret-value', updatedAt: _at);
      expect(entry.toJson(), <String, Object?>{
        'value': 'secret-value',
        'updatedAt': '2026-01-02T03:04:05.000Z',
      });
      expect(entry.toString(), isNot(contains('secret-value')));
      expect(entry.toString(), contains('***'));
      expect(entry.toString(), contains('updatedAt'));
      expect(
        entry,
        ModelCredentialEntry(value: 'secret-value', updatedAt: _at),
      );
      expect(
        entry,
        isNot(equals(ModelCredentialEntry(value: 'other', updatedAt: _at))),
      );
    });

    test('ModelCredentialsFile 往返与非法输入', () {
      const empty = ModelCredentialsFile();
      expect(empty.toJson(), <String, Object?>{
        'schemaVersion': 1,
        'credentials': <String, Object?>{},
      });
      expect(ModelCredentialsFile.fromJson(empty.toJson()), empty);

      final file = ModelCredentialsFile(
        credentials: <String, ModelCredentialEntry>{
          'DEEPSEEK_API_KEY': ModelCredentialEntry(
            value: 'sk-x',
            updatedAt: _at,
          ),
        },
      );
      final json = file.toJson();
      expect(json['schemaVersion'], 1);
      final restored = ModelCredentialsFile.fromJson(json);
      expect(restored, file);
      expect(restored.hashCode, file.hashCode);
      expect(restored.credentials['DEEPSEEK_API_KEY']!.value, 'sk-x');

      expect(
        () => ModelCredentialsFile.fromJson(<String, Object?>{
          'schemaVersion': 2,
        }),
        _throwsCredentialsFailure(),
      );
      expect(
        () => ModelCredentialsFile.fromJson(<String, Object?>{
          'schemaVersion': 1,
          'credentials': <String, Object?>{
            'K': <String, Object?>{
              'value': 1,
              'updatedAt': '2026-01-02T03:04:05Z',
            },
          },
        }),
        throwsA(isA<ModelCredentialsException>()),
      );
      expect(
        () => ModelCredentialsFile.fromJson(<String, Object?>{
          'schemaVersion': 1,
          'credentials': <String, Object?>{
            'K': <String, Object?>{'value': 'v', 'updatedAt': 'nope'},
          },
        }),
        throwsA(isA<ModelCredentialsException>()),
      );
      expect(
        () => ModelCredentialsFile.fromJson(<String, Object?>{
          'schemaVersion': 1,
          'credentials': <Object?>[],
        }),
        throwsA(isA<ModelCredentialsException>()),
      );
      expect(ModelCredentialsStore.fileName, 'model-credentials.v1.json');
      expect(
        const AgentHostLayout('/root').modelCredentialsFile,
        '/root/model-credentials.v1.json',
      );
    });
  });

  group('(n) runtime manifest', () {
    test('仓库 scripts/dsh/runtime-manifest.json 可解析且通过校验', () {
      final file = File('../../scripts/dsh/runtime-manifest.json');
      expect(
        file.existsSync(),
        isTrue,
        reason: 'runtime-manifest.json 应位于仓库 scripts/dsh/ 目录',
      );
      final manifest = AgentRuntimeManifest.parse(file.readAsStringSync());
      expect(manifest.schemaVersion, 1);
      expect(manifest.distributionVersion, '0.3.0rc2');
      expect(manifest.runtimeVersion, '0.3.0-rc.2');
      expect(manifest.platform, 'win');
      expect(manifest.arch, 'x64');
      expect(manifest.artifact.kind, 'pypi-wheel');
      expect(manifest.artifact.packageName, 'deepseek-harness-runtime-bin');
      expect(manifest.artifact.version, '0.3.0rc2');
      expect(
        manifest.artifact.fileName,
        'deepseek_harness_runtime_bin-0.3.0rc2-py3-none-win_amd64.whl',
      );
      expect(manifest.artifact.sizeBytes, 91234085);
      expect(manifest.artifact.sha256, startsWith('869fa678'));
      expect(manifest.artifact.sha256.length, 64);
      expect(manifest.artifact.url, startsWith('https://'));
      expect(
        manifest.entry.path,
        'deepseek_harness_runtime/runtime/deepseek-harness-sdk-runtime-win-x64.exe',
      );
      expect(manifest.entry.sizeBytes, 152313344);
      expect(manifest.entry.sha256, startsWith('6b8cc649'));
      expect(manifest.entry.sha256.length, 64);
      expect(manifest.companions, hasLength(1));
      expect(manifest.companions.first.path, endsWith('-rg.exe'));
      expect(manifest.companions.first.sha256, startsWith('f9dde634'));
      expect(manifest.payload, hasLength(9));
      expect(manifest.payload.first.path, manifest.entry.path);
      expect(manifest.payload.first.sizeBytes, 152313344);
      expect(manifest.payload.first.sha256, manifest.entry.sha256);
      expect(manifest.unpackedTotalBytes, 157809848);
      expect(manifest.unpackedFileCount, 12);
      expect(manifest.licenses.expression, 'MIT');
      expect(
        manifest.licenses.licensePath,
        'deepseek_harness_runtime_bin-0.3.0rc2.dist-info/licenses/LICENSE',
      );
      expect(
        manifest.licenses.thirdPartyNoticesPath,
        'deepseek_harness_runtime_bin-0.3.0rc2.dist-info/licenses/THIRD_PARTY_NOTICES.md',
      );
      expect(manifest.source.registry, 'pypi');
      expect(
        manifest.source.indexUrl,
        'https://pypi.org/pypi/deepseek-harness-runtime-bin/json',
      );
      expect(
        manifest.source.uploadedAt,
        DateTime.utc(2026, 12, 15, 14, 54, 30),
      );

      final devFallback = manifest.extra['devFallback'];
      expect(devFallback, isA<Map<String, Object?>>());
      final fallbackMap = devFallback! as Map<String, Object?>;
      expect(fallbackMap['package'], 'dsh');
      expect(fallbackMap['version'], '0.3.0-rc.3');
      expect(fallbackMap['profile'], 'sdk');
      expect(manifest.extra.keys.toSet(), <String>{'devFallback'});

      final json = manifest.toJson();
      expect(json['devFallback'], fallbackMap);
      expect(json['platform'], 'win');
      expect(
        (json['unpacked']! as Map<String, Object?>)['totalBytes'],
        157809848,
      );
      expect((json['unpacked']! as Map<String, Object?>)['fileCount'], 12);
      expect(AgentRuntimeManifest.fromJson(json), manifest);
    });

    test('内联最小 manifest 往返', () {
      final manifest = AgentRuntimeManifest.parse(
        jsonEncode(_minimalManifestMap()),
      );
      expect(manifest.entry.path, 'pkg/runtime.exe');
      expect(manifest.companions, hasLength(1));
      expect(manifest.companions.first.path, 'pkg/rg.exe');
      expect(manifest.payload, hasLength(2));
      expect(manifest.payload.last.sizeBytes, isNull);
      expect(manifest.payload.last.sha256, isNull);
      expect(manifest.unpackedTotalBytes, isNull);
      expect(manifest.unpackedFileCount, isNull);
      expect(manifest.source.uploadedAt, isNull);
      expect(manifest.extra, isEmpty);
      expect(manifest.toJson().containsKey('unpacked'), isFalse);
      expect(
        (manifest.toJson()['source']! as Map<String, Object?>).containsKey(
          'uploadedAt',
        ),
        isFalse,
      );
      expect(() => manifest.validate(), returnsNormally);
      final restored = AgentRuntimeManifest.fromJson(manifest.toJson());
      expect(restored, manifest);
      expect(restored.hashCode, manifest.hashCode);
      expect(
        AgentRuntimeManifest.fromJson(
          manifest.toJson()..['unpacked'] = <String, Object?>{'totalBytes': 9},
        ).unpackedFileCount,
        isNull,
      );
      expect(
        AgentRuntimeManifest.fromJson(
          manifest.toJson()..['unpacked'] = <String, Object?>{'totalBytes': 9},
        ).unpackedTotalBytes,
        9,
      );
    });

    test('manifest 校验拒绝非法值（统一抛 invalidConfig）', () {
      void reject(Map<String, Object?> map) {
        expect(
          () => AgentRuntimeManifest.fromJson(map),
          _throwsErrorCode(AgentHostErrorCode.invalidConfig),
          reason: map.toString(),
        );
      }

      final sha63 = _sha.substring(1);
      final sha65 = '$_sha${'a'}';
      final shaUpper = _sha.toUpperCase();
      final shaNonHex = List<String>.filled(64, 'g').join();

      Map<String, Object?> nested(Map<String, Object?> map, String key) =>
          map[key]! as Map<String, Object?>;

      final badSha = _minimalManifestMap();
      nested(badSha, 'artifact')['sha256'] = sha63;
      reject(badSha);

      final longSha = _minimalManifestMap();
      nested(longSha, 'artifact')['sha256'] = sha65;
      reject(longSha);

      final upperSha = _minimalManifestMap();
      nested(upperSha, 'artifact')['sha256'] = shaUpper;
      reject(upperSha);

      final nonHexSha = _minimalManifestMap();
      nested(nonHexSha, 'artifact')['sha256'] = shaNonHex;
      reject(nonHexSha);

      final entryUpperSha = _minimalManifestMap();
      nested(entryUpperSha, 'entry')['sha256'] = shaUpper;
      reject(entryUpperSha);

      final missingEntry = _minimalManifestMap()..remove('entry');
      reject(missingEntry);

      final missingArtifact = _minimalManifestMap()..remove('artifact');
      reject(missingArtifact);

      final httpUrl = _minimalManifestMap();
      nested(httpUrl, 'artifact')['url'] = 'http://example.test/pkg.whl';
      reject(httpUrl);

      final relativeUrl = _minimalManifestMap();
      nested(relativeUrl, 'artifact')['url'] = 'example.test/pkg.whl';
      reject(relativeUrl);

      final fileNameWithDir = _minimalManifestMap();
      nested(fileNameWithDir, 'artifact')['fileName'] = 'dir/pkg.whl';
      reject(fileNameWithDir);

      final zeroArtifactSize = _minimalManifestMap();
      nested(zeroArtifactSize, 'artifact')['sizeBytes'] = 0;
      reject(zeroArtifactSize);

      final zeroEntrySize = _minimalManifestMap();
      nested(zeroEntrySize, 'entry')['sizeBytes'] = 0;
      reject(zeroEntrySize);

      final traversal = _minimalManifestMap();
      nested(traversal, 'entry')['path'] = '../runtime.exe';
      reject(traversal);

      final nestedTraversal = _minimalManifestMap();
      nested(nestedTraversal, 'entry')['path'] = 'pkg/../../runtime.exe';
      reject(nestedTraversal);

      final absolutePath = _minimalManifestMap();
      nested(absolutePath, 'entry')['path'] = '/pkg/runtime.exe';
      reject(absolutePath);

      final drivePath = _minimalManifestMap();
      nested(drivePath, 'entry')['path'] = 'C:/pkg/runtime.exe';
      reject(drivePath);

      final backslashPath = _minimalManifestMap();
      nested(backslashPath, 'entry')['path'] = r'pkg\runtime.exe';
      reject(backslashPath);

      final licenseTraversal = _minimalManifestMap();
      nested(licenseTraversal, 'licenses')['licensePath'] = '../LICENSE';
      reject(licenseTraversal);

      final noticeTraversal = _minimalManifestMap();
      nested(noticeTraversal, 'licenses')['thirdPartyNoticesPath'] =
          r'pkg\NOTICE';
      reject(noticeTraversal);

      final payloadTraversal = _minimalManifestMap()
        ..['payload'] = <Object?>[
          <String, Object?>{'path': '../x', 'sizeBytes': 1, 'sha256': _sha},
        ];
      reject(payloadTraversal);

      final payloadBadSha = _minimalManifestMap()
        ..['payload'] = <Object?>[
          <String, Object?>{'path': 'x', 'sizeBytes': 1, 'sha256': sha63},
        ];
      reject(payloadBadSha);

      final companionBadSha = _minimalManifestMap()
        ..['companions'] = <Object?>[
          <String, Object?>{
            'path': 'rg.exe',
            'sizeBytes': 1,
            'sha256': shaUpper,
          },
        ];
      reject(companionBadSha);

      final companionBackslash = _minimalManifestMap()
        ..['companions'] = <Object?>[
          <String, Object?>{
            'path': r'a\rg.exe',
            'sizeBytes': 1,
            'sha256': _sha,
          },
        ];
      reject(companionBackslash);

      reject(_minimalManifestMap()..['schemaVersion'] = 2);
      reject(_minimalManifestMap()..['schemaVersion'] = '1');
      reject(_minimalManifestMap()..['distributionVersion'] = '');
      reject(_minimalManifestMap()..['runtimeVersion'] = '');
      reject(_minimalManifestMap()..['platform'] = '');
      reject(_minimalManifestMap()..['arch'] = '');
      reject(_minimalManifestMap()..['companions'] = 'x');
      reject(_minimalManifestMap()..['payload'] = <Object?>['x']);
      reject(_minimalManifestMap()..['licenses'] = <Object?>[]);
      reject(_minimalManifestMap()..['source'] = <Object?>[]);
      reject(
        _minimalManifestMap()
          ..['unpacked'] = <String, Object?>{'totalBytes': 'x'},
      );
      final badUploadedAt = _minimalManifestMap();
      nested(badUploadedAt, 'source')['uploadedAt'] = 'nope';
      reject(badUploadedAt);

      expect(
        () => AgentRuntimeManifest.parse('not-json'),
        _throwsErrorCode(AgentHostErrorCode.invalidConfig),
      );
      expect(
        () => AgentRuntimeManifest.parse('[]'),
        _throwsErrorCode(AgentHostErrorCode.invalidConfig),
      );
      expect(
        () => AgentRuntimeManifest.parse('null'),
        _throwsErrorCode(AgentHostErrorCode.invalidConfig),
      );
      expect(
        () => AgentRuntimeManifest.parse('"text"'),
        _throwsErrorCode(AgentHostErrorCode.invalidConfig),
      );
    });

    test('extra 不覆盖已知键且往返保留', () {
      final map = _minimalManifestMap()
        ..['devFallback'] = <String, Object?>{'package': 'dsh'}
        ..['extra'] = <String, Object?>{'platform': 'evil', 'custom': 1};
      final manifest = AgentRuntimeManifest.fromJson(map);
      expect(manifest.platform, 'win');
      expect(manifest.extra.containsKey('platform'), isFalse);
      expect(manifest.extra['custom'], 1);
      expect(manifest.extra['devFallback'], <String, Object?>{
        'package': 'dsh',
      });
      final json = manifest.toJson();
      expect(json['platform'], 'win');
      expect(json['custom'], 1);
      expect(json['devFallback'], <String, Object?>{'package': 'dsh'});
      expect(json.containsKey('extra'), isFalse);
      expect(AgentRuntimeManifest.fromJson(json), manifest);

      final base = AgentRuntimeManifest.fromJson(_minimalManifestMap());
      final overridden = AgentRuntimeManifest(
        schemaVersion: base.schemaVersion,
        distributionVersion: base.distributionVersion,
        runtimeVersion: base.runtimeVersion,
        platform: base.platform,
        arch: base.arch,
        artifact: base.artifact,
        entry: base.entry,
        companions: base.companions,
        payload: base.payload,
        unpackedTotalBytes: base.unpackedTotalBytes,
        unpackedFileCount: base.unpackedFileCount,
        licenses: base.licenses,
        source: base.source,
        extra: const <String, Object?>{'platform': 'evil', 'devFallback': 'x'},
      );
      expect(overridden.validate, returnsNormally);
      expect(overridden.toJson()['platform'], 'win');
      expect(overridden.toJson()['devFallback'], 'x');
      expect(overridden.toJson().containsKey('extra'), isFalse);
    });

    test('安装进度与枚举', () {
      const progress = AgentRuntimeInstallProgress(
        phase: AgentRuntimeInstallPhase.downloading,
        receivedBytes: 50,
        totalBytes: 100,
      );
      expect(progress.fraction, 0.5);
      const missingBytes = AgentRuntimeInstallProgress(
        phase: AgentRuntimeInstallPhase.extracting,
      );
      expect(missingBytes.fraction, isNull);
      const zeroTotal = AgentRuntimeInstallProgress(
        phase: AgentRuntimeInstallPhase.downloading,
        receivedBytes: 10,
        totalBytes: 0,
      );
      expect(zeroTotal.fraction, isNull);
      const noTotal = AgentRuntimeInstallProgress(
        phase: AgentRuntimeInstallPhase.downloading,
        receivedBytes: 10,
      );
      expect(noTotal.fraction, isNull);
      expect(
        AgentRuntimeInstallPhase.values.map((phase) => phase.name),
        containsAllInOrder(<String>[
          'downloading',
          'verifyingArtifact',
          'extracting',
          'verifyingPayload',
          'completed',
        ]),
      );
    });

    test('ResolvedRuntime 相等性', () {
      expect(_runtime(), _runtime());
      expect(_runtime().hashCode, _runtime().hashCode);
      expect(
        _runtime(),
        isNot(
          equals(
            ResolvedRuntime(
              source: AgentRuntimeSource.env,
              platform: 'win',
              arch: 'x64',
              executablePath: r'C:\data\runtimes\win-x64\0.3.0-rc.2\dsh.exe',
              version: '0.3.0-rc.2',
              distributionVersion: '0.3.0rc2',
              verification: AgentRuntimeVerification.verified,
            ),
          ),
        ),
      );
    });
  });

  group('(o) 固定接口可编译实现', () {
    test('AgentHost / 存储 / 定位器 / 安装器接口', () async {
      final host = _FakeAgentHost();
      expect(host, isA<AgentHost>());
      expect(host.state, AgentHostState.stopped);
      expect(host.capabilities, AgentCapabilities.none);
      expect(await host.listSessions(), isEmpty);
      await host.close();
      expect(
        AgentHostState.values.map((state) => state.name),
        containsAllInOrder(<String>[
          'stopped',
          'starting',
          'ready',
          'restarting',
          'closing',
          'closed',
        ]),
      );

      final sessionStore = _FakeSessionStore();
      expect(sessionStore, isA<AgentSessionStore>());
      expect(await sessionStore.listSessions(), isEmpty);
      expect(await sessionStore.findSession('session-a'), isNull);
      expect(await sessionStore.readEvents('session-a'), isEmpty);
      expect(
        await sessionStore.readEvents('session-a', afterSeq: 2, limit: 10),
        isEmpty,
      );
      expect(
        await sessionStore.appendHostEvent(
          SessionTurnStarted(at: _at, sessionId: 'session-a', turn: 1),
        ),
        isEmpty,
      );
      final created = await sessionStore.createSession(_summary());
      expect(created.id, 'session-a');
      final updated = await sessionStore.updateSession(
        'session-a',
        (current) => current.copyWith(title: 'next'),
      );
      expect(updated.title, 'next');
      await sessionStore.close();

      final credentials = _FakeCredentialsStore();
      expect(credentials, isA<ModelCredentialsStore>());
      expect(await credentials.read('DEEPSEEK_API_KEY'), isNull);
      await credentials.write('DEEPSEEK_API_KEY', 'sk-x', now: _at);
      await credentials.delete('DEEPSEEK_API_KEY');
      await credentials.close();

      final configStore = _FakeConfigStore();
      expect(configStore, isA<AgentHostConfigStore>());
      final config = await configStore.read();
      expect(AgentHostConfig.schemaVersion, 2);
      expect(config.model, const AgentModelConfig());
      await configStore.write(config);
      await configStore.close();

      final locator = _FakeLocator();
      expect(locator, isA<AgentRuntimeLocator>());
      expect(await locator.locate(), isNull);

      final installer = _FakeInstaller();
      expect(installer, isA<AgentRuntimeInstaller>());
      final manifest = AgentRuntimeManifest.parse(
        jsonEncode(_minimalManifestMap()),
      );
      expect(await installer.findInstalled(manifest), isNull);
      await installer.install(manifest, onProgress: (progress) {});
    });
  });
}
