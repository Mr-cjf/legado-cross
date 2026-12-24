// Android 内嵌 dsh 官方 npm 运行时验收（opt-in，默认 skip）
//
// 只有显式设置 `LEGADO_ANDROID_NPM_ACCEPTANCE=1` 时才运行（在 apps/reader 下）：
//   LEGADO_ANDROID_NPM_ACCEPTANCE=1 \
//   flutter test --no-pub test/integration/android_npm_acceptance_test.dart
// 测试本身只在系统临时目录写入，不触碰主工程文件。
//
// 可选缓存：`LEGADO_ANDROID_NPM_ACCEPTANCE_CACHE=<系统临时目录内的归档缓存目录>`
//   （只接受系统临时目录内的路径；缓存只保存官方 tgz 原始字节，完整性始终由
//   生产代码按锁文件/catalog 中的真实 sha512 SRI 校验，缓存命中也不会绕过校验）
//
// 本测试只走生产 Dart 代码（不注入假实现）：
// - AndroidNpmDshPackages：首次安装、离线指纹、入口/版本核对、官方 npm registry
//   元数据检查与 tarball 下载
// - AndroidEmbeddedRuntimeBackend：首装、重开、check、stage、activate、previous、
//   重开验证、rollback
// 不启动 JS / Node / 设备，不连接真实模型，不使用用户密钥，不读写 ~/.dsh 或任何
// 用户目录；所有状态都在系统临时目录下独占的短名 run 目录内（避开 Windows 长路径）。
// 默认离线测试不经过本文件：未设置开关时整个用例 skip，不创建目录、不发起网络。
//
// 报告写入 `<run>/report.json`：失败节点、各节点状态、按连续重复合并并截断的进度
// 事件（消息与错误已脱敏，路径替换为 `<run>`/`<temp>`/`<home>`/`<cwd>`/`<path>`）。

@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/agent_host/agent_host_layout.dart';
import 'package:legado_cross/services/agent_host/agent_runtime.dart';
import 'package:legado_cross/services/agent_host/android_dsh_catalog.dart';
import 'package:legado_cross/services/agent_host/android_dsh_lock.dart';
import 'package:legado_cross/services/agent_host/android_dsh_state.dart';
import 'package:legado_cross/services/agent_host/android_dsh_upgrade.dart';
import 'package:legado_cross/services/agent_host/android_embedded_runtime_backend.dart';
import 'package:legado_cross/services/agent_host/android_npm_archive.dart';
import 'package:legado_cross/services/agent_host/android_npm_dsh_packages.dart';
import 'package:legado_cross/services/agent_host/runtime_release_catalog.dart';

const String _acceptanceFlag = 'LEGADO_ANDROID_NPM_ACCEPTANCE';
const String _cacheFlag = 'LEGADO_ANDROID_NPM_ACCEPTANCE_CACHE';

final bool _enabled = Platform.environment[_acceptanceFlag] == '1';
final _RecordingHttpOverrides _overrides = _RecordingHttpOverrides();

final RegExp _drivePathPattern = RegExp(
  r'(?<![A-Za-z0-9])[A-Za-z]:[\\/][^\s,;:()\[\]]*',
);
final RegExp _posixPathPattern = RegExp(
  r'(?<![A-Za-z0-9:/])/(?:home|Users|tmp|var|root|opt|private)/[^\s,;:()\[\]]*',
);
final RegExp _controlCharPattern = RegExp(r'[\x00-\x1F\x7F]+');

void main() {
  test(
    'Android 内嵌 dsh 官方 npm 运行时：首装/重开/检查/升级/回退手动验收',
    skip: _enabled
        ? false
        : '需设置 $_acceptanceFlag=1（显式联网访问官方 npm registry；默认不运行）',
    // 慢速链路下每个版本（基线首装 + latest 下载/安装 + 回退）可能十几分钟，
    // 90 分钟上限覆盖两个版本各十几分钟加校验/切换开销。
    timeout: const Timeout(Duration(minutes: 90)),
    () async {
      await HttpOverrides.runWithHttpOverrides<Future<void>>(
        _runAcceptance,
        _overrides,
      );
    },
  );
}

Future<void> _runAcceptance() async {
  final runDirectory = await Directory.systemTemp.createTemp('lnpm_');
  final acceptance = _AndroidNpmAcceptance(
    runDirectory: runDirectory,
    env: Platform.environment,
    httpOverrides: _overrides,
  );
  await acceptance.run();
}

final class _AndroidNpmAcceptance {
  _AndroidNpmAcceptance({
    required this.runDirectory,
    required this.env,
    required this.httpOverrides,
  }) {
    _replacements = _buildReplacements(runDirectory, env);
    _recorder = _ProgressRecorder(_redact);
  }

  final Directory runDirectory;
  final Map<String, String> env;
  final _RecordingHttpOverrides httpOverrides;

  final Map<String, Object?> report = <String, Object?>{};
  final List<Map<String, Object?>> _nodes = <Map<String, Object?>>[];
  final List<String> notes = <String>[];
  late final List<MapEntry<String, String>> _replacements;
  late final _ProgressRecorder _recorder;
  late final AgentHostLayout _layout;
  late final AndroidDshLock _lock;
  late final RuntimeRelease _baseline;
  late final String _entry;
  String? _failedNode;
  String _reportPath = '';
  String _cacheMode = 'run';

  Future<void> run() async {
    report['acceptance'] = 'android-npm';
    report['flag'] = _acceptanceFlag;
    report['startedAtUtc'] = DateTime.now().toUtc().toIso8601String();
    report['run'] = '<run>';
    report['notes'] = notes;
    notes.add('只验证生产 Dart 安装/离线指纹/入口版本/状态切换与官方 npm registry 元数据与下载');
    notes.add('不启动 JS/Node/设备，不连接模型，不读取 ~/.dsh、用户密钥或用户目录');
    notes.add('进度事件按连续相同事件合并（repeat 计数）并截断上限，消息与错误已脱敏');
    notes.add('失败节点记录 progress 与 lastProgress（阶段/最近消息含包名），可定位失败包与阶段');
    notes.add('可升级版本由生产 catalog 查询官方 registry 的 latest 得出，不硬编码版本号');
    try {
      await _execute();
      report['result'] = _nodes.any((node) => node['status'] == 'skipped')
          ? 'passed-with-skipped'
          : 'passed';
    } catch (error) {
      report['result'] = 'failed';
      report['failedNode'] = _failedNode;
      if (_nodes.isNotEmpty && _nodes.last['name'] == _failedNode) {
        _nodes.last['errorType'] = error.runtimeType.toString();
        _nodes.last['error'] = _redact('$error');
      }
      try {
        await _writeReport();
      } catch (_) {
        // 报告脱敏自检失败不覆盖原始验收失败。
      }
      final lastProgress = _nodes.isNotEmpty &&
              _nodes.last['name'] == _failedNode
          ? _nodes.last['lastProgress']
          : null;
      final hint = lastProgress is Map<String, Object?>
          ? '阶段=${lastProgress['phase']}'
                '${lastProgress['message'] == null ? '' : '；最近进度=${lastProgress['message']}'}'
          : '';
      // ignore: avoid_print
      print(
        'Android npm 验收失败节点：$_failedNode'
        '${hint.isEmpty ? '' : '（$hint）'}；报告：$_reportPath',
      );
      rethrow;
    }
    await _writeReport();
    // ignore: avoid_print
    print(
      'Android npm 验收 ${report['result']}：'
      '${_nodes.map((node) => '${node['name']}=${node['status']}').join(', ')}；'
      '报告：$_reportPath',
    );
  }

  Future<void> _execute() async {
    _layout = AgentHostLayout(runDirectory.path);
    final cache = await _resolveCache();
    _cacheMode = cache.mode;
    httpOverrides.cacheDirectory = cache.directory;
    report['cache'] = <String, Object?>{'mode': cache.mode};

    await _node('lock', (record) async {
      final assetFile = File(
        '${Directory.current.path}${Platform.pathSeparator}'
        '${AndroidDshLock.assetPath.replaceAll('/', Platform.pathSeparator)}',
      );
      if (!await assetFile.exists()) {
        throw StateError('缺少生产锁文件 ${AndroidDshLock.assetPath}');
      }
      final text = await assetFile.readAsString();
      final trimmed = text.trim();
      if (trimmed.isEmpty || trimmed == '{}') {
        throw StateError(
          '生产锁文件 ${AndroidDshLock.assetPath} 仍为占位内容，无法进行验收',
        );
      }
      _lock = AndroidDshLock.parse(text);
      _baseline = _lock.baseline;
      _entry = _lock.entry;
      if (!_baseline.isAndroidNpm) {
        throw StateError('锁文件基线不是 android/js npm 运行时');
      }
      final integrity = _baseline.npmIntegrity ?? '';
      if (!integrity.startsWith('sha512-')) {
        throw StateError('锁文件基线缺少真实 sha512 SRI');
      }
      record['baselineVersion'] = _baseline.runtimeVersion;
      record['lockHash'] = _lock.lockHash;
      record['entry'] = _entry;
      record['packageCount'] = _lock.packages.length;
    });

    var backend = _newBackend();

    late ResolvedRuntime firstRuntime;
    await _node('firstInstall', (record) async {
      final before = httpOverrides.created;
      firstRuntime = await backend.ensureInstalled(
        onProgress: _recorder.callback('firstInstall'),
      );
      expect(
        httpOverrides.created - before,
        greaterThan(0),
        reason: '首次安装必须经官方 registry 下载',
      );
      _checkRuntime(firstRuntime, version: _baseline.runtimeVersion);
      final state = await _readState();
      expect(state.current, _baseline);
      expect(state.previous, isNull);
      _expectNoStagingLeftovers('firstInstall');
      _recordProgress(
        record,
        'firstInstall',
        requiredPhases: <String>[
          'downloading',
          'verifyingPayload',
          'completed',
        ],
      );
      record['version'] = firstRuntime.version;
      record['executable'] = _relativeToRun(firstRuntime.executablePath);
      record['state'] = _stateJson(state);
    });

    await _node('reopen', (record) async {
      final before = httpOverrides.created;
      backend = _newBackend();
      final runtime = await backend.ensureInstalled();
      expect(
        httpOverrides.created - before,
        0,
        reason: '重开后 ensureInstalled 必须完全离线',
      );
      expect(runtime, firstRuntime);
      final state = await _readState();
      expect(state.current, _baseline);
      expect(state.previous, isNull);
      record['version'] = runtime.version;
      record['state'] = _stateJson(state);
    });

    await _node('offlineFingerprint', (record) async {
      final before = httpOverrides.created;
      final fresh = _newPackages();
      final found = await fresh.findInstalled(_baseline);
      expect(found, firstRuntime, reason: '离线指纹应还原出与首次安装一致的运行时');
      final absent = await fresh.findInstalled(
        RuntimeRelease.androidNpm(
          version: '0.0.0',
          integrity: _baseline.npmIntegrity!,
        ),
      );
      expect(absent, isNull, reason: '未安装版本不得被离线指纹命中');
      expect(
        httpOverrides.created - before,
        0,
        reason: '离线指纹校验不得创建 HttpClient',
      );
      record['fingerprint'] = 'match';
      record['absentVersion'] = '0.0.0';
    });

    await _node('entryAndVersion', (record) async {
      final before = httpOverrides.created;
      final versionDir = _layout.runtimeDirectory(
        'android',
        'js',
        _baseline.runtimeVersion,
      );
      final sep = Platform.pathSeparator;
      final packageFile = File(
        '$versionDir$sep'
        'payload${sep}node_modules$sep'
        '@deepseek-ai${sep}dsh${sep}package.json',
      );
      expect(await packageFile.exists(), isTrue, reason: '主包 package.json 不存在');
      final decoded = jsonDecode(await packageFile.readAsString());
      expect(decoded, isA<Map<String, dynamic>>());
      final package = decoded as Map<String, dynamic>;
      expect(
        package['version'],
        _baseline.runtimeVersion,
        reason: '主包 package.json 版本应与基线一致',
      );
      final bin = package['bin'];
      final binEntries = <String>[
        if (bin is String) bin,
        if (bin is Map) ...bin.values.whereType<String>(),
      ].map(_normalizeRelative).toList();
      expect(
        binEntries,
        contains(_normalizeRelative(_entry)),
        reason: '主包 package.json bin 应指向锁文件入口',
      );
      final metadataFile = File('$versionDir${sep}metadata.json');
      expect(await metadataFile.exists(), isTrue, reason: '版本目录缺少 metadata.json');
      final metadata =
          (jsonDecode(await metadataFile.readAsString()) as Map)
              .cast<String, dynamic>();
      expect(metadata['schemaVersion'], 1);
      expect(metadata['lockHash'], _lock.lockHash);
      final release = metadata['release'];
      expect(release, isA<Map>());
      expect((release as Map)['runtimeVersion'], _baseline.runtimeVersion);
      expect(
        metadata['payloadTreeHash'],
        matches(RegExp(r'^[0-9a-f]{64}$')),
      );
      expect(
        httpOverrides.created - before,
        0,
        reason: '入口/版本核对不得联网',
      );
      record['packageJsonVersion'] = package['version'];
      record['binEntries'] = binEntries;
      record['payloadTreeHash'] = metadata['payloadTreeHash'];
    });

    RuntimeRelease? candidate;
    await _node('check', (record) async {
      final before = httpOverrides.created;
      final update = await backend.check(firstRuntime);
      expect(
        httpOverrides.created - before,
        greaterThan(0),
        reason: 'check 应访问官方 npm registry 元数据',
      );
      if (update == null) {
        record['updateAvailable'] = false;
        return;
      }
      expect(update.isAndroidNpm, isTrue);
      expect(
        compareRuntimeVersions(update.runtimeVersion, _baseline.runtimeVersion),
        greaterThan(0),
        reason: 'check 只应返回严格更高的版本',
      );
      expect(
        update.uri.toString(),
        'https://registry.npmjs.org/@deepseek-ai/dsh/-/dsh-'
        '${update.runtimeVersion}.tgz',
        reason: '候选版本必须指向官方 npm tarball',
      );
      expect(update.npmIntegrity ?? '', startsWith('sha512-'));
      candidate = update;
      record['updateAvailable'] = true;
      record['candidateVersion'] = update.runtimeVersion;
      record['unpackedBytes'] = update.unpackedBytes;
    });

    if (candidate == null) {
      const reason = '官方 registry 无高于锁文件基线的兼容版本（check 返回 null），跳过升级/回退节点';
      notes.add(reason);
      for (final name in <String>[
        'stage',
        'activate',
        'previous',
        'reopenVerify',
        'rollback',
        'reopenAfterRollback',
      ]) {
        _skip(name, reason);
      }
      return;
    }

    late ResolvedRuntime staged;
    await _node('stage', (record) async {
      final release = candidate!;
      final before = httpOverrides.created;
      final stateBefore = await _readState();
      staged = await backend.stage(
        release,
        onProgress: _recorder.callback('stage'),
      );
      expect(
        httpOverrides.created - before,
        greaterThan(0),
        reason: 'stage 应下载官方依赖/主包归档',
      );
      _checkRuntime(staged, version: release.runtimeVersion);
      final stateAfter = await _readState();
      expect(stateAfter, stateBefore, reason: 'stage 不应改变 active 状态');
      expect(stateAfter.current, _baseline);
      expect(stateAfter.previous, isNull);
      _expectNoStagingLeftovers('stage');
      _recordProgress(
        record,
        'stage',
        requiredPhases: <String>[
          'verifyingArtifact',
          'downloading',
          'verifyingPayload',
          'completed',
        ],
      );
      record['version'] = staged.version;
      record['executable'] = _relativeToRun(staged.executablePath);
      record['state'] = _stateJson(stateAfter);
    });

    await _node('activate', (record) async {
      final release = candidate!;
      final before = httpOverrides.created;
      await backend.activate(staged);
      expect(
        httpOverrides.created - before,
        0,
        reason: 'activate 只应做离线校验与状态写入',
      );
      final state = await _readState();
      expect(state.current, release);
      expect(state.previous, _baseline);
      record['currentVersion'] = state.current?.runtimeVersion;
      record['previousVersion'] = state.previous?.runtimeVersion;
    });

    await _node('previous', (record) async {
      final release = candidate!;
      final before = httpOverrides.created;
      final prior = await backend.previous();
      expect(
        httpOverrides.created - before,
        0,
        reason: 'previous 只应离线探测上一版本',
      );
      expect(prior, isNotNull, reason: 'activate 后应存在上一版本');
      _checkRuntime(prior!, version: _baseline.runtimeVersion);
      final state = await _readState();
      expect(state.current, release);
      expect(state.previous, _baseline);
      record['previousVersion'] = prior.version;
      record['executable'] = _relativeToRun(prior.executablePath);
    });

    await _node('reopenVerify', (record) async {
      final release = candidate!;
      final before = httpOverrides.created;
      backend = _newBackend();
      final runtime = await backend.ensureInstalled();
      expect(
        httpOverrides.created - before,
        0,
        reason: '重开后 ensureInstalled 必须完全离线',
      );
      _checkRuntime(runtime, version: release.runtimeVersion);
      final state = await _readState();
      expect(state.current, release);
      expect(state.previous, _baseline);
      record['version'] = runtime.version;
      record['executable'] = _relativeToRun(runtime.executablePath);
    });

    await _node('rollback', (record) async {
      final before = httpOverrides.created;
      final rolled = await backend.rollback();
      expect(
        httpOverrides.created - before,
        0,
        reason: 'rollback 只应离线探测并写状态',
      );
      expect(rolled, isNotNull, reason: '存在 previous 时 rollback 应返回回退后的运行时');
      _checkRuntime(rolled!, version: _baseline.runtimeVersion);
      final state = await _readState();
      expect(state.current, _baseline);
      expect(state.previous, isNull, reason: 'rollback 后 previous 应清空');
      record['version'] = rolled.version;
      record['executable'] = _relativeToRun(rolled.executablePath);
      record['state'] = _stateJson(state);
    });

    await _node('reopenAfterRollback', (record) async {
      final before = httpOverrides.created;
      backend = _newBackend();
      final runtime = await backend.ensureInstalled();
      expect(
        httpOverrides.created - before,
        0,
        reason: '重开后 ensureInstalled 必须完全离线',
      );
      expect(runtime, firstRuntime, reason: '回退并重开后应回到基线运行时');
      final state = await _readState();
      expect(state.current, _baseline);
      expect(state.previous, isNull);
      expect(await backend.previous(), isNull, reason: '回退后 previous 应为空');
      expect(await backend.rollback(), isNull, reason: '无 previous 时 rollback 应为空操作');
      expect(
        httpOverrides.created - before,
        0,
        reason: 'previous/rollback 空操作不得联网',
      );
      record['version'] = runtime.version;
      record['executable'] = _relativeToRun(runtime.executablePath);
      record['state'] = _stateJson(state);
    });
  }

  // ---- 生产对象构造（只注入从磁盘读出的锁文件与真实系统路径） ----

  // 慢速链路上单个版本可能耗时十几分钟；只放宽生产类的总超时参数（仍走官方
  // registry、真实 SRI、真实安装逻辑，不注入任何假实现），默认值分别为 3/5 分钟。
  static const Duration _slowTotalTimeout = Duration(minutes: 15);
  static const Duration _slowRequestTimeout = Duration(minutes: 2);

  AndroidNpmDshPackages _newPackages() => AndroidNpmDshPackages(
    layout: _layout,
    lockLoader: () async => _DiskLockView(_lock),
    catalog: AndroidDshCatalog(timeout: _slowRequestTimeout),
    upgrade: AndroidDshUpgrade(
      requestTimeout: _slowRequestTimeout,
      totalTimeout: _slowTotalTimeout,
    ),
    archive: AndroidNpmArchive(totalTimeout: _slowTotalTimeout),
  );

  AndroidEmbeddedRuntimeBackend _newBackend() => AndroidEmbeddedRuntimeBackend(
    layout: _layout,
    packages: _newPackages(),
  );

  Future<AndroidDshState> _readState() =>
      AndroidDshStateStore(layout: _layout).read();

  // ---- 断言与记录 ----

  void _checkRuntime(ResolvedRuntime runtime, {required String version}) {
    expect(runtime.platform, 'android');
    expect(runtime.arch, 'js');
    expect(runtime.version, version);
    expect(runtime.distributionVersion, version);
    expect(runtime.source, AgentRuntimeSource.downloaded);
    expect(runtime.verification, AgentRuntimeVerification.verified);
    final relative = _relativeToRun(runtime.executablePath);
    expect(
      relative,
      'runtimes/android-js/$version/payload/node_modules/@deepseek-ai/dsh/'
      '$_entry',
      reason: '运行时入口应位于版本目录 payload 内并指向锁文件入口',
    );
    expect(
      File(runtime.executablePath).existsSync(),
      isTrue,
      reason: '入口文件不存在',
    );
  }

  void _expectNoStagingLeftovers(String stage) {
    final parent = Directory(
      _layout.runtimeDirectory('android', 'js', _baseline.runtimeVersion),
    ).parent;
    if (!parent.existsSync()) return;
    final leftovers = parent
        .listSync(followLinks: false)
        .map((entity) {
          final segments = entity.uri.pathSegments
              .where((segment) => segment.isNotEmpty)
              .toList();
          return segments.isEmpty ? '' : segments.last;
        })
        .where((name) => name.startsWith('.dsh-install-'))
        .toList();
    expect(leftovers, isEmpty, reason: '$stage 后仍有未清理的 staging 目录');
  }

  void _recordProgress(
    Map<String, Object?> record,
    String node, {
    required List<String> requiredPhases,
  }) {
    final bucket = _recorder.bucket(node);
    expect(bucket, isNotNull, reason: '$node 未收到任何安装进度回调');
    for (final phase in requiredPhases) {
      expect(
        bucket!.phases,
        contains(phase),
        reason: '$node 缺少进度阶段 $phase',
      );
    }
    expect(
      bucket!.downloadMonotonic,
      isTrue,
      reason: '$node 下载进度字节数必须单调不减',
    );
    record['progress'] = bucket.toJson();
  }

  Future<void> _node(
    String name,
    Future<void> Function(Map<String, Object?> record) body,
  ) async {
    final record = <String, Object?>{'name': name, 'status': 'running'};
    _nodes.add(record);
    final httpBefore = httpOverrides.created;
    final stopwatch = Stopwatch()..start();
    try {
      await body(record);
      record['status'] = 'passed';
    } catch (error) {
      record['status'] = 'failed';
      _failedNode = name;
      // 失败时也保留截至失败点已收到的进度（含最后一条消息），用于定位失败阶段/包名。
      final bucket = _recorder.bucket(name);
      if (bucket != null) {
        final progress = bucket.toJson();
        record['progress'] = progress;
        final events = progress['events'] as List<Map<String, Object?>>;
        if (events.isNotEmpty) record['lastProgress'] = events.last;
      }
      rethrow;
    } finally {
      stopwatch.stop();
      record['httpClientCreations'] = httpOverrides.created - httpBefore;
      record['elapsedMs'] = stopwatch.elapsedMilliseconds;
    }
  }

  void _skip(String name, String reason) {
    _nodes.add(<String, Object?>{
      'name': name,
      'status': 'skipped',
      'reason': reason,
    });
  }

  // ---- 缓存与报告 ----

  Future<_CacheLocation> _resolveCache() async {
    final configured = (env[_cacheFlag] ?? '').trim();
    if (configured.isEmpty) {
      final directory = Directory(
        '${runDirectory.path}${Platform.pathSeparator}cache',
      );
      await directory.create(recursive: true);
      return _CacheLocation(directory, 'run');
    }
    final tempUri = Directory.systemTemp.absolute.uri.normalizePath();
    final configuredDir = Directory(configured).absolute;
    final configuredUri = configuredDir.uri.normalizePath();
    final insideTemp =
        configuredUri.path != tempUri.path &&
        configuredUri.path.startsWith(tempUri.path);
    if (!insideTemp) {
      throw StateError(
        '$_cacheFlag 必须位于系统临时目录内（拒绝读写用户目录或其他路径）',
      );
    }
    await configuredDir.create(recursive: true);
    return _CacheLocation(configuredDir, 'external-temp');
  }

  Future<void> _writeReport() async {
    report['finishedAtUtc'] = DateTime.now().toUtc().toIso8601String();
    report['nodes'] = _nodes;
    report['progress'] = _recorder.toJson();
    report['cache'] = <String, Object?>{
      'mode': _cacheMode,
      'events': httpOverrides.cacheEvents,
    };
    final encoded = const JsonEncoder.withIndent('  ').convert(report);
    for (final entry in _replacements) {
      final key = entry.key;
      if (key.length < 4) continue;
      for (final variant in <String>{key, key.replaceAll('\\', '/')}) {
        if (encoded.contains(variant)) {
          throw StateError('验收报告脱敏自检失败：包含未脱敏路径片段（未写入 report.json）');
        }
      }
    }
    final file = File(
      '${runDirectory.path}${Platform.pathSeparator}report.json',
    );
    await file.writeAsString('$encoded\n', flush: true);
    _reportPath = file.path;
  }

  // ---- 路径与脱敏 ----

  String _relativeToRun(String path) {
    final run = runDirectory.path.replaceAll('\\', '/');
    final normalized = path.replaceAll('\\', '/');
    if (normalized.startsWith('$run/')) {
      return normalized.substring(run.length + 1);
    }
    return '<path>';
  }

  String _redact(String input) {
    var out = input;
    for (final entry in _replacements) {
      final key = entry.key;
      if (key.length < 4) continue;
      out = out.replaceAll(key, entry.value);
      final slashed = key.replaceAll('\\', '/');
      if (slashed != key) out = out.replaceAll(slashed, entry.value);
      final backslashed = key.replaceAll('/', '\\');
      if (backslashed != key) out = out.replaceAll(backslashed, entry.value);
    }
    out = out.replaceAll(_drivePathPattern, '<path>');
    out = out.replaceAll(_posixPathPattern, '<path>');
    out = out.replaceAll(_controlCharPattern, ' ');
    if (out.length > 800) out = '${out.substring(0, 800)}…';
    return out;
  }
}

List<MapEntry<String, String>> _buildReplacements(
  Directory runDirectory,
  Map<String, String> env,
) {
  final entries = <MapEntry<String, String>>[
    MapEntry(runDirectory.path, '<run>'),
    MapEntry(Directory.systemTemp.path, '<temp>'),
    MapEntry(Directory.current.path, '<cwd>'),
    if ((env['USERPROFILE'] ?? '').isNotEmpty)
      MapEntry(env['USERPROFILE']!, '<home>'),
    if ((env['HOME'] ?? '').isNotEmpty) MapEntry(env['HOME']!, '<home>'),
  ];
  entries.sort((a, b) => b.key.length.compareTo(a.key.length));
  return entries;
}

String _normalizeRelative(String value) =>
    value.replaceAll('\\', '/').replaceFirst(RegExp(r'^\./'), '');

Map<String, Object?> _stateJson(AndroidDshState state) => <String, Object?>{
  'current': state.current?.runtimeVersion,
  'previous': state.previous?.runtimeVersion,
};

final class _CacheLocation {
  _CacheLocation(this.directory, this.mode);

  final Directory directory;
  final String mode;
}

/// 从磁盘读取的锁文件视图（生产默认 loader 走 `rootBundle`，plain test 下改为
/// 直接读 `AndroidDshLock.assetPath` 并显式注入，避免依赖 Flutter binding）。
final class _DiskLockView implements AndroidDshLockView {
  _DiskLockView(this._lock);

  final AndroidDshLock _lock;

  @override
  RuntimeRelease get baseline => _lock.baseline;

  @override
  List<dynamic> get packages => _lock.packages;

  @override
  String get lockHash => _lock.lockHash;

  @override
  String get entry => _lock.entry;

  @override
  bool isCompatible(AndroidDshPackage package) => _lock.isCompatible(package);

  @override
  void validatePackageJson(Map<String, dynamic> json, RuntimeRelease release) =>
      _lock.validatePackageJson(json, release);
}

final class _ProgressRecorder {
  _ProgressRecorder(this._redact);

  final String Function(String) _redact;
  final Map<String, _ProgressBucket> _buckets = <String, _ProgressBucket>{};

  void Function(AgentRuntimeInstallProgress) callback(String node) {
    final bucket = _buckets.putIfAbsent(
      node,
      () => _ProgressBucket(_redact),
    );
    return bucket.add;
  }

  _ProgressBucket? bucket(String node) => _buckets[node];

  Map<String, Object?> toJson() => <String, Object?>{
    for (final entry in _buckets.entries) entry.key: entry.value.toJson(),
  };
}

final class _ProgressBucket {
  _ProgressBucket(this._redact);

  static const int _maxRecorded = 80;

  final String Function(String) _redact;
  int rawCount = 0;
  int dropped = 0;
  bool downloadMonotonic = true;
  int? _lastDownloadBytes;
  final List<String> phases = <String>[];
  final List<Map<String, Object?>> events = <Map<String, Object?>>[];

  void add(AgentRuntimeInstallProgress progress) {
    rawCount++;
    final phase = progress.phase.name;
    if (!phases.contains(phase)) phases.add(phase);
    final received = progress.receivedBytes;
    final total = progress.totalBytes;
    final message = progress.message == null
        ? null
        : _redact(progress.message!);
    if (progress.phase == AgentRuntimeInstallPhase.downloading &&
        received != null) {
      final last = _lastDownloadBytes;
      if (last != null && received < last) downloadMonotonic = false;
      _lastDownloadBytes = received;
    }
    // 排重：连续完全相同的事件合并为 repeat 计数（字节级回调通常成百上千条）。
    if (events.isNotEmpty) {
      final last = events.last;
      if (last['phase'] == phase &&
          last['receivedBytes'] == received &&
          last['totalBytes'] == total &&
          last['message'] == message) {
        last['repeat'] = (last['repeat'] as int? ?? 1) + 1;
        return;
      }
    }
    if (events.length >= _maxRecorded) {
      dropped++;
      return;
    }
    events.add(<String, Object?>{
      'phase': phase,
      'receivedBytes': ?received,
      'totalBytes': ?total,
      'message': ?message,
    });
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'rawEvents': rawCount,
    'recordedEvents': events.length,
    'droppedEvents': dropped,
    'phases': phases,
    'downloadMonotonic': downloadMonotonic,
    'events': events,
  };
}

/// 显式注入的 HttpOverrides：flutter_test 默认禁用网络，这里在显式开关下恢复真实
/// 客户端并计数，同时给官方 tarball 下载挂上可选缓存代理。默认离线测试不经过它。
final class _RecordingHttpOverrides extends HttpOverrides {
  int created = 0;
  Directory? cacheDirectory;
  final List<Map<String, Object?>> cacheEvents = <Map<String, Object?>>[];

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    created++;
    final client = super.createHttpClient(context);
    final cache = cacheDirectory;
    if (cache == null) return client;
    return _CacheTeeHttpClient(client, cache, cacheEvents);
  }
}

bool _isOfficialTarball(Uri url) =>
    url.scheme == 'https' &&
    url.host == 'registry.npmjs.org' &&
    url.path.startsWith('/@deepseek-ai/dsh/-/dsh-') &&
    url.path.endsWith('.tgz');

String _cacheFileName(Uri url) {
  final raw = url.pathSegments.isEmpty ? '' : url.pathSegments.last;
  final safe = raw.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
  if (safe.isEmpty) return 'archive.tgz';
  return safe.endsWith('.tgz') ? safe : '$safe.tgz';
}

String _redactUrl(Uri url) => '${url.scheme}://${url.host}${url.path}';

/// 只拦截官方 npm tarball 下载：命中缓存目录时直接从本地归档回放（不发起网络），
/// 未命中时透传真实请求并把 200 响应体边读边写入缓存；元数据等其它请求原样透传。
/// 缓存只保存 tgz 原始字节，完整性始终由生产代码用真实 sha512 SRI 校验。
final class _CacheTeeHttpClient implements HttpClient {
  _CacheTeeHttpClient(this._inner, this._cacheDirectory, this._cacheEvents);

  final HttpClient _inner;
  final Directory _cacheDirectory;
  final List<Map<String, Object?>> _cacheEvents;

  @override
  Duration? get connectionTimeout => _inner.connectionTimeout;

  @override
  set connectionTimeout(Duration? value) => _inner.connectionTimeout = value;

  @override
  bool get autoUncompress => _inner.autoUncompress;

  @override
  set autoUncompress(bool value) => _inner.autoUncompress = value;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    if (!_isOfficialTarball(url)) {
      return _inner.getUrl(url);
    }
    final name = _cacheFileName(url);
    final cached = File(
      '${_cacheDirectory.path}${Platform.pathSeparator}$name',
    );
    if (await cached.exists() && await cached.length() > 0) {
      _cacheEvents.add(<String, Object?>{
        'url': _redactUrl(url),
        'archive': name,
        'source': 'cache',
      });
      return _CachedHttpClientRequest(url, cached);
    }
    _cacheEvents.add(<String, Object?>{
      'url': _redactUrl(url),
      'archive': name,
      'source': 'network',
    });
    final request = await _inner.getUrl(url);
    return _TeeHttpClientRequest(request, cached);
  }

  @override
  void close({bool force = false}) => _inner.close(force: force);

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError(
    '验收缓存代理未实现 HttpClient 成员：${invocation.memberName}',
  );
}

final class _NoopHttpHeaders implements HttpHeaders {
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError(
    '验收缓存代理未实现 HttpHeaders 成员：${invocation.memberName}',
  );
}

final class _CachedHttpClientRequest implements HttpClientRequest {
  _CachedHttpClientRequest(this.uri, this._cachedFile);

  @override
  final Uri uri;

  @override
  bool followRedirects = false;

  @override
  int maxRedirects = 0;

  @override
  bool persistentConnection = true;

  @override
  final HttpHeaders headers = _NoopHttpHeaders();

  final File _cachedFile;

  @override
  Future<HttpClientResponse> close() async {
    if (!await _cachedFile.exists()) {
      throw StateError('缓存归档在读取前消失');
    }
    return _CachedHttpClientResponse(
      _cachedFile,
      await _cachedFile.length(),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError(
    '验收缓存代理未实现 HttpClientRequest 成员：${invocation.memberName}',
  );
}

final class _CachedHttpClientResponse extends Stream<List<int>>
    implements HttpClientResponse {
  _CachedHttpClientResponse(this._file, this.contentLength);

  final File _file;

  @override
  final int contentLength;

  @override
  int get statusCode => HttpStatus.ok;

  @override
  bool get isRedirect => false;

  @override
  List<RedirectInfo> get redirects => const <RedirectInfo>[];

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => _file.openRead().listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError(
    '验收缓存代理未实现 HttpClientResponse 成员：${invocation.memberName}',
  );
}

final class _TeeHttpClientRequest implements HttpClientRequest {
  _TeeHttpClientRequest(this._inner, this._cacheFile);

  final HttpClientRequest _inner;
  final File _cacheFile;

  @override
  Uri get uri => _inner.uri;

  @override
  bool get followRedirects => _inner.followRedirects;

  @override
  set followRedirects(bool value) => _inner.followRedirects = value;

  @override
  int get maxRedirects => _inner.maxRedirects;

  @override
  set maxRedirects(int value) => _inner.maxRedirects = value;

  @override
  bool get persistentConnection => _inner.persistentConnection;

  @override
  set persistentConnection(bool value) =>
      _inner.persistentConnection = value;

  @override
  HttpHeaders get headers => _inner.headers;

  @override
  Future<HttpClientResponse> close() async {
    final response = await _inner.close();
    return _TeeHttpClientResponse(response, _cacheFile);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError(
    '验收缓存代理未实现 HttpClientRequest 成员：${invocation.memberName}',
  );
}

final class _TeeHttpClientResponse extends Stream<List<int>>
    implements HttpClientResponse {
  _TeeHttpClientResponse(this._inner, this._cacheFile);

  final HttpClientResponse _inner;
  final File _cacheFile;

  @override
  int get statusCode => _inner.statusCode;

  @override
  bool get isRedirect => _inner.isRedirect;

  @override
  int get contentLength => _inner.contentLength;

  @override
  List<RedirectInfo> get redirects => _inner.redirects;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => _tee().listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  /// 边把响应体交给生产校验逻辑，边写入缓存；只有 200 且无重定向才落盘。
  /// 先写 `.part` 再重命名，避免中断时留下半个归档被下次复用。
  Stream<List<int>> _tee() async* {
    final cacheable =
        statusCode == HttpStatus.ok && redirects.isEmpty && !isRedirect;
    final part = File('${_cacheFile.path}.part');
    IOSink? sink;
    var committed = false;
    try {
      if (cacheable) {
        sink = part.openWrite();
      }
      await for (final chunk in _inner) {
        sink?.add(chunk);
        yield chunk;
      }
      if (sink != null) {
        await sink.flush();
        await sink.close();
        sink = null;
        if (await _cacheFile.exists()) await _cacheFile.delete();
        await part.rename(_cacheFile.path);
        committed = true;
      }
    } finally {
      if (sink != null) {
        try {
          await sink.close();
        } catch (_) {
          // 中断清理：关闭失败不覆盖原始异常。
        }
      }
      if (!committed && cacheable) {
        try {
          if (await part.exists()) await part.delete();
        } catch (_) {
          // 中断清理：残留 .part 不会被缓存命中。
        }
      }
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError(
    '验收缓存代理未实现 HttpClientResponse 成员：${invocation.memberName}',
  );
}
