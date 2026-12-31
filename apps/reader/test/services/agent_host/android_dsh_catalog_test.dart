import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/agent_host/agent_host_errors.dart';
import 'package:legado_cross/services/agent_host/android_dsh_catalog.dart';
import 'package:legado_cross/services/agent_host/runtime_release_catalog.dart'
    show compareRuntimeVersions;

const Object _unset = Object();

/// 官方 `@deepseek-ai/dsh@0.3.0-rc.3` 的 `dist.integrity`（2026-12-24 公开元数据）。
const String _rc3Integrity =
    'sha512-ASBp5S7iLwPiXq4F2ieQm7dxuXJllid2BcKgxkI2kkOUBIZBXbXblhIBP44Oes+Uq/j5189J6/nIPgcXTNPxUA==';

/// 官方 `@deepseek-ai/dsh@0.3.0-rc.4` 的 `dist.integrity`（2026-12-24 公开元数据）。
const String _rc4Integrity =
    'sha512-oFCpk2UMNSwwVECCq7HIbOD7zwg7z9CXkaDKXhUd00AdsE7fG6WFd4P32AN+qmO+uwvloK5QqHMReu1823p37Q==';

/// 官方 0.3.0-rc.3 / 0.3.0-rc.4 的 `engines.node`。
const String _enginesNode = '^24.22.3 || >=26.13.1';

/// 官方 0.3.0-rc.3 / 0.3.0-rc.4 的 90 个 `@deepseek-ai/dsh-*` 内部依赖（均精确 pin 自身版本）。
const List<String> _internalDependencies = <String>[
  '@deepseek-ai/dsh-hmr',
  '@deepseek-ai/dsh-base',
  '@deepseek-ai/dsh-goal',
  '@deepseek-ai/dsh-skill',
  '@deepseek-ai/dsh-acp-app',
  '@deepseek-ai/dsh-cmdline',
  '@deepseek-ai/dsh-cua-mcp',
  '@deepseek-ai/dsh-persona',
  '@deepseek-ai/dsh-sdk-app',
  '@deepseek-ai/dsh-tool-fs',
  '@deepseek-ai/dsh-web-app',
  '@deepseek-ai/dsh-app-boot',
  '@deepseek-ai/dsh-fs-local',
  '@deepseek-ai/dsh-headless',
  '@deepseek-ai/dsh-schedule',
  '@deepseek-ai/dsh-terminal',
  '@deepseek-ai/dsh-timeline',
  '@deepseek-ai/dsh-tool-web',
  '@deepseek-ai/dsh-plan-mode',
  '@deepseek-ai/dsh-tool-bash',
  '@deepseek-ai/dsh-tool-goal',
  '@deepseek-ai/dsh-tool-jobs',
  '@deepseek-ai/dsh-tool-pwsh',
  '@deepseek-ai/dsh-tool-todo',
  '@deepseek-ai/dsh-home-paths',
  '@deepseek-ai/dsh-http-proxy',
  '@deepseek-ai/dsh-jobs-local',
  '@deepseek-ai/dsh-mcp-client',
  '@deepseek-ai/dsh-pwsh-local',
  '@deepseek-ai/dsh-sdk-preset',
  '@deepseek-ai/dsh-tool-skill',
  '@deepseek-ai/dsh-sdk-minimal',
  '@deepseek-ai/dsh-token-meter',
  '@deepseek-ai/dsh-tool-cordis',
  '@deepseek-ai/dsh-agent-preset',
  '@deepseek-ai/dsh-atomic-write',
  '@deepseek-ai/dsh-command-goal',
  '@deepseek-ai/dsh-pwsh-sandbox',
  '@deepseek-ai/dsh-skill-office',
  '@deepseek-ai/dsh-time-context',
  '@deepseek-ai/dsh-tmux-context',
  '@deepseek-ai/dsh-tool-present',
  '@deepseek-ai/dsh-workflow-ptc',
  '@deepseek-ai/dsh-mcp-resources',
  '@deepseek-ai/dsh-terminal-bash',
  '@deepseek-ai/dsh-tool-ask-user',
  '@deepseek-ai/dsh-tool-schedule',
  '@deepseek-ai/dsh-tool-subagent',
  '@deepseek-ai/dsh-tool-workflow',
  '@deepseek-ai/dsh-plugin-manager',
  '@deepseek-ai/dsh-tool-fs-search',
  '@deepseek-ai/dsh-command-compact',
  '@deepseek-ai/dsh-latest-reminder',
  '@deepseek-ai/dsh-client-ui-cordis',
  '@deepseek-ai/dsh-compaction-basic',
  '@deepseek-ai/dsh-official-bundles',
  '@deepseek-ai/dsh-skill-filesystem',
  '@deepseek-ai/dsh-goal-round-driver',
  '@deepseek-ai/dsh-read-aloud-bundle',
  '@deepseek-ai/dsh-session-reference',
  '@deepseek-ai/dsh-agent-instructions',
  '@deepseek-ai/dsh-launch-environment',
  '@deepseek-ai/dsh-session-projection',
  '@deepseek-ai/dsh-client-ui-exec-host',
  '@deepseek-ai/dsh-session-auto-resume',
  '@deepseek-ai/dsh-client-ui-connectors',
  '@deepseek-ai/dsh-cordis-client-runner',
  '@deepseek-ai/dsh-tool-bash-persistent',
  '@deepseek-ai/dsh-tool-pwsh-persistent',
  '@deepseek-ai/dsh-tool-subagent-control',
  '@deepseek-ai/dsh-client-ui-agent-preset',
  '@deepseek-ai/dsh-experimental-liveshare',
  '@deepseek-ai/dsh-agent-tool-presentation',
  '@deepseek-ai/dsh-tool-str-replace-editor',
  '@deepseek-ai/dsh-experimental-auto-review',
  '@deepseek-ai/dsh-experimental-forge-bundle',
  '@deepseek-ai/dsh-experimental-ralph-bundle',
  '@deepseek-ai/dsh-experimental-tool-worktree',
  '@deepseek-ai/dsh-session-persistence-sqlite',
  '@deepseek-ai/dsh-experimental-session-search',
  '@deepseek-ai/dsh-tool-workspace-dependencies',
  '@deepseek-ai/dsh-experimental-terminal-bundle',
  '@deepseek-ai/dsh-compaction-tool-result-pruner',
  '@deepseek-ai/dsh-experimental-inspector-profile',
  '@deepseek-ai/dsh-office-frame-forwarding-bundle',
  '@deepseek-ai/dsh-experimental-badge-skill-bundle',
  '@deepseek-ai/dsh-experimental-voice-input-bundle',
  '@deepseek-ai/dsh-experimental-plugin-market-bundle',
  '@deepseek-ai/dsh-experimental-session-titles-bundle',
  '@deepseek-ai/dsh-experimental-cot-translation-bundle',
];

/// 官方 0.3.0-rc.3 / 0.3.0-rc.4 的 8 个非 `@deepseek-ai/dsh-*` 直接依赖。
const Map<String, String> _thirdPartyDependencies = <String, String>{
  'js-yaml': '^4.3.2',
  'commander': '^15.0.0',
  '@deepseek-ai/cordis': '~4.2.1',
  '@deepseek-ai/schemastery': '~3.20.1',
  'node-addon-require-builtin': '^0.1.10',
  '@deepseek-ai/cordis-plugin-timer': '~1.3.1',
  '@deepseek-ai/cordis-plugin-loader': '~1.2.1',
  '@deepseek-ai/cordis-plugin-include': '~1.2.1',
};

Map<String, Object?> _dependencies(String version) => <String, Object?>{
      for (final name in _internalDependencies) name: version,
      ..._thirdPartyDependencies,
    };

String _integrityFor(String version) {
  if (version == '0.3.0-rc.3') return _rc3Integrity;
  if (version == '0.3.0-rc.4') return _rc4Integrity;
  return AndroidDshPackage.computeIntegrity(
    utf8.encode('fixture-tarball:$version'),
  );
}

Map<String, Object?> _exports() => <String, Object?>{
      './lib/*': './lib/*',
      './package.json': './package.json',
      './profile-boot': <String, Object?>{
        'types': './lib/types/profile-boot.d.ts',
        'default': './lib/profile-boot.js',
      },
    };

Map<String, Object?> _dist(
  String version, {
  Object? tarball = _unset,
  Object? integrity = _unset,
  Object? fileCount = _unset,
  Object? unpackedSize = _unset,
}) =>
    <String, Object?>{
      'shasum': '0' * 40,
      'tarball': tarball == _unset
          ? 'https://registry.npmjs.org/@deepseek-ai/dsh/-/dsh-$version.tgz'
          : tarball,
      'fileCount': fileCount == _unset ? 843 : fileCount,
      'integrity': integrity == _unset ? _integrityFor(version) : integrity,
      'unpackedSize': unpackedSize == _unset ? 10885572 : unpackedSize,
    };

Map<String, Object?> _manifest(
  String version, {
  Object? name = _unset,
  Object? versionField = _unset,
  Object? license = _unset,
  Object? type = _unset,
  Object? bin = _unset,
  Object? exports = _unset,
  Object? engines = _unset,
  Object? dist = _unset,
  Object? dependencies = _unset,
  Object? optionalDependencies = _unset,
  Object? peerDependencies = _unset,
  Object? deprecated = _unset,
  Object? os = _unset,
  Object? cpu = _unset,
}) {
  final manifest = <String, Object?>{
    'name': name == _unset ? '@deepseek-ai/dsh' : name,
    'version': versionField == _unset ? version : versionField,
    'license': license == _unset ? 'MIT' : license,
    'type': type == _unset ? 'module' : type,
    'bin': bin == _unset
        ? <String, Object?>{'dsh': 'lib/bin.js'}
        : bin,
    'exports': exports == _unset ? _exports() : exports,
    'engines': engines == _unset
        ? <String, Object?>{'node': _enginesNode}
        : engines,
    'dist': dist == _unset ? _dist(version) : dist,
    'dependencies':
        dependencies == _unset ? _dependencies(version) : dependencies,
  };
  if (optionalDependencies != _unset) {
    manifest['optionalDependencies'] = optionalDependencies;
  }
  if (peerDependencies != _unset) manifest['peerDependencies'] = peerDependencies;
  if (deprecated != _unset) manifest['deprecated'] = deprecated;
  if (os != _unset) manifest['os'] = os;
  if (cpu != _unset) manifest['cpu'] = cpu;
  return manifest;
}

String _packument(
  Iterable<Map<String, Object?>> manifests, {
  Object? distTags,
  Object? name = '@deepseek-ai/dsh',
}) =>
    jsonEncode(<String, Object?>{
      'name': name,
      'dist-tags': distTags ?? <String, Object?>{'latest': '0.3.0-rc.4'},
      'versions': <String, Object?>{
        for (final manifest in manifests)
          manifest['version'] as String: manifest,
      },
    });

final class _FakeTransport implements AndroidDshMetadataTransport {
  _FakeTransport(this.handler);

  _FakeTransport.body(String body) : handler = ((Uri _) => body);

  _FakeTransport.error(Object error) : handler = ((Uri _) => throw error);

  final FutureOr<String> Function(Uri uri) handler;
  final List<Uri> requests = <Uri>[];

  @override
  Future<String> fetch(Uri uri) async {
    requests.add(uri);
    return handler(uri);
  }
}

AndroidDshCatalog _catalog(
  AndroidDshMetadataTransport transport, {
  Duration timeout = const Duration(seconds: 2),
  int maxMetadataBytes = 4 * 1024 * 1024,
  AndroidDshUpdatePolicy? policy,
  String nodeVersion = androidEmbeddedNodeVersion,
}) =>
    AndroidDshCatalog(
      transport: transport,
      timeout: timeout,
      maxMetadataBytes: maxMetadataBytes,
      policy: policy,
      nodeVersion: nodeVersion,
    );

AndroidDshPackage _package({
  String version = '0.3.0-rc.4',
  Uri? uri,
  String? integrity,
  Map<String, String>? dependencies,
  Map<String, String>? optionalDependencies,
  Map<String, String>? bin,
  String enginesNode = _enginesNode,
  int? unpackedSize,
  int? fileCount,
  Map<String, Object?> metadata = const <String, Object?>{},
}) =>
    AndroidDshPackage(
      version: version,
      uri: uri ??
          Uri.parse(
            'https://registry.npmjs.org/@deepseek-ai/dsh/-/dsh-$version.tgz',
          ),
      integrity: integrity ?? _rc4Integrity,
      dependencies: dependencies ??
          <String, String>{'@deepseek-ai/dsh-base': '0.3.0-rc.4'},
      optionalDependencies:
          optionalDependencies ?? const <String, String>{},
      bin: bin ?? const <String, String>{'dsh': 'lib/bin.js'},
      enginesNode: enginesNode,
      unpackedSize: unpackedSize,
      fileCount: fileCount,
      metadata: metadata,
    );

final Matcher _throwsCatalogError = throwsA(
  isA<AndroidDshCatalogException>()
      .having((e) => e.code, 'code', AgentHostErrorCode.runtimeDownloadFailed),
);

final Matcher _throwsIntegrityError = throwsA(
  isA<AndroidDshIntegrityException>().having(
    (e) => e.code,
    'code',
    AgentHostErrorCode.runtimeVerificationFailed,
  ),
);

void main() {
  group('AndroidDshCatalog.check 版本选择', () {
    test('rc.3 -> 最新兼容 rc.4，只请求官方 packument 且返回完整已核对元数据',
        () async {
      final transport = _FakeTransport.body(
        _packument(<Map<String, Object?>>[
          _manifest('0.3.0-rc.1'),
          _manifest('0.3.0-rc.2'),
          _manifest('0.3.0-rc.3'),
          _manifest('0.3.0-rc.4'),
          _manifest('0.4.0-alpha.1'),
        ], distTags: <String, Object?>{
          'latest': '0.3.0-rc.4',
          'next': '0.4.0-alpha.1',
          'alpha': '0.4.0-alpha.1',
        }),
      );

      final package = await _catalog(transport).check('0.3.0-rc.3');

      expect(package, isNotNull);
      expect(transport.requests, <Uri>[AndroidDshCatalog.metadataUri]);
      expect(
        AndroidDshCatalog.metadataUri.toString(),
        'https://registry.npmjs.org/@deepseek-ai%2Fdsh',
      );
      expect(package!.version, '0.3.0-rc.4');
      expect(
        package.uri.toString(),
        'https://registry.npmjs.org/@deepseek-ai/dsh/-/dsh-0.3.0-rc.4.tgz',
      );
      expect(package.integrity, _rc4Integrity);
      expect(package.tarballFileName, 'dsh-0.3.0-rc.4.tgz');
      expect(package.integrityDigestBase64.length, 88);
      expect(package.enginesNode, _enginesNode);
      expect(package.bin, <String, String>{'dsh': 'lib/bin.js'});
      expect(package.entryPoint, 'lib/bin.js');
      expect(package.unpackedSize, 10885572);
      expect(package.fileCount, 843);
      expect(package.dependencies.length, 98);
      expect(package.dependencies['@deepseek-ai/dsh-base'], '0.3.0-rc.4');
      expect(package.dependencies['@deepseek-ai/dsh-hmr'], '0.3.0-rc.4');
      expect(package.dependencies['js-yaml'], '^4.3.2');
      expect(package.dependencies['commander'], '^15.0.0');
      expect(package.optionalDependencies, isEmpty);
      expect(package.metadata['name'], '@deepseek-ai/dsh');
      expect(package.metadata['license'], 'MIT');
      expect(package.metadata['version'], '0.3.0-rc.4');
      expect(package.validate, returnsNormally);
    });

    test('按 dist-tags.latest 设上限：仅 next 的 rc.5 不推给用户', () async {
      final body = _packument(<Map<String, Object?>>[
        _manifest('0.3.0-rc.3'),
        _manifest('0.3.0-rc.4'),
        _manifest('0.3.0-rc.5'),
        _manifest('0.4.0-alpha.1'),
      ], distTags: <String, Object?>{
        'latest': '0.3.0-rc.4',
        'next': '0.3.0-rc.5',
        'alpha': '0.4.0-alpha.1',
      });
      final rc3 = await _catalog(_FakeTransport.body(body)).check('0.3.0-rc.3');
      expect(rc3, isNotNull);
      expect(rc3!.version, '0.3.0-rc.4');
      expect(rc3.integrity, _rc4Integrity);
      expect(
        await _catalog(_FakeTransport.body(body)).check('0.3.0-rc.4'),
        isNull,
      );
      expect(
        await _catalog(_FakeTransport.body(body)).check('0.3.0-rc.5'),
        isNull,
      );
    });

    test('latest 指向更旧版本时以 latest 为上限：不降级也不越过上限', () async {
      final body = _packument(<Map<String, Object?>>[
        _manifest('0.3.0-rc.2'),
        _manifest('0.3.0-rc.3'),
        _manifest('0.3.0-rc.4'),
        _manifest('0.3.0-rc.5'),
      ], distTags: <String, Object?>{
        'latest': '0.3.0-rc.3',
        'next': '0.3.0-rc.5',
      });
      final fromRc2 =
          await _catalog(_FakeTransport.body(body)).check('0.3.0-rc.2');
      expect(fromRc2, isNotNull);
      expect(fromRc2!.version, '0.3.0-rc.3');
      // 已高于 latest：不降级，也不跳到 latest 之上的 rc.4 / rc.5。
      expect(
        await _catalog(_FakeTransport.body(body)).check('0.3.0-rc.3'),
        isNull,
      );
      expect(
        await _catalog(_FakeTransport.body(body)).check('0.3.0-rc.4'),
        isNull,
      );
    });

    test('dist-tags 缺失/畸形/latest 未发布时停止检查并抛可解释异常，不追 next',
        () async {
      final manifests = <Map<String, Object?>>[
        _manifest('0.3.0-rc.3'),
        _manifest('0.3.0-rc.4'),
        _manifest('0.3.0-rc.5'),
      ];
      final base = <String, Object?>{
        'name': '@deepseek-ai/dsh',
        'versions': <String, Object?>{
          for (final manifest in manifests)
            manifest['version'] as String: manifest,
        },
      };
      final cases = <String, String>{
        'dist-tags 缺失': jsonEncode(base),
        'dist-tags 为 null': jsonEncode(<String, Object?>{
          ...base,
          'dist-tags': null,
        }),
        'dist-tags 为数组': jsonEncode(<String, Object?>{
          ...base,
          'dist-tags': <Object?>['0.3.0-rc.4'],
        }),
        'dist-tags 为字符串': jsonEncode(<String, Object?>{
          ...base,
          'dist-tags': '0.3.0-rc.4',
        }),
        'latest 缺失': jsonEncode(<String, Object?>{
          ...base,
          'dist-tags': <String, Object?>{'next': '0.3.0-rc.5'},
        }),
        'latest 为 null': jsonEncode(<String, Object?>{
          ...base,
          'dist-tags': <String, Object?>{'latest': null},
        }),
        'latest 非字符串': jsonEncode(<String, Object?>{
          ...base,
          'dist-tags': <String, Object?>{'latest': 1},
        }),
        'latest 为空串': jsonEncode(<String, Object?>{
          ...base,
          'dist-tags': <String, Object?>{'latest': ''},
        }),
        'latest 为 alpha': jsonEncode(<String, Object?>{
          ...base,
          'dist-tags': <String, Object?>{'latest': '0.4.0-alpha.1'},
        }),
        'latest 非规范': jsonEncode(<String, Object?>{
          ...base,
          'dist-tags': <String, Object?>{'latest': 'v0.3.0-rc.4'},
        }),
        'latest 指向未发布版本': jsonEncode(<String, Object?>{
          ...base,
          'dist-tags': <String, Object?>{'latest': '0.3.0-rc.9'},
        }),
      };
      for (final entry in cases.entries) {
        final body = entry.value;
        await expectLater(
          _catalog(_FakeTransport.body(body)).check('0.3.0-rc.3'),
          throwsA(
            isA<AndroidDshCatalogException>()
                .having(
                  (e) => e.code,
                  'code',
                  AgentHostErrorCode.runtimeDownloadFailed,
                )
                .having((e) => e.message, 'message', contains('dist-tags')),
          ),
          reason: entry.key,
        );
      }
    });

    test('稳定版用户：不自动进入预发布，仍受 latest 上限与不降级约束', () async {
      final multi = _packument(<Map<String, Object?>>[
        _manifest('0.2.2'),
        _manifest('0.2.3'),
        _manifest('0.3.0-rc.4'),
        _manifest('0.3.0-rc.5'),
      ], distTags: <String, Object?>{
        'latest': '0.3.0-rc.4',
        'next': '0.3.0-rc.5',
      });
      final stableUpdate =
          await _catalog(_FakeTransport.body(multi)).check('0.2.2');
      expect(stableUpdate, isNotNull);
      expect(stableUpdate!.version, '0.2.3');
      expect(
        await _catalog(_FakeTransport.body(multi)).check('0.2.3'),
        isNull,
      );

      final onlyPrereleaseAbove = _packument(<Map<String, Object?>>[
        _manifest('0.2.2'),
        _manifest('0.3.0-rc.4'),
        _manifest('0.3.0-rc.5'),
      ], distTags: <String, Object?>{
        'latest': '0.3.0-rc.4',
        'next': '0.3.0-rc.5',
      });
      expect(
        await _catalog(_FakeTransport.body(onlyPrereleaseAbove))
            .check('0.2.2'),
        isNull,
      );

      final olderLatest = _packument(<Map<String, Object?>>[
        _manifest('0.2.2'),
        _manifest('0.2.3'),
        _manifest('0.2.4'),
        _manifest('0.3.0'),
      ], distTags: <String, Object?>{'latest': '0.2.3'});
      final capped =
          await _catalog(_FakeTransport.body(olderLatest)).check('0.2.2');
      expect(capped, isNotNull);
      expect(capped!.version, '0.2.3');
      expect(
        await _catalog(_FakeTransport.body(olderLatest)).check('0.2.3'),
        isNull,
      );
    });

    test('已是最新 rc 时返回 null，即使存在 alpha 也不选择 alpha', () async {
      final transport = _FakeTransport.body(
        _packument(<Map<String, Object?>>[
          _manifest('0.3.0-rc.3'),
          _manifest('0.3.0-rc.4'),
          _manifest('0.4.0-alpha.1'),
        ], distTags: <String, Object?>{
          'latest': '0.3.0-rc.4',
          'next': '0.4.0-alpha.1',
          'alpha': '0.4.0-alpha.1',
        }),
      );
      expect(await _catalog(transport).check('0.3.0-rc.4'), isNull);
    });

    test('跳过 alpha / beta / 非规范版本键，不意外选择预发布', () async {
      final transport = _FakeTransport.body(
        jsonEncode(<String, Object?>{
          'name': '@deepseek-ai/dsh',
          'dist-tags': <String, Object?>{
            'latest': '0.3.0-rc.3',
            'next': '0.4.0-alpha.1',
          },
          'versions': <String, Object?>{
            '0.3.0-rc.3': _manifest('0.3.0-rc.3'),
            '0.4.0-alpha.1': _manifest('0.4.0-alpha.1'),
            '0.4.0-beta.1': _manifest('0.4.0-beta.1'),
            '0.4.0-rc.1': null,
            '0.5.0': <String, Object?>{'name': '@deepseek-ai/dsh'},
          },
        }),
      );
      expect(await _catalog(transport).check('0.3.0-rc.3'), isNull);
    });

    test('当前为稳定版时只跟随稳定版，不自动转 rc', () async {
      final transport = _FakeTransport.body(
        _packument(<Map<String, Object?>>[
          _manifest('0.2.2'),
          _manifest('0.3.0-rc.4'),
        ]),
      );
      expect(await _catalog(transport).check('0.2.2'), isNull);

      final withStable = _FakeTransport.body(
        _packument(<Map<String, Object?>>[
          _manifest('0.2.2'),
          _manifest('0.3.0-rc.4'),
          _manifest('0.3.0'),
        ], distTags: <String, Object?>{
          'latest': '0.3.0',
          'next': '0.3.0-rc.4',
        }),
      );
      final package = await _catalog(withStable).check('0.2.2');
      expect(package, isNotNull);
      expect(package!.version, '0.3.0');
      expect(package.integrity, isNot(_rc4Integrity));

      expect(await _catalog(withStable).check('0.3.0'), isNull);
    });

    test('当前为 rc 时可升级到同数字三段的稳定版', () async {
      final transport = _FakeTransport.body(
        _packument(<Map<String, Object?>>[
          _manifest('0.3.0-rc.3'),
          _manifest('0.3.0'),
          _manifest('0.3.1-rc.1'),
        ], distTags: <String, Object?>{'latest': '0.3.1-rc.1'}),
      );
      final package = await _catalog(transport).check('0.3.0-rc.3');
      expect(package, isNotNull);
      // 0.3.1-rc.1 数值更高（rc 可跟随更高 rc），因此选它。
      expect(package!.version, '0.3.1-rc.1');

      final stableOnly = _FakeTransport.body(
        _packument(<Map<String, Object?>>[
          _manifest('0.3.0-rc.3'),
          _manifest('0.3.0'),
        ], distTags: <String, Object?>{'latest': '0.3.0'}),
      );
      final stable = await _catalog(stableOnly).check('0.3.0-rc.3');
      expect(stable!.version, '0.3.0');
      expect(await _catalog(stableOnly).check('0.3.0'), isNull);
    });

    test('最高候选不兼容时跳过并回退到更低的兼容版本', () async {
      final cases = <String, Map<String, Object?>>{
        'Node 不兼容': _manifest(
          '0.3.0-rc.4',
          engines: <String, Object?>{'node': '>=26.0.0'},
        ),
        'deprecated': _manifest('0.3.0-rc.4', deprecated: 'broken build'),
        'license 非 MIT': _manifest('0.3.0-rc.4', license: 'Apache-2.0'),
        '未知依赖': _manifest(
          '0.3.0-rc.4',
          dependencies: <String, Object?>{
            ..._dependencies('0.3.0-rc.4'),
            'left-pad': '^1.3.0',
          },
        ),
        'integrity 非规范': _manifest(
          '0.3.0-rc.4',
          dist: _dist('0.3.0-rc.4', integrity: 'sha512-${'A' * 86}='),
        ),
        'tarball 非官方': _manifest(
          '0.3.0-rc.4',
          dist: _dist(
            '0.3.0-rc.4',
            tarball: 'https://evil.example/@deepseek-ai/dsh/-/dsh-0.3.0-rc.4.tgz',
          ),
        ),
      };
      for (final entry in cases.entries) {
        final transport = _FakeTransport.body(
          _packument(<Map<String, Object?>>[
            _manifest('0.3.0-rc.3'),
            entry.value,
          ]),
        );
        final package = await _catalog(transport).check('0.3.0-rc.2');
        expect(package, isNotNull, reason: entry.key);
        expect(package!.version, '0.3.0-rc.3', reason: entry.key);
      }
    });

    test('更高版本不合法不影响更高但合法的候选', () async {
      final transport = _FakeTransport.body(
        _packument(<Map<String, Object?>>[
          _manifest('0.3.0-rc.3', license: 'GPL-3.0'),
          _manifest('0.3.0-rc.4'),
        ]),
      );
      final package = await _catalog(transport).check('0.3.0-rc.2');
      expect(package!.version, '0.3.0-rc.4');
    });

    test('当前版本非规范 stable/rc 抛 FormatException 且不发请求', () async {
      final invalid = <String>[
        '',
        '0.3',
        '0.3.0.0',
        'v0.3.0',
        '0.3.0rc3',
        '0.3.0-rc',
        '0.3.0-rc.03',
        '0.3.0-rc.3.1',
        '0.3.0-rc.3-alpha',
        '0.4.0-alpha.1',
        '0.4.0-beta.1',
        '0.3.0+build.1',
        '00.3.0',
        '0.3.0 ',
        ' 0.3.0',
        '0.3.0\n',
      ];
      for (final version in invalid) {
        final transport = _FakeTransport.body('{}');
        await expectLater(
          _catalog(transport).check(version),
          throwsFormatException,
          reason: '"$version"',
        );
        expect(transport.requests, isEmpty, reason: '"$version"');
      }
    });
  });

  group('AndroidDshCatalog 源错误与上限', () {
    test('非 JSON / 非对象 / name 不符 / versions 非对象 抛源异常', () async {
      final bodies = <String>[
        'not json',
        '[]',
        '"text"',
        jsonEncode(<String, Object?>{'name': '@other/dsh', 'versions': <String, Object?>{}}),
        jsonEncode(<String, Object?>{'name': '@deepseek-ai/dsh', 'versions': <Object?>[]}),
        jsonEncode(<String, Object?>{'name': '@deepseek-ai/dsh'}),
      ];
      for (final body in bodies) {
        final transport = _FakeTransport.body(body);
        await expectLater(
          _catalog(transport).check('0.3.0-rc.3'),
          _throwsCatalogError,
          reason: body,
        );
      }
    });

    test('transport 抛出的任意异常被包装，源异常原样重抛', () async {
      final wrapped = _FakeTransport.error(StateError('boom'));
      await expectLater(
        _catalog(wrapped).check('0.3.0-rc.3'),
        _throwsCatalogError,
      );

      final direct = _FakeTransport.error(
        AndroidDshCatalogException('already typed'),
      );
      await expectLater(
        _catalog(direct).check('0.3.0-rc.3'),
        throwsA(
          isA<AndroidDshCatalogException>()
              .having((e) => e.message, 'message', 'already typed'),
        ),
      );
    });

    test('transport 超时异常被转换为源异常', () async {
      final transport = _FakeTransport.error(
        TimeoutException('slow', const Duration(seconds: 1)),
      );
      await expectLater(
        _catalog(transport).check('0.3.0-rc.3'),
        throwsA(
          isA<AndroidDshCatalogException>()
              .having((e) => e.message, 'message', contains('timed out')),
        ),
      );
    });

    test('响应超过 maxMetadataBytes 时拒绝', () async {
      final body = _packument(<Map<String, Object?>>[
        _manifest('0.3.0-rc.3'),
        _manifest('0.3.0-rc.4'),
      ]);
      final transport = _FakeTransport.body(body);
      await expectLater(
        _catalog(transport, maxMetadataBytes: 64).check('0.3.0-rc.3'),
        _throwsCatalogError,
      );
    });

    test('总超时覆盖被注入 transport 的挂起请求', () async {
      final hold = Completer<String>();
      addTearDown(() {
        if (!hold.isCompleted) hold.complete('{}');
      });
      final transport = _FakeTransport((_) => hold.future);
      final stopwatch = Stopwatch()..start();
      await expectLater(
        _catalog(
          transport,
          timeout: const Duration(milliseconds: 120),
        ).check('0.3.0-rc.3'),
        throwsA(
          isA<AndroidDshCatalogException>()
              .having((e) => e.message, 'message', contains('timed out')),
        ),
      );
      stopwatch.stop();
      expect(stopwatch.elapsedMilliseconds, greaterThanOrEqualTo(80));
      expect(stopwatch.elapsedMilliseconds, lessThan(3000));
      expect(transport.requests.length, 1);
    });
  });

  group('AndroidDshCatalog.getVersion', () {
    test('请求 /@deepseek-ai%2Fdsh/<version> 并返回官方 0.3.0-rc.4 元数据', () async {
      final transport = _FakeTransport((uri) async {
        expect(
          uri.toString(),
          'https://registry.npmjs.org/@deepseek-ai%2Fdsh/0.3.0-rc.4',
        );
        return jsonEncode(_manifest('0.3.0-rc.4'));
      });
      final package = await _catalog(transport).getVersion('0.3.0-rc.4');
      expect(
        transport.requests.map((u) => u.toString()).toList(),
        <String>['https://registry.npmjs.org/@deepseek-ai%2Fdsh/0.3.0-rc.4'],
      );
      expect(package.version, '0.3.0-rc.4');
      expect(package.integrity, _rc4Integrity);
      expect(
        package.uri.toString(),
        'https://registry.npmjs.org/@deepseek-ai/dsh/-/dsh-0.3.0-rc.4.tgz',
      );
      expect(package.validate, returnsNormally);
    });

    test('versionMetadataUri 只接受规范 stable/rc', () {
      expect(
        AndroidDshCatalog.versionMetadataUri('0.3.0-rc.3').toString(),
        'https://registry.npmjs.org/@deepseek-ai%2Fdsh/0.3.0-rc.3',
      );
      expect(
        AndroidDshCatalog.versionMetadataUri('0.3.0').toString(),
        'https://registry.npmjs.org/@deepseek-ai%2Fdsh/0.3.0',
      );
      for (final bad in <String>[
        '0.4.0-alpha.1',
        '0.3.0rc3',
        '../0.3.0',
        '0.3.0?x=1',
        '',
      ]) {
        expect(
          () => AndroidDshCatalog.versionMetadataUri(bad),
          throwsFormatException,
          reason: bad,
        );
      }
    });

    test('版本号非规范抛 FormatException 且不发请求', () async {
      final transport = _FakeTransport.body('{}');
      for (final bad in <String>[
        '',
        '0.4.0-alpha.1',
        '0.3.0-rc.4/extra',
        'v0.3.0',
        '0.3.0rc4',
      ]) {
        await expectLater(
          _catalog(transport).getVersion(bad),
          throwsFormatException,
          reason: bad,
        );
      }
      expect(transport.requests, isEmpty);
    });

    test('getVersion 拒绝：license / deprecated / type / bin / exports', () async {
      final cases = <String, Map<String, Object?>>{
        'name 非官方': _manifest('0.3.0-rc.4', name: '@other/dsh'),
        'version 不一致': _manifest('0.3.0-rc.4', versionField: '0.3.0-rc.3'),
        'version 缺失': _manifest('0.3.0-rc.4', versionField: null),
        'license 非 MIT': _manifest('0.3.0-rc.4', license: 'BSD-3-Clause'),
        'license 缺失': _manifest('0.3.0-rc.4', license: null),
        'license 为对象': _manifest(
          '0.3.0-rc.4',
          license: <String, Object?>{'type': 'MIT'},
        ),
        'deprecated 字符串': _manifest('0.3.0-rc.4', deprecated: 'use 0.3.0'),
        'deprecated 布尔': _manifest('0.3.0-rc.4', deprecated: true),
        'deprecated 数字': _manifest('0.3.0-rc.4', deprecated: 1),
        'type 非 module': _manifest('0.3.0-rc.4', type: 'commonjs'),
        'type 缺失': _manifest('0.3.0-rc.4', type: null),
        'bin 缺失': _manifest('0.3.0-rc.4', bin: null),
        'bin 入口不同': _manifest(
          '0.3.0-rc.4',
          bin: <String, Object?>{'dsh': 'lib/main.js'},
        ),
        'bin 多余入口': _manifest(
          '0.3.0-rc.4',
          bin: <String, Object?>{'dsh': 'lib/bin.js', 'dsh2': 'lib/bin.js'},
        ),
        'bin 名称不同': _manifest(
          '0.3.0-rc.4',
          bin: <String, Object?>{'other': 'lib/bin.js'},
        ),
        'bin 字符串形式': _manifest('0.3.0-rc.4', bin: 'lib/bin.js'),
        'bin 非字符串值': _manifest(
          '0.3.0-rc.4',
          bin: <String, Object?>{'dsh': 1},
        ),
        'exports 缺失': _manifest('0.3.0-rc.4', exports: null),
        'exports 缺 profile-boot': _manifest(
          '0.3.0-rc.4',
          exports: <String, Object?>{
            './lib/*': './lib/*',
            './package.json': './package.json',
          },
        ),
        'exports profile-boot default 不同': _manifest(
          '0.3.0-rc.4',
          exports: <String, Object?>{
            './lib/*': './lib/*',
            './package.json': './package.json',
            './profile-boot': <String, Object?>{'default': './lib/other.js'},
          },
        ),
        'exports profile-boot 字符串形式': _manifest(
          '0.3.0-rc.4',
          exports: <String, Object?>{
            './lib/*': './lib/*',
            './package.json': './package.json',
            './profile-boot': './lib/profile-boot.js',
          },
        ),
        'exports ./lib/* 映射不同': _manifest(
          '0.3.0-rc.4',
          exports: <String, Object?>{
            './lib/*': './lib/other/*',
            './package.json': './package.json',
            './profile-boot': <String, Object?>{
              'default': './lib/profile-boot.js',
            },
          },
        ),
        'exports ./package.json 缺失': _manifest(
          '0.3.0-rc.4',
          exports: <String, Object?>{
            './lib/*': './lib/*',
            './profile-boot': <String, Object?>{
              'default': './lib/profile-boot.js',
            },
          },
        ),
      };
      for (final entry in cases.entries) {
        final transport = _FakeTransport.body(jsonEncode(entry.value));
        await expectLater(
          _catalog(transport).getVersion('0.3.0-rc.4'),
          _throwsCatalogError,
          reason: entry.key,
        );
      }
    });

    test('getVersion 拒绝：Node 兼容 / 平台限制 / dist / integrity', () async {
      final cases = <String, Map<String, Object?>>{
        'engines 缺失': _manifest('0.3.0-rc.4', engines: null),
        'engines.node 缺失': _manifest(
          '0.3.0-rc.4',
          engines: <String, Object?>{},
        ),
        'engines.node 非字符串': _manifest(
          '0.3.0-rc.4',
          engines: <String, Object?>{'node': 24},
        ),
        'engines.node 空串': _manifest(
          '0.3.0-rc.4',
          engines: <String, Object?>{'node': ''},
        ),
        'engines.node 25.x 不兼容': _manifest(
          '0.3.0-rc.4',
          engines: <String, Object?>{'node': '^25.0.0'},
        ),
        'engines.node 低于 24.22.3': _manifest(
          '0.3.0-rc.4',
          engines: <String, Object?>{'node': '>=24.22.0 <24.22.3'},
        ),
        'engines.node 26.13.0 不兼容': _manifest(
          '0.3.0-rc.4',
          engines: <String, Object?>{'node': '>=26.13.0 <26.13.1'},
        ),
        'engines.node 非法范围': _manifest(
          '0.3.0-rc.4',
          engines: <String, Object?>{'node': 'not-a-range'},
        ),
        'os 限制': _manifest('0.3.0-rc.4', os: <String>['linux']),
        'cpu 限制': _manifest('0.3.0-rc.4', cpu: <String>['x64']),
        'os 非数组': _manifest('0.3.0-rc.4', os: 'linux'),
        'dist 缺失': _manifest('0.3.0-rc.4', dist: null),
        'tarball http': _manifest(
          '0.3.0-rc.4',
          dist: _dist(
            '0.3.0-rc.4',
            tarball:
                'http://registry.npmjs.org/@deepseek-ai/dsh/-/dsh-0.3.0-rc.4.tgz',
          ),
        ),
        'tarball 非官方主机': _manifest(
          '0.3.0-rc.4',
          dist: _dist(
            '0.3.0-rc.4',
            tarball:
                'https://cdn.example/@deepseek-ai/dsh/-/dsh-0.3.0-rc.4.tgz',
          ),
        ),
        'tarball 带 query': _manifest(
          '0.3.0-rc.4',
          dist: _dist(
            '0.3.0-rc.4',
            tarball:
                'https://registry.npmjs.org/@deepseek-ai/dsh/-/dsh-0.3.0-rc.4.tgz?token=1',
          ),
        ),
        'tarball 带 fragment': _manifest(
          '0.3.0-rc.4',
          dist: _dist(
            '0.3.0-rc.4',
            tarball:
                'https://registry.npmjs.org/@deepseek-ai/dsh/-/dsh-0.3.0-rc.4.tgz#frag',
          ),
        ),
        'tarball 带 userinfo': _manifest(
          '0.3.0-rc.4',
          dist: _dist(
            '0.3.0-rc.4',
            tarball:
                'https://user:pass@registry.npmjs.org/@deepseek-ai/dsh/-/dsh-0.3.0-rc.4.tgz',
          ),
        ),
        'tarball 带显式端口': _manifest(
          '0.3.0-rc.4',
          dist: _dist(
            '0.3.0-rc.4',
            tarball:
                'https://registry.npmjs.org:443/@deepseek-ai/dsh/-/dsh-0.3.0-rc.4.tgz',
          ),
        ),
        'tarball 文件名不同': _manifest(
          '0.3.0-rc.4',
          dist: _dist(
            '0.3.0-rc.4',
            tarball:
                'https://registry.npmjs.org/@deepseek-ai/dsh/-/dsh-0.3.0-rc.3.tgz',
          ),
        ),
        'tarball 路径编码不同': _manifest(
          '0.3.0-rc.4',
          dist: _dist(
            '0.3.0-rc.4',
            tarball:
                'https://registry.npmjs.org/%40deepseek-ai/dsh/-/dsh-0.3.0-rc.4.tgz',
          ),
        ),
        'tarball 非字符串': _manifest(
          '0.3.0-rc.4',
          dist: _dist('0.3.0-rc.4', tarball: 123),
        ),
        'integrity 缺失': _manifest(
          '0.3.0-rc.4',
          dist: _dist('0.3.0-rc.4', integrity: null),
        ),
        'integrity 非字符串': _manifest(
          '0.3.0-rc.4',
          dist: _dist('0.3.0-rc.4', integrity: 1),
        ),
        'integrity sha1': _manifest(
          '0.3.0-rc.4',
          dist: _dist('0.3.0-rc.4', integrity: 'sha1-${'A' * 27}='),
        ),
        'integrity sha256': _manifest(
          '0.3.0-rc.4',
          dist: _dist(
            '0.3.0-rc.4',
            integrity: 'sha256-${base64.encode(List<int>.filled(32, 0))}',
          ),
        ),
        'integrity 长度错误': _manifest(
          '0.3.0-rc.4',
          dist: _dist('0.3.0-rc.4', integrity: 'sha512-${'A' * 86}='),
        ),
        'integrity 非规范 Base64': _manifest(
          '0.3.0-rc.4',
          dist: _dist('0.3.0-rc.4', integrity: 'sha512-${'A' * 85}B=='),
        ),
        'integrity 大写算法': _manifest(
          '0.3.0-rc.4',
          dist: _dist(
            '0.3.0-rc.4',
            integrity: 'SHA512-${_rc4Integrity.substring(7)}',
          ),
        ),
        'integrity 非法字符': _manifest(
          '0.3.0-rc.4',
          dist: _dist(
            '0.3.0-rc.4',
            integrity: 'sha512-${'A' * 84}!!==',
          ),
        ),
        'fileCount 0': _manifest(
          '0.3.0-rc.4',
          dist: _dist('0.3.0-rc.4', fileCount: 0),
        ),
        'fileCount 非整数': _manifest(
          '0.3.0-rc.4',
          dist: _dist('0.3.0-rc.4', fileCount: '843'),
        ),
        'unpackedSize 0': _manifest(
          '0.3.0-rc.4',
          dist: _dist('0.3.0-rc.4', unpackedSize: 0),
        ),
        'unpackedSize 非整数': _manifest(
          '0.3.0-rc.4',
          dist: _dist('0.3.0-rc.4', unpackedSize: 1.5),
        ),
      };
      for (final entry in cases.entries) {
        final transport = _FakeTransport.body(jsonEncode(entry.value));
        await expectLater(
          _catalog(transport).getVersion('0.3.0-rc.4'),
          _throwsCatalogError,
          reason: entry.key,
        );
      }
    });

    test('getVersion 拒绝：依赖闭包 / optionalDependencies / peerDependencies',
        () async {
      final base = _dependencies('0.3.0-rc.4');
      final cases = <String, Map<String, Object?>>{
        'dependencies 缺失': _manifest('0.3.0-rc.4', dependencies: null),
        'dependencies 为空': _manifest(
          '0.3.0-rc.4',
          dependencies: <String, Object?>{},
        ),
        'dependencies 非对象': _manifest(
          '0.3.0-rc.4',
          dependencies: <Object?>[],
        ),
        'dependencies 值非字符串': _manifest(
          '0.3.0-rc.4',
          dependencies: <String, Object?>{...base, 'js-yaml': 4},
        ),
        'dependencies 键为空': _manifest(
          '0.3.0-rc.4',
          dependencies: <String, Object?>{...base, '': '^1.0.0'},
        ),
        'dependencies 未知第三方依赖': _manifest(
          '0.3.0-rc.4',
          dependencies: <String, Object?>{...base, 'left-pad': '^1.3.0'},
        ),
        'dependencies 内部包用范围': _manifest(
          '0.3.0-rc.4',
          dependencies: <String, Object?>{
            ...base,
            '@deepseek-ai/dsh-base': '^0.3.0-rc.4',
          },
        ),
        'dependencies 内部包 pin 旧版本': _manifest(
          '0.3.0-rc.4',
          dependencies: <String, Object?>{
            ...base,
            '@deepseek-ai/dsh-base': '0.3.0-rc.3',
          },
        ),
        'dependencies js-yaml 闭包不满足': _manifest(
          '0.3.0-rc.4',
          dependencies: <String, Object?>{...base, 'js-yaml': '^5.0.0'},
        ),
        'dependencies commander 闭包不满足': _manifest(
          '0.3.0-rc.4',
          dependencies: <String, Object?>{...base, 'commander': '^16.0.0'},
        ),
        'dependencies cordis 闭包不满足': _manifest(
          '0.3.0-rc.4',
          dependencies: <String, Object?>{
            ...base,
            '@deepseek-ai/cordis': '~4.3.0',
          },
        ),
        'dependencies schemastery 闭包不满足': _manifest(
          '0.3.0-rc.4',
          dependencies: <String, Object?>{
            ...base,
            '@deepseek-ai/schemastery': '~3.21.0',
          },
        ),
        'dependencies 范围非法': _manifest(
          '0.3.0-rc.4',
          dependencies: <String, Object?>{...base, 'js-yaml': 'not-a-range'},
        ),
        'optionalDependencies 未知依赖': _manifest(
          '0.3.0-rc.4',
          optionalDependencies: <String, Object?>{'left-pad': '^1.3.0'},
        ),
        'optionalDependencies 内部包 pin 不一致': _manifest(
          '0.3.0-rc.4',
          optionalDependencies: <String, Object?>{
            '@deepseek-ai/dsh-extra': '0.3.0-rc.3',
          },
        ),
        'optionalDependencies 非对象': _manifest(
          '0.3.0-rc.4',
          optionalDependencies: <String>['js-yaml'],
        ),
        'peerDependencies 非空': _manifest(
          '0.3.0-rc.4',
          peerDependencies: <String, Object?>{'react': '^18.0.0'},
        ),
        'peerDependencies 非对象': _manifest(
          '0.3.0-rc.4',
          peerDependencies: 'react',
        ),
      };
      for (final entry in cases.entries) {
        final transport = _FakeTransport.body(jsonEncode(entry.value));
        await expectLater(
          _catalog(transport).getVersion('0.3.0-rc.4'),
          _throwsCatalogError,
          reason: entry.key,
        );
      }
    });

    test('getVersion 接受：空 deprecated / 空 os,cpu / 空 peer / optional 兼容依赖 / 旧 engines 范围',
        () async {
      final manifest = _manifest(
        '0.3.0-rc.4',
        deprecated: '',
        os: <String>[],
        cpu: <String>[],
        peerDependencies: <String, Object?>{},
        optionalDependencies: <String, Object?>{
          'js-yaml': '^4.3.2',
          '@deepseek-ai/dsh-extra': '0.3.0-rc.4',
        },
        dependencies: <String, Object?>{
          for (final name in _internalDependencies) name: '0.3.0-rc.4',
          'js-yaml': '^4.3.2',
        },
      );
      final transport = _FakeTransport.body(jsonEncode(manifest));
      final package = await _catalog(transport).getVersion('0.3.0-rc.4');
      expect(package.version, '0.3.0-rc.4');
      expect(package.dependencies.length, 91);
      expect(package.optionalDependencies, <String, String>{
        'js-yaml': '^4.3.2',
        '@deepseek-ai/dsh-extra': '0.3.0-rc.4',
      });

      final olderEngines = _FakeTransport.body(
        jsonEncode(_manifest(
          '0.3.0-rc.4',
          engines: <String, Object?>{'node': '>=24.9.0'},
        )),
      );
      expect(
        (await _catalog(olderEngines).getVersion('0.3.0-rc.4')).enginesNode,
        '>=24.9.0',
      );
    });

    test('getVersion 源错误：非 JSON / 非对象', () async {
      await expectLater(
        _catalog(_FakeTransport.body('not json')).getVersion('0.3.0-rc.4'),
        _throwsCatalogError,
      );
      await expectLater(
        _catalog(_FakeTransport.body('[]')).getVersion('0.3.0-rc.4'),
        _throwsCatalogError,
      );
    });
  });

  group('Node 版本与更新策略', () {
    test('内嵌 Node 24.24.0 满足 ^24.22.3 || >=26.13.1', () async {
      final transport = _FakeTransport.body(
        jsonEncode(_manifest('0.3.0-rc.4')),
      );
      final package = await _catalog(transport).getVersion('0.3.0-rc.4');
      expect(package.enginesNode, _enginesNode);
      expect(androidEmbeddedNodeVersion, '24.24.0');
    });

    test('Node 版本不满足时 getVersion 拒绝、check 返回 null', () async {
      final packument = _packument(<Map<String, Object?>>[
        _manifest('0.3.0-rc.3'),
        _manifest('0.3.0-rc.4'),
      ]);
      final manifest = jsonEncode(_manifest('0.3.0-rc.4'));
      final rejecting = <String>['24.22.2', '24.9.0', '25.0.0', '26.13.0'];
      for (final node in rejecting) {
        await expectLater(
          _catalog(_FakeTransport.body(manifest), nodeVersion: node)
              .getVersion('0.3.0-rc.4'),
          _throwsCatalogError,
          reason: node,
        );
        expect(
          await _catalog(_FakeTransport.body(packument), nodeVersion: node)
              .check('0.3.0-rc.3'),
          isNull,
          reason: node,
        );
      }
      final accepting = <String>['24.22.3', '24.24.0', '24.99.99', '26.13.1', '27.0.0'];
      for (final node in accepting) {
        final package = await _catalog(
          _FakeTransport.body(manifest),
          nodeVersion: node,
        ).getVersion('0.3.0-rc.4');
        expect(package.version, '0.3.0-rc.4', reason: node);
      }
    });

    test('自定义内置闭包版本决定兼容性', () async {
      final manifest = _manifest(
        '0.3.0-rc.4',
        dependencies: <String, Object?>{
          for (final name in _internalDependencies) name: '0.3.0-rc.4',
          'js-yaml': '^5.0.0',
        },
      );
      final transport = _FakeTransport.body(jsonEncode(manifest));
      await expectLater(
        _catalog(transport).getVersion('0.3.0-rc.4'),
        _throwsCatalogError,
      );
      final policy = AndroidDshUpdatePolicy(
        knownDependencyVersions: const <String, String>{'js-yaml': '5.1.0'},
      );
      final package = await _catalog(transport, policy: policy)
          .getVersion('0.3.0-rc.4');
      expect(package.dependencies['js-yaml'], '^5.0.0');
    });

    test('自定义入口策略', () async {
      final transport = _FakeTransport.body(
        jsonEncode(_manifest('0.3.0-rc.4')),
      );
      final policy = AndroidDshUpdatePolicy(
        knownDependencyVersions: const <String, String>{'js-yaml': '4.3.2'},
        binEntry: 'lib/other.js',
      );
      await expectLater(
        _catalog(transport, policy: policy).getVersion('0.3.0-rc.4'),
        _throwsCatalogError,
      );
    });

    test('默认策略闭包与官方 0.3.0-rc.4 第三方依赖一致', () {
      expect(
        AndroidDshUpdatePolicy.known.knownDependencyVersions.keys.toSet(),
        _thirdPartyDependencies.keys.toSet(),
      );
      expect(AndroidDshUpdatePolicy.known.binName, 'dsh');
      expect(AndroidDshUpdatePolicy.known.binEntry, 'lib/bin.js');
      expect(
        AndroidDshUpdatePolicy.known.profileBootEntry,
        './lib/profile-boot.js',
      );
    });

    test('构造参数校验', () {
      expect(
        () => AndroidDshCatalog(timeout: Duration.zero),
        throwsArgumentError,
      );
      expect(
        () => AndroidDshCatalog(timeout: const Duration(milliseconds: -1)),
        throwsArgumentError,
      );
      expect(
        () => AndroidDshCatalog(maxMetadataBytes: 0),
        throwsArgumentError,
      );
      expect(
        () => AndroidDshCatalog(nodeVersion: '24.24'),
        throwsArgumentError,
      );
      expect(
        () => AndroidDshCatalog(nodeVersion: '24.24.0-rc.1'),
        throwsArgumentError,
      );
      expect(
        () => AndroidDshUpdatePolicy(
          knownDependencyVersions: const <String, String>{},
        ),
        throwsArgumentError,
      );
      expect(
        () => AndroidDshUpdatePolicy(
          knownDependencyVersions: const <String, String>{'js-yaml': '^4.3.2'},
        ),
        throwsArgumentError,
      );
      expect(
        () => AndroidDshUpdatePolicy(
          knownDependencyVersions: const <String, String>{' js-yaml': '4.3.2'},
        ),
        throwsArgumentError,
      );
    });
  });

  group('AndroidDshPackage 校验方法', () {
    test('computeIntegrity 计算真实 SHA-512 SRI（空内容标准向量）', () {
      expect(
        AndroidDshPackage.computeIntegrity(const <int>[]),
        'sha512-z4PhNX7vuL3xVChQ1m2AB9Yg5AULVxXcg/SpIdNs6c5H0NE8XYXysP+DGNKHfuwvY7kxvUdBeoGlODJ6+SfaPg==',
      );
      expect(
        AndroidDshPackage.isValidIntegrity(
          AndroidDshPackage.computeIntegrity(utf8.encode('dsh')),
        ),
        isTrue,
      );
      expect(AndroidDshPackage.integrityAlgorithm, 'sha512');
      expect(AndroidDshPackage.integrityDigestLengthBytes, 64);
    });

    test('isValidIntegrity 只接受规范 sha512（88 字符 Base64，64 字节摘要）', () {
      expect(AndroidDshPackage.isValidIntegrity(_rc3Integrity), isTrue);
      expect(AndroidDshPackage.isValidIntegrity(_rc4Integrity), isTrue);
      expect(_rc4Integrity.length, 95);

      final valid = _rc4Integrity.substring('sha512-'.length);
      final invalid = <String>[
        '',
        'sha512-',
        'sha512-${'A' * 86}',
        'sha512-${'A' * 86}=',
        'sha512-${'A' * 86}===',
        'sha512-${'A' * 85}',
        'sha512-${'A' * 85}B==', // 非规范填充位
        'sha512-${'A' * 84}!!==',
        'SHA512-$valid',
        'sha1-${'A' * 27}=',
        'sha256-${base64.encode(List<int>.filled(32, 0))}',
        'sha512-${valid.substring(0, valid.length - 1)}',
        'sha512-$valid=',
        'sha512-${valid.replaceFirst('o', '!')}',
        ' $valid',
        '$valid ',
      ];
      for (final value in invalid) {
        expect(
          AndroidDshPackage.isValidIntegrity(value),
          isFalse,
          reason: value,
        );
      }
    });

    test('verifyTarballBytes 校验真实 tarball 字节；篡改或空内容抛完整性异常',
        () async {
      final bytes = utf8.encode('fixture tarball payload for sha512 integrity');
      final integrity = AndroidDshPackage.computeIntegrity(bytes);
      final manifest = _manifest(
        '0.3.0-rc.4',
        dist: _dist('0.3.0-rc.4', integrity: integrity),
      );
      final transport = _FakeTransport.body(jsonEncode(manifest));
      final package = await _catalog(transport).getVersion('0.3.0-rc.4');

      expect(package.integrity, integrity);
      expect(() => package.verifyTarballBytes(bytes), returnsNormally);
      expect(
        () => package.verifyTarballBytes(<int>[...bytes, 0]),
        _throwsIntegrityError,
      );
      expect(
        () => package.verifyTarballBytes(const <int>[]),
        _throwsIntegrityError,
      );
      final flipped = List<int>.of(bytes);
      flipped[0] ^= 0x01;
      expect(() => package.verifyTarballBytes(flipped), _throwsIntegrityError);
    });

    test('verifyTarballBytes 对非规范 integrity 抛完整性异常', () {
      final package = _package(
        integrity: 'sha256-${base64.encode(List<int>.filled(32, 0))}',
      );
      expect(
        () => package.verifyTarballBytes(utf8.encode('x')),
        _throwsIntegrityError,
      );
    });

    test('validate 接受合法字段', () {
      expect(
        _package(
          unpackedSize: 10885572,
          fileCount: 843,
          metadata: const <String, Object?>{'name': '@deepseek-ai/dsh'},
        ).validate,
        returnsNormally,
      );
    });

    test('validate 拒绝不合法字段', () {
      final invalid = <String, AndroidDshPackage Function()>{
        'version alpha': () => _package(version: '0.4.0-alpha.1'),
        'version 非规范': () => _package(version: '0.3.0rc4'),
        'uri 非官方主机': () => _package(
              uri: Uri.parse(
                'https://evil.example/@deepseek-ai/dsh/-/dsh-0.3.0-rc.4.tgz',
              ),
            ),
        'uri 带 query': () => _package(
              uri: Uri.parse(
                'https://registry.npmjs.org/@deepseek-ai/dsh/-/dsh-0.3.0-rc.4.tgz?x=1',
              ),
            ),
        'uri 版本不匹配': () => _package(
              version: '0.3.0',
              uri: Uri.parse(
                'https://registry.npmjs.org/@deepseek-ai/dsh/-/dsh-0.3.0-rc.4.tgz',
              ),
            ),
        'integrity 非 sha512': () => _package(
              integrity: 'sha256-${base64.encode(List<int>.filled(32, 0))}',
            ),
        'dependencies 为空': () => _package(
              dependencies: const <String, String>{},
            ),
        'bin 为空': () => _package(bin: const <String, String>{}),
        '依赖值为空': () => _package(
              dependencies: const <String, String>{'js-yaml': ''},
            ),
        'enginesNode 为空': () => _package(enginesNode: ''),
        'unpackedSize 非正': () => _package(unpackedSize: 0),
        'fileCount 非正': () => _package(fileCount: -1),
      };
      for (final entry in invalid.entries) {
        expect(entry.value().validate, throwsFormatException,
            reason: entry.key);
      }
    });

    test('包元数据与依赖映射不可变', () async {
      final transport = _FakeTransport.body(
        jsonEncode(_manifest('0.3.0-rc.4')),
      );
      final package = await _catalog(transport).getVersion('0.3.0-rc.4');
      expect(
        () => package.dependencies['js-yaml'] = '^9.0.0',
        throwsUnsupportedError,
      );
      expect(
        () => package.bin['dsh'] = 'evil.js',
        throwsUnsupportedError,
      );
      expect(
        () => package.metadata['license'] = 'GPL',
        throwsUnsupportedError,
      );
      expect(package.metadata['dist'], isA<Map<Object?, Object?>>());
    });
  });

  group('HttpAndroidDshMetadataTransport', () {
    HttpAndroidDshMetadataTransport loopbackTransport({
      Duration timeout = const Duration(seconds: 5),
      int maxBytes = 4096,
      int maxRetries = 2,
    }) =>
        HttpAndroidDshMetadataTransport(
          timeout: timeout,
          maxBytes: maxBytes,
          maxRetries: maxRetries,
          allowedHosts: const <String>{'127.0.0.1'},
          allowedSchemes: const <String>{'http'},
          allowNonDefaultPort: true,
        );

    Future<void> destroyMidResponse(HttpRequest request) async {
      final socket = await request.response.detachSocket(writeHeaders: false);
      socket.add(utf8.encode(
        'HTTP/1.1 200 OK\r\n'
        'Content-Type: application/json\r\n'
        'Content-Length: 100\r\n'
        '\r\n'
        '{"ok":',
      ));
      await socket.flush();
      socket.destroy();
    }

    Future<HttpServer> startServer(
      Future<void> Function(HttpRequest request) handler,
    ) async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        try {
          await handler(request);
        } catch (_) {
          // 客户端中止测试连接时忽略写回错误。
        }
      }, onError: (_) {});
      return server;
    }

    Uri loopbackUri(HttpServer server, {String? version}) => Uri.parse(
          'http://127.0.0.1:${server.port}/@deepseek-ai%2Fdsh'
          '${version == null ? '' : '/$version'}',
        );

    test('默认构造为官方主机 / https / 默认端口与上限', () {
      final transport = HttpAndroidDshMetadataTransport();
      expect(transport.allowedHosts, <String>{'registry.npmjs.org'});
      expect(transport.allowedSchemes, <String>{'https'});
      expect(transport.allowNonDefaultPort, isFalse);
      expect(transport.timeout, const Duration(seconds: 20));
      expect(transport.maxBytes, 4 * 1024 * 1024);
      expect(transport.maxRetries, 2);
      expect(HttpAndroidDshMetadataTransport.userAgent,
          'legado-cross-android-dsh-catalog');
    });

    test('构造参数校验', () {
      expect(
        () => HttpAndroidDshMetadataTransport(timeout: Duration.zero),
        throwsArgumentError,
      );
      expect(
        () => HttpAndroidDshMetadataTransport(maxBytes: 0),
        throwsArgumentError,
      );
      expect(
        () => HttpAndroidDshMetadataTransport(
          allowedHosts: const <String>{},
        ),
        throwsArgumentError,
      );
      expect(
        () => HttpAndroidDshMetadataTransport(
          allowedSchemes: const <String>{'ftp'},
        ),
        throwsArgumentError,
      );
      expect(
        () => HttpAndroidDshMetadataTransport(
          allowedSchemes: const <String>{},
        ),
        throwsArgumentError,
      );
      expect(
        () => HttpAndroidDshMetadataTransport(maxRetries: -1),
        throwsArgumentError,
      );
      expect(
        () => HttpAndroidDshMetadataTransport(maxRetries: 3),
        throwsArgumentError,
      );
    });

    test('默认 transport 在联网前拒绝非官方目标', () async {
      final transport = HttpAndroidDshMetadataTransport();
      final targets = <String>[
        '/@deepseek-ai%2Fdsh',
        'http://registry.npmjs.org/@deepseek-ai%2Fdsh',
        'https://evil.example/@deepseek-ai%2Fdsh',
        'https://registry.npmjs.org:8443/@deepseek-ai%2Fdsh',
        'https://user:pass@registry.npmjs.org/@deepseek-ai%2Fdsh',
        'https://registry.npmjs.org/@deepseek-ai%2Fdsh?x=1',
        'https://registry.npmjs.org/@deepseek-ai%2Fdsh#frag',
        'https://registry.npmjs.org/x',
        'https://registry.npmjs.org/@deepseek-ai%2Fdsh/',
        'https://registry.npmjs.org/@deepseek-ai%2Fdsh/0.4.0-alpha.1',
        'https://registry.npmjs.org/@deepseek-ai%2Fdsh/0.3.0-rc.4/extra',
        'https://registry.npmjs.org/@deepseek-ai%2Fdsh/0.3.0rc4',
        'https://registry.npmjs.org/@deepseek-ai%2Fdsh/..%2F..%2Fetc',
        'https://registry.npmjs.org/@deepseek-ai/dsh',
        'https://registry.npmjs.org/@deepseek-ai%2Fdsh/0.3.0-rc.4?x=1',
      ];
      for (final target in targets) {
        await expectLater(
          transport.fetch(Uri.parse(target)),
          _throwsCatalogError,
          reason: target,
        );
      }
    });

    test('默认 transport 在联网前拒绝非法子包目标', () async {
      final transport = HttpAndroidDshMetadataTransport();
      final longName = 'a' * 198;
      final targets = <String>[
        'https://registry.npmjs.org/@deepseek-ai%2Fdsh-/0.3.0-rc.4',
        'https://registry.npmjs.org/@deepseek-ai%2Fdsh-Headless/0.3.0-rc.4',
        'https://registry.npmjs.org/@deepseek-ai%2Fdsh-headless',
        'https://registry.npmjs.org/@deepseek-ai%2Fdsh-headless/',
        'https://registry.npmjs.org/@deepseek-ai%2Fdsh-headless/0.3.0-rc.4/extra',
        'https://registry.npmjs.org/@deepseek-ai%2Fdsh-headless/0.4.0-alpha.1',
        'https://registry.npmjs.org/@deepseek-ai%2Fdsh-headless/0.3.0rc4',
        'https://registry.npmjs.org/@deepseek-ai%2Fdsh-headless/../0.3.0',
        'https://registry.npmjs.org/@deepseek-ai%2Fdsh-a%2Fb/0.3.0',
        'https://registry.npmjs.org/@deepseek-ai%2Fdsh-.hidden/0.3.0',
        'https://registry.npmjs.org/@deepseek-ai%2Fdsh-trailing./0.3.0',
        'https://registry.npmjs.org/@deepseek-ai%2Fdsh-a..b/0.3.0',
        'https://registry.npmjs.org/@deepseek-ai%2Fdsh-$longName/0.3.0',
        'https://registry.npmjs.org/@deepseek-ai%2Fdsh-headless/0.3.0-rc.4?x=1',
        'https://registry.npmjs.org/@deepseek-ai%2Fdsh-headless/0.3.0-rc.4#frag',
        'https://user:pass@registry.npmjs.org/@deepseek-ai%2Fdsh-headless/0.3.0-rc.4',
        'http://registry.npmjs.org/@deepseek-ai%2Fdsh-headless/0.3.0-rc.4',
        'https://evil.example/@deepseek-ai%2Fdsh-headless/0.3.0-rc.4',
        'https://registry.npmjs.org:8443/@deepseek-ai%2Fdsh-headless/0.3.0-rc.4',
        'https://registry.npmjs.org/@deepseek-ai%2Fdsh-headless%2Fextra/0.3.0',
      ];
      for (final target in targets) {
        await expectLater(
          transport.fetch(Uri.parse(target)),
          _throwsCatalogError,
          reason: target,
        );
      }
    });

    test('真实 transport 读取回环服务器上的子包元数据路径', () async {
      String? rawPath;
      HttpHeaders? captured;
      final server = await startServer((request) async {
        rawPath = request.uri.path;
        captured = request.headers;
        request.response.headers.contentType = ContentType.json;
        request.response.write('{"name":"@deepseek-ai/dsh-headless"}');
        await request.response.close();
      });
      final text = await loopbackTransport().fetch(
        Uri.parse(
          'http://127.0.0.1:${server.port}'
          '/@deepseek-ai%2Fdsh-headless/0.3.0-rc.4',
        ),
      );
      expect(text, '{"name":"@deepseek-ai/dsh-headless"}');
      expect(rawPath, '/@deepseek-ai%2Fdsh-headless/0.3.0-rc.4');
      expect(captured!.value(HttpHeaders.authorizationHeader), isNull);
      expect(captured!.value(HttpHeaders.cookieHeader), isNull);
    });

    test('真实 transport 仅对合法子包路径发起请求（注入 fake HttpClient）', () async {
      final requested = <Uri>[];
      var factoryCalls = 0;
      final transport = HttpAndroidDshMetadataTransport(
        clientFactory: () {
          factoryCalls++;
          return _FakeHttpClient((uri) async {
            requested.add(uri);
            return _FakeHttpClientRequest(
              uri,
              _FakeHttpClientResponse(
                statusCode: HttpStatus.ok,
                contentLength: 2,
                body: utf8.encode('{}'),
              ),
            );
          });
        },
      );
      final boundaryName = 'a' * 197;
      final valid = <String>[
        'https://registry.npmjs.org/@deepseek-ai%2Fdsh/0.3.0-rc.4',
        'https://registry.npmjs.org/@deepseek-ai%2Fdsh-headless/0.3.0-rc.4',
        'https://registry.npmjs.org/@deepseek-ai%2Fdsh-base/0.3.0',
        'https://registry.npmjs.org/@deepseek-ai%2Fdsh-tool_fs.2/1.2.3-rc.0',
        'https://registry.npmjs.org/@deepseek-ai%2Fdsh-$boundaryName/0.3.0',
      ];
      for (final target in valid) {
        final text = await transport.fetch(Uri.parse(target));
        expect(text, '{}', reason: target);
      }
      expect(requested.map((uri) => uri.toString()).toList(), valid);
      expect(factoryCalls, valid.length);

      final invalid = <String>[
        'https://registry.npmjs.org/@deepseek-ai%2Fdsh-Headless/0.3.0-rc.4',
        'https://registry.npmjs.org/@deepseek-ai%2Fdsh-headless/0.4.0-alpha.1',
        'https://registry.npmjs.org/@deepseek-ai%2Fdsh-headless/0.3.0-rc.4?x=1',
        'https://registry.npmjs.org/@deepseek-ai%2Fdsh-headless/0.3.0-rc.4#frag',
        'https://user:pass@registry.npmjs.org/@deepseek-ai%2Fdsh-headless/0.3.0-rc.4',
        'https://evil.example/@deepseek-ai%2Fdsh-headless/0.3.0-rc.4',
        'https://registry.npmjs.org:8443/@deepseek-ai%2Fdsh-headless/0.3.0-rc.4',
        'https://registry.npmjs.org/@deepseek-ai%2Fdsh-headless/0.3.0-rc.4/extra',
      ];
      for (final target in invalid) {
        await expectLater(
          transport.fetch(Uri.parse(target)),
          _throwsCatalogError,
          reason: target,
        );
      }
      expect(factoryCalls, valid.length);
      expect(requested, hasLength(valid.length));
    });

    test('生产元数据请求保持 HTTP/1.1 持久连接，不发送 Connection: close', () async {
      final requests = <_FakeHttpClientRequest>[];
      final client = _FakeHttpClient((uri) async {
        final request = _FakeHttpClientRequest(
          uri,
          _FakeHttpClientResponse(
            statusCode: HttpStatus.ok,
            contentLength: 2,
            body: utf8.encode('{}'),
          ),
        );
        requests.add(request);
        return request;
      });
      final transport = HttpAndroidDshMetadataTransport(
        clientFactory: () => client,
      );
      final text = await transport.fetch(
        Uri.parse('https://registry.npmjs.org/@deepseek-ai%2Fdsh'),
      );
      expect(text, '{}');
      final request = requests.single;
      expect(
        request.persistentConnection,
        isTrue,
        reason: '大响应在 Connection: close 下会被提前断开',
      );
      final headers = (request.headers as _FakeHttpHeaders).values;
      expect(headers['connection'], isNull);
      expect(request.followRedirects, isFalse);
      expect(request.maxRedirects, 0);
      expect(headers['accept'], 'application/json');
      expect(headers['user-agent'], 'legado-cross-android-dsh-catalog');
      expect(client.closeForce, isNotEmpty);
      expect(client.closeForce, everyElement(isTrue));
    });

    test('成功读取元数据，保留 %2F 路径且不携带任何密钥/凭据头', () async {
      HttpHeaders? captured;
      String? rawPath;
      final server = await startServer((request) async {
        captured = request.headers;
        rawPath = request.uri.path;
        request.response.headers.contentType = ContentType.json;
        request.response.write('{"ok":true}');
        await request.response.close();
      });
      final text = await loopbackTransport().fetch(loopbackUri(server));
      expect(text, '{"ok":true}');
      expect(rawPath, '/@deepseek-ai%2Fdsh');
      final headers = captured!;
      expect(headers.value(HttpHeaders.authorizationHeader), isNull);
      expect(headers.value(HttpHeaders.cookieHeader), isNull);
      expect(headers.value('x-api-key'), isNull);
      expect(
        headers.value(HttpHeaders.userAgentHeader),
        'legado-cross-android-dsh-catalog',
      );
      expect(headers.value(HttpHeaders.acceptHeader), 'application/json');
      final headerNames = <String>[];
      headers.forEach((name, values) => headerNames.add(name.toLowerCase()));
      for (final lower in headerNames) {
        expect(lower, isNot(contains('auth')));
        expect(lower, isNot(contains('token')));
        expect(lower, isNot(contains('key')));
      }

      final versionText = await loopbackTransport().fetch(
        loopbackUri(server, version: '0.3.0-rc.4'),
      );
      expect(versionText, '{"ok":true}');
      expect(rawPath, '/@deepseek-ai%2Fdsh/0.3.0-rc.4');
    });

    test('任何 3xx 重定向都直接失败且不跟随', () async {
      final targets = <int>[
        HttpStatus.movedPermanently,
        HttpStatus.found,
        HttpStatus.seeOther,
        HttpStatus.temporaryRedirect,
        HttpStatus.permanentRedirect,
        HttpStatus.multipleChoices,
        HttpStatus.notModified,
      ];
      for (final status in targets) {
        var hits = 0;
        final server = await startServer((request) async {
          hits++;
          request.response.statusCode = status;
          request.response.headers.set(
            HttpHeaders.locationHeader,
            '/@deepseek-ai%2Fdsh/0.0.1-rc.1',
          );
          await request.response.close();
        });
        await expectLater(
          loopbackTransport().fetch(loopbackUri(server)),
          _throwsCatalogError,
          reason: '$status',
        );
        expect(hits, 1, reason: '$status');
      }
    });

    test('非 200 状态与非法 UTF-8 抛源异常', () async {
      for (final status in <int>[HttpStatus.notFound, HttpStatus.internalServerError]) {
        final server = await startServer((request) async {
          request.response.statusCode = status;
          request.response.write('error');
          await request.response.close();
        });
        await expectLater(
          loopbackTransport().fetch(loopbackUri(server)),
          _throwsCatalogError,
          reason: '$status',
        );
      }

      final badUtf8 = await startServer((request) async {
        request.response.add(<int>[0xff, 0xfe, 0xfd]);
        await request.response.close();
      });
      await expectLater(
        loopbackTransport().fetch(loopbackUri(badUtf8)),
        _throwsCatalogError,
      );
    });

    test('响应字节上限：分块与声明长度均中止，后续请求不受影响', () async {
      final server = await startServer((request) async {
        final path = request.uri.path;
        if (path.endsWith('/0.0.1-rc.1')) {
          request.response.add(List<int>.filled(256, 0x61));
        } else if (path.endsWith('/0.0.1-rc.2')) {
          request.response.contentLength = 256;
          request.response.add(List<int>.filled(256, 0x61));
        } else {
          request.response.write('ok');
        }
        await request.response.close();
      });
      final transport = loopbackTransport(maxBytes: 32);
      await expectLater(
        transport.fetch(loopbackUri(server, version: '0.0.1-rc.1')),
        _throwsCatalogError,
      );
      await expectLater(
        transport.fetch(loopbackUri(server, version: '0.0.1-rc.2')),
        _throwsCatalogError,
      );
      final text = await transport.fetch(loopbackUri(server));
      expect(text, 'ok');
    });

    test('瞬时断连后重试成功，按 150ms 退避', () async {
      var hits = 0;
      final server = await startServer((request) async {
        hits++;
        if (hits == 1) {
          await destroyMidResponse(request);
          return;
        }
        request.response.headers.contentType = ContentType.json;
        request.response.write('{"ok":true}');
        await request.response.close();
      });
      final stopwatch = Stopwatch()..start();
      final text = await loopbackTransport().fetch(loopbackUri(server));
      stopwatch.stop();
      expect(text, '{"ok":true}');
      expect(hits, 2);
      expect(stopwatch.elapsedMilliseconds, greaterThanOrEqualTo(120));
      expect(stopwatch.elapsedMilliseconds, lessThan(3000));
    });

    test('握手期间连接被切断按既有退避重试后成功', () async {
      var hits = 0;
      final transport = HttpAndroidDshMetadataTransport(
        clientFactory: () => _FakeHttpClient((uri) async {
          hits++;
          if (hits == 1) {
            throw const HandshakeException(
              'Connection terminated during handshake',
            );
          }
          return _FakeHttpClientRequest(
            uri,
            _FakeHttpClientResponse(
              statusCode: HttpStatus.ok,
              contentLength: 2,
              body: utf8.encode('{}'),
            ),
          );
        }),
      );
      final stopwatch = Stopwatch()..start();
      final text = await transport.fetch(
        Uri.parse('https://registry.npmjs.org/@deepseek-ai%2Fdsh'),
      );
      stopwatch.stop();
      expect(text, '{}');
      expect(hits, 2);
      expect(
        stopwatch.elapsedMilliseconds,
        greaterThanOrEqualTo(120),
        reason: '重试必须沿用既有 150ms 退避',
      );
    });

    test('握手被切断连续发生最多重试两次后失败；maxRetries 0 关闭重试', () async {
      var hits = 0;
      final transport = HttpAndroidDshMetadataTransport(
        clientFactory: () => _FakeHttpClient((uri) async {
          hits++;
          throw const HandshakeException(
            'Connection terminated during handshake',
          );
        }),
      );
      await expectLater(
        transport.fetch(
          Uri.parse('https://registry.npmjs.org/@deepseek-ai%2Fdsh'),
        ),
        _throwsCatalogError,
      );
      expect(hits, 3);

      var noRetryHits = 0;
      final noRetryTransport = HttpAndroidDshMetadataTransport(
        maxRetries: 0,
        clientFactory: () => _FakeHttpClient((uri) async {
          noRetryHits++;
          throw const HandshakeException(
            'Connection terminated during handshake',
          );
        }),
      );
      await expectLater(
        noRetryTransport.fetch(
          Uri.parse('https://registry.npmjs.org/@deepseek-ai%2Fdsh'),
        ),
        _throwsCatalogError,
      );
      expect(noRetryHits, 1);
    });

    test('证书校验失败等 TLS 错误不重试', () async {
      final errors = <Object>[
        const CertificateException(
          'Handshake error in client: CERTIFICATE_VERIFY_FAILED: '
          'unable to get local issuer certificate',
        ),
        const HandshakeException(
          'Handshake error in client: CERTIFICATE_VERIFY_FAILED: '
          'unable to get local issuer certificate',
        ),
        TlsException('TLS renegotiation requested'),
      ];
      for (final error in errors) {
        var hits = 0;
        final transport = HttpAndroidDshMetadataTransport(
          clientFactory: () => _FakeHttpClient((uri) async {
            hits++;
            throw error;
          }),
        );
        await expectLater(
          transport.fetch(
            Uri.parse('https://registry.npmjs.org/@deepseek-ai%2Fdsh'),
          ),
          _throwsCatalogError,
          reason: '$error',
        );
        expect(hits, 1, reason: '证书/TLS 错误不得重试：$error');
      }
    });

    test('连续瞬时断连最多重试两次后失败；maxRetries 0 关闭重试', () async {
      var hits = 0;
      final server = await startServer((request) async {
        hits++;
        await destroyMidResponse(request);
      });
      await expectLater(
        loopbackTransport().fetch(loopbackUri(server)),
        _throwsCatalogError,
      );
      expect(hits, 3);

      var noRetryHits = 0;
      final noRetryServer = await startServer((request) async {
        noRetryHits++;
        await destroyMidResponse(request);
      });
      await expectLater(
        loopbackTransport(maxRetries: 0).fetch(loopbackUri(noRetryServer)),
        _throwsCatalogError,
      );
      expect(noRetryHits, 1);
    });

    test('非 200 等非瞬时错误不重试', () async {
      var hits = 0;
      final server = await startServer((request) async {
        hits++;
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
      });
      await expectLater(
        loopbackTransport().fetch(loopbackUri(server)),
        _throwsCatalogError,
      );
      expect(hits, 1);
    });

    test('总超时抛源异常且及时返回，不遗留后台请求', () async {
      final hold = Completer<void>();
      addTearDown(() {
        if (!hold.isCompleted) hold.complete();
      });
      var hits = 0;
      final server = await startServer((request) async {
        hits++;
        await hold.future;
        request.response.write('late');
        await request.response.close();
      });
      final stopwatch = Stopwatch()..start();
      await expectLater(
        loopbackTransport(timeout: const Duration(milliseconds: 150)).fetch(
          loopbackUri(server),
        ),
        _throwsCatalogError,
      );
      stopwatch.stop();
      expect(stopwatch.elapsedMilliseconds, lessThan(3000));
      expect(stopwatch.elapsedMilliseconds, greaterThanOrEqualTo(100));
      expect(hits, 1);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(hits, 1);
    });
  });

  group('公开元数据 smoke（默认跳过）', () {
    final enabled =
        Platform.environment['LEGADO_ANDROID_DSH_CATALOG_SMOKE'] == '1';

    // 公开 registry 在测试网络下可能瞬时断连；smoke 对源异常做有限重试，
    // 不改变默认 catalog 行为（默认仍为 2 次瞬时断连重试）。
    Future<T> retrySmoke<T>(
      Future<T> Function() action, {
      int attempts = 10,
    }) async {
      Object? lastError;
      for (var i = 0; i < attempts; i++) {
        try {
          return await action();
        } on AndroidDshCatalogException catch (error) {
          lastError = error;
          await Future<void>.delayed(const Duration(milliseconds: 300));
        }
      }
      throw StateError('smoke failed after $attempts attempts: $lastError');
    }

    test(
      '官方 @deepseek-ai/dsh 0.3.0-rc.3 / 0.3.0-rc.4 真实元数据',
      () async {
        final catalog = AndroidDshCatalog();
        final rc3 = await retrySmoke(() => catalog.getVersion('0.3.0-rc.3'));
        final rc4 = await retrySmoke(() => catalog.getVersion('0.3.0-rc.4'));

        expect(rc3.version, '0.3.0-rc.3');
        expect(rc3.integrity, _rc3Integrity);
        expect(rc3.enginesNode, _enginesNode);
        expect(rc3.bin, <String, String>{'dsh': 'lib/bin.js'});
        expect(rc3.dependencies.length, 98);
        expect(rc3.dependencies['@deepseek-ai/dsh-base'], '0.3.0-rc.3');
        expect(rc3.dependencies['js-yaml'], '^4.3.2');
        expect(rc3.unpackedSize, 10885572);
        expect(rc3.fileCount, 843);

        expect(rc4.version, '0.3.0-rc.4');
        expect(rc4.integrity, _rc4Integrity);
        expect(rc4.enginesNode, _enginesNode);
        expect(rc4.bin, <String, String>{'dsh': 'lib/bin.js'});
        expect(rc4.dependencies.length, 98);
        expect(rc4.dependencies['@deepseek-ai/dsh-base'], '0.3.0-rc.4');
        expect(rc4.dependencies['commander'], '^15.0.0');
        expect(rc4.metadata['license'], 'MIT');
        expect(rc4.unpackedSize, 10885572);
        expect(rc4.fileCount, 843);
        expect(rc4.optionalDependencies, isEmpty);
        expect(
          rc4.uri.toString(),
          'https://registry.npmjs.org/@deepseek-ai/dsh/-/dsh-0.3.0-rc.4.tgz',
        );

        final update = await retrySmoke(
          () => catalog.check('0.3.0-rc.3'),
          attempts: 12,
        );
        expect(update, isNotNull);
        expect(
          compareRuntimeVersions(update!.version, '0.3.0-rc.4'),
          greaterThanOrEqualTo(0),
        );
        expect(update.version, isNot(contains('alpha')));
        expect(update.metadata['license'], 'MIT');
        expect(update.bin, <String, String>{'dsh': 'lib/bin.js'});
      },
      timeout: const Timeout(Duration(minutes: 5)),
      skip: enabled
          ? false
          : '默认跳过：公开 npm 元数据 smoke 需设置 LEGADO_ANDROID_DSH_CATALOG_SMOKE=1',
    );

    test(
      '官方子包 @deepseek-ai/dsh-headless 0.3.0-rc.4 真实 HTTPS 元数据（真实 transport，仅元数据 GET）',
      () async {
        final transport = HttpAndroidDshMetadataTransport(
          timeout: const Duration(seconds: 30),
        );
        final uri = Uri.parse(
          'https://registry.npmjs.org/@deepseek-ai%2Fdsh-headless/0.3.0-rc.4',
        );
        final text = await retrySmoke(() => transport.fetch(uri));
        final decoded = jsonDecode(text) as Map<String, dynamic>;
        expect(decoded['name'], '@deepseek-ai/dsh-headless');
        expect(decoded['version'], '0.3.0-rc.4');
        expect(decoded['license'], 'MIT');
        final dist = decoded['dist'] as Map<String, dynamic>;
        final integrity = dist['integrity'] as String;
        expect(AndroidDshPackage.isValidIntegrity(integrity), isTrue);
        expect(
          dist['tarball'],
          'https://registry.npmjs.org/@deepseek-ai/dsh-headless/-/'
          'dsh-headless-0.3.0-rc.4.tgz',
        );
      },
      timeout: const Timeout(Duration(minutes: 2)),
      skip: enabled
          ? false
          : '默认跳过：公开 npm 元数据 smoke 需设置 LEGADO_ANDROID_DSH_CATALOG_SMOKE=1',
    );
  });
}

final class _FakeHttpClient implements HttpClient {
  _FakeHttpClient(this.onGetUrl);

  final Future<HttpClientRequest> Function(Uri uri) onGetUrl;

  @override
  Duration? connectionTimeout;

  @override
  Future<HttpClientRequest> getUrl(Uri url) => onGetUrl(url);

  final List<bool> closeForce = <bool>[];

  @override
  void close({bool force = false}) {
    closeForce.add(force);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FakeHttpClientRequest implements HttpClientRequest {
  _FakeHttpClientRequest(this.uri, this._response);

  @override
  final Uri uri;

  final HttpClientResponse _response;

  @override
  bool followRedirects = true;

  @override
  int maxRedirects = 5;

  @override
  bool persistentConnection = true;

  @override
  final HttpHeaders headers = _FakeHttpHeaders();

  @override
  Future<HttpClientResponse> close() async => _response;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FakeHttpHeaders implements HttpHeaders {
  final Map<String, Object> values = <String, Object>{};

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    values[name.toLowerCase()] = value;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FakeHttpClientResponse extends Stream<List<int>>
    implements HttpClientResponse {
  _FakeHttpClientResponse({
    required this.statusCode,
    required this.contentLength,
    required this.body,
  });

  @override
  final int statusCode;

  @override
  final int contentLength;

  @override
  bool get isRedirect => false;

  final List<int> body;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) =>
      Stream<List<int>>.fromIterable(<List<int>>[body]).listen(
        onData,
        onError: onError,
        onDone: onDone,
        cancelOnError: cancelOnError,
      );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
