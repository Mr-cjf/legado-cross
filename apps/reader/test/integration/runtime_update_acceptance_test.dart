// Windows 独立 runtime 更新验收（opt-in，默认 skip；默认 `flutter test` 不联网）。
//
// 仅当进程环境 `LEGADO_RUNTIME_UPDATE_ACCEPTANCE=1` 时运行（在 apps/reader 下）：
//   LEGADO_RUNTIME_UPDATE_ACCEPTANCE=1 \
//   LEGADO_RUNTIME_UPDATE_WORK=<独占临时目录> \
//   LEGADO_RUNTIME_UPDATE_CACHE=<已验证 wheel 缓存目录> \
//   flutter test test/integration/runtime_update_acceptance_test.dart
// 注意：本测试本身是显式联网验收（PyPI 元数据 + 官方 wheel）；`--no-pub` 只影响 pub，
// 不代表本测试不联网。未设置上述标志时默认 skip，不联网。
// 缓存目录中已存在且 size + SHA-256 对齐官方元数据的 wheel 会直接复用
// （经 `_CachedWheelDownloader` 交给生产安装器校验落位），不再重复下载大包；
// 缓存目录中出现 size/SHA-256 不匹配的既有文件时直接失败，不覆盖、不删除。
// 每次运行通过 `Directory(workRoot).createTemp('run-')` 独占新建 run-* 目录，
// 下载临时 `.part` 与 report.json 只写在该独占目录内；不清理、不触碰其它文件。
//
// 设计要点（可复核）：
// - 只读仓库基线清单（assets/dsh/runtime-manifest.json 与 scripts/dsh/runtime-manifest.json），
//   不改仓库任何文件；
// - 旧版（0.2.2rc2 / runtime 0.2.2-rc.2）只存在于本测试在系统临时目录下构造的
//   夹具清单与夹具布局（`run-*/agent_host`），不伪称 App 已发布更新；
// - PyPI 元数据经生产 `HttpRuntimeReleaseMetadataTransport`（只允许 https://pypi.org）；
//   wheel URL 必须通过 `RuntimeRelease.validate()`（官方 files.pythonhosted.org HTTPS），
//   SHA-256 / 大小对齐官方元数据与本地固定期望；
// - 下载/校验/解包/落位/激活/重新定位/回退全部走生产代码
//   （RuntimeReleaseInstaller / DefaultAgentRuntimeInstaller / RuntimeVersionStore /
//   WindowsRuntimeUpdateBackend）；测试只注入“已校验临时包的缓存下载器”以降低重复下载；
// - 每个 runtime 只用 `--version` 与 `--profile sdk` 的 initialize → shutdown 探测：
//   独立空白环境（不继承父环境）、独立临时 DSH_HOME、关闭遥测、无任何 API Key、
//   不发送 session/query（不触发模型调用），不读取任何用户凭据文件；
// - 证据（JSON 报告）写入本次独占 `run-*/report.json`（不覆盖既有报告），
//   只保留事实与汇总：不写绝对路径/用户目录（路径脱敏为 `<run>/...`），
//   不写原始 stderr/stdout 文本。

@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/agent_host/agent_host.dart';
import 'package:legado_cross/services/agent_host/runtime_installer_impl.dart';
import 'package:legado_cross/services/agent_host/runtime_locator_impl.dart';
import 'package:legado_cross/services/agent_host/runtime_release_catalog.dart';
import 'package:legado_cross/services/agent_host/windows_runtime_update_backend.dart';
import 'package:legado_cross/services/agent_host/zip_extract.dart';

const String _acceptanceFlag = 'LEGADO_RUNTIME_UPDATE_ACCEPTANCE';
const String _cacheFlag = 'LEGADO_RUNTIME_UPDATE_CACHE';
const String _workFlag = 'LEGADO_RUNTIME_UPDATE_WORK';

/// 当前仓库基线（0.3.0rc2），与 `assets/dsh/runtime-manifest.json` 对齐。
const String _newDistribution = '0.3.0rc2';
const String _newRuntime = '0.3.0-rc.2';
const String _newSha256 =
    '869fa6783aaf9034771276c6550729380be4cb2414c80a53f5443f076ee1884c';
const int _newSizeBytes = 91234085;
const String _newUri =
    'https://files.pythonhosted.org/packages/08/8b/14c50463b89eb3da57555e471ed0a1051a85d4bb48da967fe6538f5c1082/'
    'deepseek_harness_runtime_bin-0.3.0rc2-py3-none-win_amd64.whl';

/// 官方相邻的上一版（仅作为测试夹具低版本基线，不写入仓库）。
const String _oldDistribution = '0.2.2rc2';
const String _oldRuntime = '0.2.2-rc.2';
const String _oldSha256 =
    'a791af95a97be205a73354c6819e95b5fe2ff40a57ef8a78d53c188ee33e9aea';
const int _oldSizeBytes = 86959936;
const String _oldUri =
    'https://files.pythonhosted.org/packages/4e/87/cc1080f32f3835637d93d265ff94d2b24a1ec6b96780894a7e7eeb0a0b5a/'
    'deepseek_harness_runtime_bin-0.2.2rc2-py3-none-win_amd64.whl';

const String _wheelSuffix = '-py3-none-win_amd64.whl';
const String _packageName = 'deepseek-harness-runtime-bin';

final bool _enabled = Platform.environment[_acceptanceFlag] == '1';

String _join(String a, String b) => '$a${Platform.pathSeparator}$b';

/// 路径比较归一：统一为正斜杠并消除重复分隔符。
String _normPath(String path) =>
    path.replaceAll('\\', '/').replaceAll(RegExp('/+'), '/');


Future<String> _sha256OfFile(File file) async {
  final digest = await sha256.bind(file.openRead()).first;
  return digest.toString();
}

bool _isOfficialArtifactRedirect(Uri uri) =>
    uri.scheme == 'https' &&
    uri.host == 'files.pythonhosted.org' &&
    uri.port == 443 &&
    uri.userInfo.isEmpty &&
    uri.query.isEmpty &&
    uri.fragment.isEmpty;

/// 生产下载器的“已校验临时包”复用包装：
/// - 仅当目标 URI 的官方 wheel 文件名在缓存目录中存在且大小精确相等时，
///   直接从缓存复制（随后由生产代码按 release 的 size + sha256 校验）；
/// - 否则委托生产 [HttpAgentRuntimeDownloader] 真实下载。
final class _CachedWheelDownloader implements AgentRuntimeDownloader {
  _CachedWheelDownloader({
    required this.cacheDirectory,
    required this.delegate,
    required this.events,
  });

  final String cacheDirectory;
  final AgentRuntimeDownloader delegate;
  final List<Map<String, Object?>> events;

  @override
  Future<void> download(
    Uri uri,
    String destinationFilePath, {
    required int expectedSizeBytes,
    void Function(int received, int totalBytes)? onProgress,
  }) async {
    final name = uri.pathSegments.isEmpty ? '' : uri.pathSegments.last;
    final cached = File(_join(cacheDirectory, name));
    final cacheHit =
        name.isNotEmpty && await cached.exists() && await cached.length() == expectedSizeBytes;
    events.add(<String, Object?>{
      'uri': uri.toString(),
      'cacheHit': cacheHit,
      'expectedSizeBytes': expectedSizeBytes,
    });
    if (!cacheHit) {
      await delegate.download(
        uri,
        destinationFilePath,
        expectedSizeBytes: expectedSizeBytes,
        onProgress: onProgress,
      );
      return;
    }
    onProgress?.call(0, expectedSizeBytes);
    final sink = File(destinationFilePath).openWrite();
    var received = 0;
    try {
      await for (final chunk in cached.openRead()) {
        sink.add(chunk);
        received += chunk.length;
        onProgress?.call(received, expectedSizeBytes);
      }
      await sink.flush();
    } finally {
      await sink.close();
    }
  }
}

/// 在独立 isolate 中从真实 wheel 构造旧版夹具 manifest JSON（只读 wheel 字节）。
///
/// 解包 wheel 到临时目录，按仓库基线 payload 路径做 dist-info 版本替换后逐个
/// 计算 size/sha256；文件集合必须与基线替换后的期望集合完全一致，否则抛错。
Map<String, Object?> _buildFixtureManifest(Map<String, Object?> args) {
  final zipPath = args['zipPath']! as String;
  final extractDir = args['extractDir']! as String;
  final expectedPaths = (args['payloadPaths']! as List).cast<String>();
  final entryPath = args['entryPath']! as String;
  final companionPaths = (args['companionPaths']! as List).cast<String>();
  final ignoredMetadata = ((args['ignoredMetadata'] as List?) ?? const <Object?>[])
      .cast<String>()
      .toSet();
  final artifact = Map<String, Object?>.from(args['artifact']! as Map);
  final extra = Map<String, Object?>.from(args['extra']! as Map);

  final dir = Directory(extractDir);
  if (dir.existsSync()) dir.deleteSync(recursive: true);
  dir.createSync(recursive: true);

  final zipBytes = File(zipPath).readAsBytesSync();
  extractZipBytes(
    zipBytes,
    extractDir,
    include: (name) => !name.endsWith('/'),
    maxTotalUncompressedBytes: 1024 * 1024 * 1024,
  );

  final extracted = <String>[];
  for (final entity in dir.listSync(recursive: true)) {
    if (entity is! File) continue;
    final relative = entity.path
        .substring(dir.path.length + 1)
        .replaceAll(r'\', '/');
    extracted.add(relative);
  }
  extracted.sort();
  final payloadSet = expectedPaths.toSet();
  final missing = payloadSet.where((p) => !extracted.contains(p)).toList();
  final unexpected = extracted
      .where((p) => !payloadSet.contains(p) && !ignoredMetadata.contains(p))
      .toList();
  if (missing.isNotEmpty || unexpected.isNotEmpty) {
    throw StateError(
      'fixture wheel 文件集合与仓库基线结构不一致: missing=$missing unexpected=$unexpected',
    );
  }

  String shaOf(String relative) {
    final bytes = File(_join(extractDir, relative.replaceAll('/', Platform.pathSeparator)))
        .readAsBytesSync();
    return sha256.convert(bytes).toString();
  }

  int sizeOf(String relative) =>
      File(_join(extractDir, relative.replaceAll('/', Platform.pathSeparator)))
          .lengthSync();

  final payload = <Map<String, Object?>>[];
  var total = 0;
  for (final path in expectedPaths) {
    final size = sizeOf(path);
    total += size;
    payload.add(<String, Object?>{
      'path': path,
      'sizeBytes': size,
      'sha256': shaOf(path),
    });
  }
  final companions = <Map<String, Object?>>[
    for (final path in companionPaths)
      <String, Object?>{
        'path': path,
        'sizeBytes': sizeOf(path),
        'sha256': shaOf(path),
      },
  ];
  final json = <String, Object?>{
    'schemaVersion': 1,
    'distributionVersion': args['distributionVersion'],
    'runtimeVersion': args['runtimeVersion'],
    'platform': args['platform'],
    'arch': args['arch'],
    'artifact': artifact,
    'entry': <String, Object?>{
      'path': entryPath,
      'sizeBytes': sizeOf(entryPath),
      'sha256': shaOf(entryPath),
    },
    'companions': companions,
    'payload': payload,
    'unpacked': <String, Object?>{'totalBytes': total, 'fileCount': payload.length},
    'licenses': args['licenses'],
    'source': args['source'],
    if (extra.isNotEmpty) ...extra,
  };
  dir.deleteSync(recursive: true);
  return json;
}

/// 以独立空白环境运行 runtime：`--version` 与 `--profile sdk` 的
/// initialize → shutdown（不发 session/query，不触发任何模型调用）。
Future<Map<String, Object?>> _probeRuntime({
  required String executablePath,
  required String workDirectory,
  required String label,
  required String expectedRuntimeVersion,
}) async {
  final probeDir = _join(workDirectory, 'probe-$label');
  final dshHome = _join(probeDir, 'dsh_home');
  final cwd = _join(probeDir, 'cwd');
  final tempDir = _join(probeDir, 'tmp');
  for (final path in <String>[dshHome, cwd, tempDir]) {
    await Directory(path).create(recursive: true);
  }
  final systemRoot = Platform.environment['SystemRoot'] ?? r'C:\Windows';
  // 空白环境：不继承父进程，仅系统最小键 + 遥测关闭 + 独立 DSH_HOME，无任何凭据。
  final env = <String, String>{
    'SystemRoot': systemRoot,
    'windir': systemRoot,
    'TEMP': tempDir,
    'TMP': tempDir,
    'PATH': '$systemRoot\\System32',
    'DSH_HOME': dshHome,
    'DSH_TELEMETRY_MODE': 'DISABLED',
    'DSH_TELEMETRY_DISABLED': '1',
  };

  final result = <String, Object?>{
    'label': label,
    'executableFile': executablePath.replaceAll('\\', '/').split('/').last,
    'expectedRuntimeVersion': expectedRuntimeVersion,
    'childEnvironmentKeys': env.keys.toList()..sort(),
  };
  // 报告只保留事实/汇总：不写绝对路径，不写原始 stderr/stdout。
  Object? errorCodeOnly(Object? error) => error is Map ? error['code'] : null;

  final versionWatch = Stopwatch()..start();
  final versionRun = await Process.run(
    executablePath,
    <String>['--version'],
    environment: env,
    includeParentEnvironment: false,
    workingDirectory: cwd,
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  ).timeout(const Duration(seconds: 90));
  versionWatch.stop();
  final versionOutput = '${versionRun.stdout}'.trim();
  final versionStderr = '${versionRun.stderr}'.trim();
  result['version'] = <String, Object?>{
    'exitCode': versionRun.exitCode,
    'stdoutContainsExpected': versionOutput.contains(expectedRuntimeVersion),
    'stdoutLine': versionOutput.length <= 80 ? versionOutput : '<longer than 80 chars>',
    'stderrEmpty': versionStderr.isEmpty,
    'stderrLength': versionStderr.length,
    'elapsedMs': versionWatch.elapsedMilliseconds,
  };
  expect(versionRun.exitCode, 0, reason: '[$label] --version 退出码非 0');
  expect(
    versionOutput.contains(expectedRuntimeVersion),
    isTrue,
    reason: '[$label] --version 输出应包含 $expectedRuntimeVersion，实际: $versionOutput',
  );

  final process = await Process.start(
    executablePath,
    <String>['--profile', 'sdk'],
    environment: env,
    includeParentEnvironment: false,
    workingDirectory: cwd,
  );
  final exitFuture = process.exitCode;
  final stderrBuffer = StringBuffer();
  final stdoutTail = <String>[];
  final stderrSubscription = process.stderr
      .transform(utf8.decoder)
      .listen(stderrBuffer.write);
  final responses = StreamController<Map<String, Object?>>.broadcast();
  final stdoutSubscription = process.stdout
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .listen((line) {
    if (stdoutTail.length < 40) {
      stdoutTail.add(line.length > 400 ? '${line.substring(0, 400)}…' : line);
    }
    try {
      final decoded = jsonDecode(line);
      if (decoded is Map) {
        responses.add(Map<String, Object?>.from(decoded));
      }
    } catch (_) {
      // 非 JSON 行只记录在 stdoutTail。
    }
  });

  Future<Map<String, Object?>> send(
    int id,
    String method,
    Object? params,
    Duration limit,
  ) async {
    final completer = Completer<Map<String, Object?>>();
    final subscription = responses.stream.listen((m) {
      if (!completer.isCompleted && m['id'] == id) completer.complete(m);
    });
    final timer = Timer(limit, () {
      if (!completer.isCompleted) {
        completer.complete(const <String, Object?>{'_timeout': true});
      }
    });
    try {
      process.stdin.writeln(
        jsonEncode(<String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'method': method,
          'params': params,
        }),
      );
      await process.stdin.flush();
      return await completer.future;
    } finally {
      timer.cancel();
      await subscription.cancel();
    }
  }

  try {
    final initWatch = Stopwatch()..start();
    final initialize = await send(
      1,
      'initialize',
      <String, Object?>{
        'cwd': cwd,
        'provider': 'deepseek-official',
        'model': 'deepseek-v4-flash',
        'approvalRequests': true,
        'capabilities': <String, Object?>{'userQuestions': true},
      },
      const Duration(seconds: 120),
    );
    initWatch.stop();
    final resultRaw = initialize['result'];
    final serverInfoRaw = resultRaw is Map ? resultRaw['serverInfo'] : null;
    final serverInfo = serverInfoRaw is Map
        ? Map<String, Object?>.from(serverInfoRaw)
        : null;
    result['initialize'] = <String, Object?>{
      'elapsedMs': initWatch.elapsedMilliseconds,
      'errorPresent': initialize['error'] != null,
      'errorCode': errorCodeOnly(initialize['error']),
      'serverName': serverInfo?['name'],
      'serverVersion': serverInfo?['version'],
      'timeout': initialize['_timeout'] == true,
    };
    expect(
      initialize['_timeout'] != true,
      isTrue,
      reason: '[$label] initialize 超时; stderr=${stderrBuffer.toString()}',
    );
    expect(
      initialize['error'],
      isNull,
      reason: '[$label] initialize 返回错误: ${initialize['error']}; '
          'stderr=${stderrBuffer.toString()}',
    );
    expect(serverInfo, isNotNull, reason: '[$label] initialize 缺少 serverInfo');

    final shutdown = await send(
      2,
      'shutdown',
      null,
      const Duration(seconds: 30),
    );
    result['shutdown'] = <String, Object?>{
      'errorPresent': shutdown['error'] != null,
      'errorCode': errorCodeOnly(shutdown['error']),
      'timeout': shutdown['_timeout'] == true,
    };
    expect(
      shutdown['_timeout'] != true,
      isTrue,
      reason: '[$label] shutdown 响应超时; stderr=${stderrBuffer.toString()}',
    );
    expect(
      shutdown['error'],
      isNull,
      reason: '[$label] shutdown 返回错误: ${shutdown['error']}',
    );

    int exitCode;
    try {
      exitCode = await exitFuture.timeout(const Duration(seconds: 30));
    } on TimeoutException {
      process.kill();
      await exitFuture.timeout(
        const Duration(seconds: 10),
        onTimeout: () => -1,
      );
      exitCode = -2;
    }
    result['exitCode'] = exitCode;
    result['stderrEmpty'] = stderrBuffer.toString().trim().isEmpty;
    result['stderrLength'] = stderrBuffer.toString().length;
    result['stdoutLineCountRecorded'] = stdoutTail.length;
    expect(exitCode, 0, reason: '[$label] shutdown 后进程退出码应为 0，实际 $exitCode');

    final homeEntities = <String>[];
    final homeDir = Directory(dshHome);
    if (await homeDir.exists()) {
      await for (final entity in homeDir.list(recursive: true, followLinks: false)) {
        final relative = entity.path
            .substring(homeDir.path.length + 1)
            .replaceAll(r'\', '/');
        if (homeEntities.length < 40) homeEntities.add(relative);
      }
    }
    result['dshHomeEntryCount'] = homeEntities.length;
    result['usedIsolatedDshHome'] = homeEntities.isNotEmpty;
    return result;
  } finally {
    try {
      await stdoutSubscription.cancel();
      await stderrSubscription.cancel();
      await responses.close();
    } catch (_) {}
    try {
      process.kill(ProcessSignal.sigkill);
    } catch (_) {}
  }
}

String _replaceDistribution(String path, String from, String to) {
  final token = '-$from.dist-info';
  return path.contains(token) ? path.replaceAll(token, '-$to.dist-info') : path;
}

void main() {
  test(
    'Windows 独立更新：旧版夹具基线 + 真实官方新版 wheel 的 stage/activate/回退',
    skip: _enabled
        ? false
        : '默认跳过：仅当 $_acceptanceFlag=1 时运行（会联网访问官方 PyPI 并真实运行 runtime）',
    timeout: const Timeout(Duration(minutes: 45)),
    () async {
      if (!Platform.isWindows) {
        fail('本验收仅支持 Windows x64 主机');
      }
      final repoRoot = Directory.current.path;
      final assetManifestFile = File(_join(repoRoot, 'assets/dsh/runtime-manifest.json'));
      final scriptManifestFile = File(_join(repoRoot, '../../scripts/dsh/runtime-manifest.json'));
      expect(await assetManifestFile.exists(), isTrue,
          reason: '请在 apps/reader 目录下运行 flutter test');
      final repoManifestBytes = await assetManifestFile.readAsBytes();
      final repoManifestShaBefore = sha256.convert(repoManifestBytes).toString();
      final repoManifest = AgentRuntimeManifest.parse(utf8.decode(repoManifestBytes));
      repoManifest.validate();
      expect(repoManifest.distributionVersion, _newDistribution);
      expect(repoManifest.runtimeVersion, _newRuntime);
      expect(repoManifest.artifact.sha256, _newSha256);
      expect(repoManifest.artifact.sizeBytes, _newSizeBytes);
      expect(repoManifest.artifact.url, _newUri);
      expect(repoManifest.platform, 'win');
      expect(repoManifest.arch, 'x64');

      final workRoot = Platform.environment[_workFlag] ??
          _join(_join(Directory.systemTemp.path, 'legado-wave8'), 'runtime-update');
      final cacheDirectory =
          Platform.environment[_cacheFlag] ?? _join(workRoot, 'cache');
      await Directory(workRoot).create(recursive: true);
      await Directory(cacheDirectory).create(recursive: true);
      // 独占唯一运行目录：createTemp 保证并行/同秒运行也不会复用目录。
      final runDirectory = (await Directory(workRoot).createTemp('run-')).path;
      final runNorm = runDirectory.replaceAll('\\', '/').toLowerCase();
      /// 报告脱敏：本次 run 目录内路径 → `<run>/...`，其它绝对路径只留文件名。
      String sanitizePath(String path) {
        final normalized = path.replaceAll('\\', '/');
        final lower = normalized.toLowerCase();
        if (lower == runNorm) return '<run>';
        if (lower.startsWith('$runNorm/')) {
          return '<run>/${normalized.substring(runNorm.length + 1)}';
        }
        final parts = normalized.split('/');
        return '<external>/${parts.isEmpty ? '' : parts.last}';
      }

      final report = <String, Object?>{
        'schema': 'legado.windows-runtime-update-acceptance/1',
        'startedAtUtc': DateTime.now().toUtc().toIso8601String(),
        'flag': _acceptanceFlag,
        'repoManifest': <String, Object?>{
          'path': 'assets/dsh/runtime-manifest.json',
          'sha256': repoManifestShaBefore,
          'distributionVersion': repoManifest.distributionVersion,
          'runtimeVersion': repoManifest.runtimeVersion,
          'artifactSha256': repoManifest.artifact.sha256,
          'artifactSizeBytes': repoManifest.artifact.sizeBytes,
        },
        'fixtureNote':
            '旧版 0.2.2rc2 仅存在于本次临时目录的夹具清单与夹具布局；仓库基线清单未修改，App 实际发布基线仍为 0.3.0rc2。',
        'runDirectoryName': runDirectory.replaceAll('\\', '/').split('/').last,
        'steps': <String, Object?>{},
      };
      final steps = report['steps']! as Map<String, Object?>;

      // 1) 官方 PyPI 元数据（生产 transport，限制 https://pypi.org）。
      final transport = HttpRuntimeReleaseMetadataTransport(
        timeout: const Duration(seconds: 40),
      );
      final metadataText = await transport.fetch(
        PyPiRuntimeReleaseCatalog.metadataUri,
      );
      final metadata = Map<String, Object?>.from(
        jsonDecode(metadataText) as Map,
      );
      final info = Map<String, Object?>.from(metadata['info'] as Map);
      final releases = Map<String, Object?>.from(metadata['releases'] as Map);
      final originalLatest = info['version'] as String?;
      Map<String, Object?> officialWheel(String distributionVersion) {
        final fileName =
            '${_packageName.replaceAll('-', '_')}-$distributionVersion$_wheelSuffix';
        final entries = (releases[distributionVersion] as List?) ?? const <Object?>[];
        final matches = entries
            .whereType<Map>()
            .map((e) => Map<String, Object?>.from(e))
            .where((e) => e['filename'] == fileName)
            .toList();
        expect(matches.length, 1,
            reason: '官方元数据应恰有一个 $fileName，实际 ${matches.length}');
        return matches.single;
      }

      final newWheel = officialWheel(_newDistribution);
      final oldWheel = officialWheel(_oldDistribution);
      final newDigests = Map<String, Object?>.from(newWheel['digests'] as Map);
      final oldDigests = Map<String, Object?>.from(oldWheel['digests'] as Map);
      expect(newDigests['sha256'], _newSha256);
      expect(newWheel['size'], _newSizeBytes);
      expect(newWheel['url'], _newUri);
      expect(newWheel['yanked'], isFalse);
      expect(oldDigests['sha256'], _oldSha256);
      expect(oldWheel['size'], _oldSizeBytes);
      expect(oldWheel['url'], _oldUri);
      expect(oldWheel['yanked'], isFalse);
      expect(repoManifest.artifact.sha256, newDigests['sha256'],
          reason: '仓库基线 wheel SHA-256 必须对齐官方元数据');
      expect(repoManifest.artifact.sizeBytes, newWheel['size']);
      expect(repoManifest.artifact.url, newWheel['url']);

      final candidateVersions = releases.keys
          .where((k) => k != originalLatest)
          .toList()
        ..sort();
      steps['officialMetadata'] = <String, Object?>{
        'indexUri': PyPiRuntimeReleaseCatalog.metadataUri.toString(),
        'officialLatest': originalLatest,
        'releaseKeys': releases.keys.length,
        'containsNewerThanPinned':
            originalLatest != null && originalLatest != _newDistribution,
        'otherVersionKeysSample': candidateVersions.take(30).toList(),
        'oldWheel': <String, Object?>{
          'distributionVersion': _oldDistribution,
          'filename': oldWheel['filename'],
          'url': oldWheel['url'],
          'size': oldWheel['size'],
          'sha256': oldDigests['sha256'],
          'uploadedAt': oldWheel['upload_time_iso_8601'],
          'yanked': oldWheel['yanked'],
        },
        'newWheel': <String, Object?>{
          'distributionVersion': _newDistribution,
          'filename': newWheel['filename'],
          'url': newWheel['url'],
          'size': newWheel['size'],
          'sha256': newDigests['sha256'],
          'uploadedAt': newWheel['upload_time_iso_8601'],
          'yanked': newWheel['yanked'],
        },
        'note': '官方 latest 若为 0.3.0rc2，则仓库基线与官方最新一致；旧版 0.2.2rc2 为官方相邻上一版（alpha 版 0.2.3a3 不被生产版本模型接受）。',
      };

      // 2) 缓存 wheel：复用已通过官方元数据 SHA-256 校验的临时包；缺失则真实下载。
      final realDownloader = HttpAgentRuntimeDownloader(
        connectTimeout: const Duration(seconds: 30),
        totalTimeout: const Duration(minutes: 25),
        redirectAllowed: _isOfficialArtifactRedirect,
      );
      Future<Map<String, Object?>> ensureCachedWheel(
        String distributionVersion,
        Map<String, Object?> metadataWheel,
        String expectedSha256,
        int expectedSizeBytes,
        String expectedUri,
      ) async {
        final fileName = metadataWheel['filename']! as String;
        final cached = File(_join(cacheDirectory, fileName));
        final watch = Stopwatch()..start();
        var reused = false;
        if (await cached.exists()) {
          final cachedSize = await cached.length();
          final cachedSha = cachedSize == expectedSizeBytes
              ? await _sha256OfFile(cached)
              : null;
          if (cachedSize != expectedSizeBytes || cachedSha != expectedSha256) {
            // 不覆盖、不删除既有目录中的不匹配文件，直接失败。
            fail(
              '缓存目录中既有 $fileName 与官方元数据不匹配（size=$cachedSize, '
              'sha256=${cachedSha ?? "未计算"}）；本测试不覆盖/删除既有缓存，请人工核对。',
            );
          }
          reused = true;
        } else {
          // 下载临时文件放在本次独占 run 目录内（唯一，不触碰其它文件）。
          final partDirectory = Directory(_join(runDirectory, 'wheel-download'));
          await partDirectory.create(recursive: true);
          final part = File(_join(partDirectory.path, '$fileName.part'));
          if (await part.exists()) {
            fail('本次独占下载目录意外已存在 ${part.path}');
          }
          await realDownloader.download(
            Uri.parse(expectedUri),
            part.path,
            expectedSizeBytes: expectedSizeBytes,
          );
          final gotSize = await part.length();
          final gotSha = await _sha256OfFile(part);
          expect(gotSize, expectedSizeBytes);
          expect(gotSha, expectedSha256, reason: '下载 wheel SHA-256 必须对齐官方元数据');
          if (await cached.exists()) {
            fail('下载期间缓存目录出现同名文件 $fileName；不覆盖既有缓存。');
          }
          await part.rename(cached.path);
        }
        watch.stop();
        return <String, Object?>{
          'fileName': fileName,
          'reusedFromCache': reused,
          'sizeBytes': await cached.length(),
          'sha256': await _sha256OfFile(cached),
          'elapsedMs': watch.elapsedMilliseconds,
        };
      }

      final oldWheelInfo = await ensureCachedWheel(
        _oldDistribution,
        oldWheel,
        _oldSha256,
        _oldSizeBytes,
        _oldUri,
      );
      final newWheelInfo = await ensureCachedWheel(
        _newDistribution,
        newWheel,
        _newSha256,
        _newSizeBytes,
        _newUri,
      );
      steps['wheels'] = <String, Object?>{
        'old': oldWheelInfo,
        'new': newWheelInfo,
      };

      final downloaderEvents = <Map<String, Object?>>[];
      final cachingDownloader = _CachedWheelDownloader(
        cacheDirectory: cacheDirectory,
        delegate: realDownloader,
        events: downloaderEvents,
      );

      // 3) 从真实旧版 wheel 计算旧版夹具清单（结构同仓库基线，仅 dist-info 版本替换）。
      final oldExtractDirectory = _join(runDirectory, 'fixture-wheel-extract');
      final oldDistribution = _oldDistribution;
      final payloadPaths = repoManifest.payload
          .map((p) => _replaceDistribution(p.path, _newDistribution, oldDistribution))
          .toList();
      final oldDistInfo =
          '${_packageName.replaceAll('-', '_')}-$oldDistribution.dist-info';
      final noticesPath = '$oldDistInfo/licenses/THIRD_PARTY_NOTICES.md';
      final oldSource = <String, Object?>{
        'registry': repoManifest.source.registry,
        'indexUrl': repoManifest.source.indexUrl,
        if (oldWheel['upload_time_iso_8601'] != null)
          'uploadedAt': oldWheel['upload_time_iso_8601'],
      };
      final fixtureManifestJson = await Isolate.run(
        () => _buildFixtureManifest(<String, Object?>{
          'zipPath': _join(cacheDirectory, oldWheelInfo['fileName']! as String),
          'extractDir': oldExtractDirectory,
          'payloadPaths': payloadPaths,
          'entryPath': repoManifest.entry.path,
          'companionPaths':
              repoManifest.companions.map((c) => c.path).toList(),
          // 仓库基线 payload 不含 dist-info 根目录的 RECORD/WHEEL/entry_points.txt，
          // 官方 wheel 中这三个元数据文件存在但不进入 payload 列表。
          'ignoredMetadata': <String>[
            '$oldDistInfo/RECORD',
            '$oldDistInfo/WHEEL',
            '$oldDistInfo/entry_points.txt',
          ],
          'artifact': <String, Object?>{
            'kind': repoManifest.artifact.kind,
            'packageName': repoManifest.artifact.packageName,
            'version': oldDistribution,
            'fileName': oldWheel['filename'],
            'url': oldWheel['url'],
            'sizeBytes': oldWheel['size'],
            'sha256': oldDigests['sha256'],
          },
          'distributionVersion': oldDistribution,
          'runtimeVersion': _oldRuntime,
          'platform': repoManifest.platform,
          'arch': repoManifest.arch,
          'licenses': <String, Object?>{
            'expression': 'MIT',
            'licensePath': '$oldDistInfo/licenses/LICENSE',
            'thirdPartyNoticesPath': noticesPath,
          },
          'source': oldSource,
          'extra': repoManifest.extra,
        }),
      );
      final fixtureManifest = AgentRuntimeManifest.fromJson(fixtureManifestJson);
      fixtureManifest.validate();
      final fixtureManifestFile = File(_join(runDirectory, 'fixture-baseline-manifest.json'));
      await fixtureManifestFile.writeAsString(
        const JsonEncoder.withIndent('  ').convert(fixtureManifestJson),
      );
      steps['fixtureBaseline'] = <String, Object?>{
        'manifestPath': sanitizePath(fixtureManifestFile.path),
        'distributionVersion': fixtureManifest.distributionVersion,
        'runtimeVersion': fixtureManifest.runtimeVersion,
        'artifactSha256': fixtureManifest.artifact.sha256,
        'artifactSizeBytes': fixtureManifest.artifact.sizeBytes,
        'artifactUrl': fixtureManifest.artifact.url,
        'entrySha256': fixtureManifest.entry.sha256,
        'entrySizeBytes': fixtureManifest.entry.sizeBytes,
        'payloadCount': fixtureManifest.payload.length,
        'payloadDigests': <String, Object?>{
          for (final p in fixtureManifest.payload)
            p.path: <String, Object?>{'sizeBytes': p.sizeBytes, 'sha256': p.sha256},
        },
        'repoBaselineUntouched': true,
      };

      // 4) 夹具布局：生产 installer 把旧版安装到临时目录的 runtimes/win-x64/0.2.2-rc.2。
      final layout = AgentHostLayout(_join(runDirectory, 'agent_host'));
      final oldInstaller = DefaultAgentRuntimeInstaller(
        layout: layout,
        manifest: fixtureManifest,
        downloader: cachingDownloader,
      );
      final oldInstallWatch = Stopwatch()..start();
      final oldInstallPhases = <String>[];
      await oldInstaller.install(
        fixtureManifest,
        onProgress: (progress) {
          final name = progress.phase.name;
          if (oldInstallPhases.isEmpty || oldInstallPhases.last != name) {
            oldInstallPhases.add(name);
          }
        },
      );
      oldInstallWatch.stop();
      final oldResolved = await oldInstaller.findInstalled(fixtureManifest);
      expect(oldResolved, isNotNull, reason: '旧版夹具安装后应通过 findInstalled 整树校验');
      expect(oldResolved!.version, _oldRuntime);
      expect(oldResolved.distributionVersion, _oldDistribution);
      expect(oldResolved.source, AgentRuntimeSource.downloaded);
      expect(oldResolved.verification, AgentRuntimeVerification.verified);
      steps['fixtureInstallOld'] = <String, Object?>{
        'elapsedMs': oldInstallWatch.elapsedMilliseconds,
        'phases': oldInstallPhases,
        'resolved': <String, Object?>{
          'executablePath': sanitizePath(oldResolved.executablePath),
          'version': oldResolved.version,
          'distributionVersion': oldResolved.distributionVersion,
          'source': oldResolved.source.name,
          'verification': oldResolved.verification.name,
        },
      };

      // 5) 旧版 runtime 实际运行验证（--version + SDK initialize/shutdown）。
      final oldProbe = await _probeRuntime(
        executablePath: oldResolved.executablePath,
        workDirectory: runDirectory,
        label: 'old-$_oldDistribution',
        expectedRuntimeVersion: _oldRuntime,
      );
      steps['runtimeCheckOld'] = oldProbe;

      // 6) 生产后端：夹具临时清单降为旧版基线（仅本测试进程内）。
      final fallback = DefaultAgentRuntimeLocator(
        manifest: fixtureManifest,
        installer: oldInstaller,
        platform: 'win',
        arch: 'x64',
        environment: const <String, String>{},
      );
      final backend = WindowsRuntimeUpdateBackend(
        layout: layout,
        baseline: fixtureManifest,
        installer: oldInstaller,
        fallback: fallback,
        catalog: PyPiRuntimeReleaseCatalog(),
        downloader: cachingDownloader,
        environment: const <String, String>{},
      );

      final locatedBefore = await backend.locate();
      expect(locatedBefore, isNotNull, reason: '后端应定位到已安装的旧版夹具 runtime');
      expect(locatedBefore, oldResolved);
      steps['locateBeforeUpdate'] = <String, Object?>{
        'version': locatedBefore!.version,
        'distributionVersion': locatedBefore.distributionVersion,
        'executablePath': sanitizePath(locatedBefore.executablePath),
        'source': locatedBefore.source.name,
        'verification': locatedBefore.verification.name,
      };

      final checkWatch = Stopwatch()..start();
      final release = await backend.check(locatedBefore);
      checkWatch.stop();
      expect(release, isNotNull,
          reason: '官方最新 $originalLatest 应高于夹具旧版 $_oldRuntime');
      expect(release!.runtimeVersion, _newRuntime);
      expect(release.distributionVersion, _newDistribution);
      expect(release.uri.toString(), _newUri);
      expect(release.sha256, _newSha256);
      expect(release.sizeBytes, _newSizeBytes);
      steps['check'] = <String, Object?>{
        'elapsedMs': checkWatch.elapsedMilliseconds,
        'release': <String, Object?>{
          'runtimeVersion': release.runtimeVersion,
          'distributionVersion': release.distributionVersion,
          'platform': release.platform,
          'arch': release.arch,
          'fileName': release.fileName,
          'uri': release.uri.toString(),
          'sizeBytes': release.sizeBytes,
          'sha256': release.sha256,
        },
        'matchesRepoManifestArtifact': release.uri.toString() == repoManifest.artifact.url &&
            release.sha256 == repoManifest.artifact.sha256 &&
            release.sizeBytes == repoManifest.artifact.sizeBytes,
      };

      // 7) stage：生产 RuntimeReleaseInstaller 下载（或复用已校验缓存）→ 校验 → 解包 → 落位。
      final stageWatch = Stopwatch()..start();
      final stagePhases = <String>[];
      var lastPhase = '';
      final candidate = await backend.stage(
        release,
        onProgress: (progress) {
          final name = progress.phase.name;
          if (name != lastPhase) {
            lastPhase = name;
            stagePhases.add(name);
          }
        },
      );
      stageWatch.stop();
      expect(candidate.version, _newRuntime);
      expect(candidate.distributionVersion, _newDistribution);
      expect(candidate.source, AgentRuntimeSource.downloaded);
      expect(candidate.verification, AgentRuntimeVerification.verified);
      final expectedRuntimeDir =
          _join(_join(layout.runtimesDirectory, 'win-x64'), _newRuntime);
      expect(
        _normPath(candidate.executablePath),
        _normPath('$expectedRuntimeDir/${repoManifest.entry.path}'),
      );
      final locatedAfterStage = await backend.locate();
      expect(locatedAfterStage, oldResolved, reason: 'stage 不应切换 active 版本');
      steps['stage'] = <String, Object?>{
        'elapsedMs': stageWatch.elapsedMilliseconds,
        'phases': stagePhases,
        'candidate': <String, Object?>{
          'executablePath': sanitizePath(candidate.executablePath),
          'version': candidate.version,
          'distributionVersion': candidate.distributionVersion,
        },
        'activeAfterStage': locatedAfterStage!.version,
        'downloaderEvents': List<Map<String, Object?>>.from(downloaderEvents),
      };

      // 8) 损坏保护：篡改已 stage 的候选树 → activate 必须拒绝且 active 保持旧版。
      final candidateDir = Directory(expectedRuntimeDir);
      expect(await candidateDir.exists(), isTrue);
      final companionFile = File(_join(
        expectedRuntimeDir,
        repoManifest.companions.first.path.replaceAll('/', Platform.pathSeparator),
      ));
      expect(await companionFile.exists(), isTrue,
          reason: '候选目录应含 companion ${repoManifest.companions.first.path}');
      final originalCompanion = await companionFile.readAsBytes();
      final tamperedCompanion = List<int>.of(originalCompanion);
      tamperedCompanion[tamperedCompanion.length - 1] ^= 0xFF;
      await companionFile.writeAsBytes(tamperedCompanion, flush: true);

      AgentRuntimeException? corruptError;
      try {
        await backend.activate(candidate);
      } catch (error) {
        if (error is AgentRuntimeException) corruptError = error;
      }
      expect(corruptError, isNotNull,
          reason: '篡改候选后 activate 应抛出 AgentRuntimeException');
      final corrupt = corruptError!;
      final corruptCode = corrupt.code;
      expect(corruptCode, AgentHostErrorCode.runtimeVerificationFailed);
      final locatedAfterCorrupt = await backend.locate();
      expect(locatedAfterCorrupt, oldResolved,
          reason: '候选损坏时 active 必须保持旧版本');
      steps['corruptionProtection'] = <String, Object?>{
        'tamperedPath': sanitizePath(companionFile.path),
        'originalSha256': sha256.convert(originalCompanion).toString(),
        'tamperedSha256': sha256.convert(tamperedCompanion).toString(),
        'errorType': corrupt.runtimeType.toString(),
        'errorCode': corruptCode.name,
        'errorMessage': corrupt.message,
        'activeAfterFailedActivate': locatedAfterCorrupt!.version,
      };

      // 清理被篡改的候选目录后重新 stage（缓存复用，不重复网络下载），再激活。
      await candidateDir.delete(recursive: true);
      final candidate2 = await backend.stage(release);
      expect(candidate2.version, _newRuntime);
      expect(
        await _sha256OfFile(companionFile),
        sha256.convert(originalCompanion).toString(),
        reason: '重新 stage 应恢复原始 companion 内容',
      );

      // 9) activate → 重新定位 → 实际运行新版 runtime。
      await backend.activate(candidate2);
      final activeNew = await backend.locate();
      expect(activeNew, isNotNull);
      expect(activeNew, candidate2, reason: '激活后 locate 应返回已 stage 的新版候选');
      expect(activeNew!.version, _newRuntime);
      expect(activeNew.distributionVersion, _newDistribution);
      final newProbe = await _probeRuntime(
        executablePath: activeNew.executablePath,
        workDirectory: runDirectory,
        label: 'new-$_newDistribution',
        expectedRuntimeVersion: _newRuntime,
      );
      final checkAfterActive = await backend.check(activeNew);
      expect(checkAfterActive, isNull,
          reason: '当前版等于官方最新时 check 应返回 null');
      steps['activate'] = <String, Object?>{
        'active': <String, Object?>{
          'version': activeNew.version,
          'distributionVersion': activeNew.distributionVersion,
          'executablePath': sanitizePath(activeNew.executablePath),
          'source': activeNew.source.name,
          'verification': activeNew.verification.name,
        },
        'checkAfterActivateIsNull': checkAfterActive == null,
      };
      steps['runtimeCheckNew'] = newProbe;

      // 10) previous（不切换）→ rollback → 重新定位到旧版。
      final previous = await backend.previous();
      expect(previous, isNotNull);
      expect(previous!.version, _oldRuntime);
      expect(
        previous.executablePath.replaceAll('/', Platform.pathSeparator),
        oldResolved.executablePath.replaceAll('/', Platform.pathSeparator),
      );
      final stillNew = await backend.locate();
      expect(stillNew, activeNew, reason: 'previous() 不应改变 active');
      steps['previous'] = <String, Object?>{
        'runtimeVersion': previous.version,
        'executablePath': sanitizePath(previous.executablePath),
        'activeUnchanged': stillNew!.version,
      };

      final rolledBack = await backend.rollback();
      expect(rolledBack, isNotNull);
      expect(rolledBack!.version, _oldRuntime);
      final afterRollback = await backend.locate();
      expect(afterRollback, isNotNull);
      expect(afterRollback!.version, _oldRuntime);
      expect(
        afterRollback.executablePath.replaceAll('/', Platform.pathSeparator),
        oldResolved.executablePath.replaceAll('/', Platform.pathSeparator),
      );
      final previousAfterRollback = await backend.previous();
      expect(previousAfterRollback, isNull,
          reason: '回退到夹具基线旧版后没有更早可回退版本');
      final oldProbeAfterRollback = await _probeRuntime(
        executablePath: afterRollback.executablePath,
        workDirectory: runDirectory,
        label: 'rolled-back-$_oldDistribution',
        expectedRuntimeVersion: _oldRuntime,
      );
      steps['rollback'] = <String, Object?>{
        'rolledBack': <String, Object?>{
          'version': rolledBack.version,
          'executablePath': sanitizePath(rolledBack.executablePath),
        },
        'locatedAfterRollback': <String, Object?>{
          'version': afterRollback.version,
          'executablePath': sanitizePath(afterRollback.executablePath),
        },
        'previousAfterRollbackIsNull': previousAfterRollback == null,
      };
      steps['runtimeCheckRolledBack'] = oldProbeAfterRollback;

      // 11) 仓库基线清单未被触碰（逐字节复核）。
      final repoManifestShaAfter =
          sha256.convert(await assetManifestFile.readAsBytes()).toString();
      expect(repoManifestShaAfter, repoManifestShaBefore,
          reason: '验收过程不得修改仓库基线清单');
      final scriptManifestSha = sha256
          .convert(await scriptManifestFile.readAsBytes())
          .toString();
      expect(scriptManifestSha, repoManifestShaBefore,
          reason: 'assets/dsh 与 scripts/dsh 基线清单应保持逐字节一致');
      final repoManifestReport = report['repoManifest']! as Map<String, Object?>;
      repoManifestReport['sha256After'] = repoManifestShaAfter;
      repoManifestReport['unchanged'] = true;
      report['cacheReuseEvents'] = downloaderEvents;
      report['finishedAtUtc'] = DateTime.now().toUtc().toIso8601String();
      report['result'] = 'passed';

      final encodedReport = const JsonEncoder.withIndent('  ').convert(report);
      // 脱敏兜底：报告中不得出现本次运行/缓存/用户目录的绝对路径。
      final forbiddenFragments = <String>[
        runDirectory,
        runDirectory.replaceAll('\\', '/'),
        cacheDirectory,
        cacheDirectory.replaceAll('\\', '/'),
        Directory.current.path,
        Directory.current.path.replaceAll('\\', '/'),
        Platform.environment['USERPROFILE'] ?? '',
        Platform.environment['TEMP'] ?? '',
      ].where((f) => f.length >= 4).toList();
      for (final fragment in forbiddenFragments) {
        expect(encodedReport.contains(fragment), isFalse,
            reason: '报告不得包含绝对路径/用户目录片段');
      }

      // 报告写入本次独占 run 目录，且不覆盖既有报告。
      final reportFile = File(_join(runDirectory, 'report.json'));
      expect(await reportFile.exists(), isFalse, reason: '不得覆盖既有 report.json');
      await reportFile.writeAsString(encodedReport, flush: true);
      // ignore: avoid_print
      print('验收报告: ${reportFile.path}');
    },
  );
}
