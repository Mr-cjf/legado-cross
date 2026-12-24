import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/agent_host/android_dsh_catalog.dart';
import 'package:legado_cross/services/agent_host/android_dsh_lock.dart';
import 'package:legado_cross/services/agent_host/runtime_release_catalog.dart';

const Object _unset = Object();

const String _rc3 = '0.3.0-rc.3';
const String _rc4 = '0.3.0-rc.4';
const String _entry = 'lib/bin.js';
const String _enginesNode = '^24.22.3 || >=26.13.1';
const int _unpackedBytes = 10885572;

/// 官方 `@deepseek-ai/dsh@0.3.0-rc.3` 的 `dist.integrity`（2026-12-24 公开元数据）。
const String _rc3Integrity =
    'sha512-ASBp5S7iLwPiXq4F2ieQm7dxuXJllid2BcKgxkI2kkOUBIZBXbXblhIBP44Oes+Uq/j5189J6/nIPgcXTNPxUA==';

/// 官方 `@deepseek-ai/dsh@0.3.0-rc.4` 的 `dist.integrity`（2026-12-24 公开元数据）。
const String _rc4Integrity =
    'sha512-oFCpk2UMNSwwVECCq7HIbOD7zwg7z9CXkaDKXhUd00AdsE7fG6WFd4P32AN+qmO+uwvloK5QqHMReu1823p37Q==';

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

Map<String, String> _dependencies(String version) => <String, String>{
  for (final name in _internalDependencies) name: version,
  ..._thirdPartyDependencies,
};

RuntimeRelease _release(String version) => RuntimeRelease.androidNpm(
  version: version,
  integrity: version == _rc4 ? _rc4Integrity : _rc3Integrity,
  unpackedBytes: _unpackedBytes,
);

Map<String, dynamic> _packageEntry(
  String path,
  String name,
  String version, {
  String? integrity,
  String? uri,
}) {
  final unscoped = name.split('/').last;
  return <String, dynamic>{
    'path': path,
    'name': name,
    'version': version,
    'uri': uri ?? 'https://registry.npmjs.org/$name/-/$unscoped-$version.tgz',
    'integrity': integrity ?? _rc3Integrity,
  };
}

Map<String, Object?> _baseline({
  Object? version = _unset,
  Object? integrity = _unset,
  Object? unpackedBytes = _unset,
}) => <String, Object?>{
  'version': version == _unset ? _rc3 : version,
  'integrity': integrity == _unset ? _rc3Integrity : integrity,
  'unpackedBytes': unpackedBytes == _unset ? _unpackedBytes : unpackedBytes,
};

Map<String, dynamic> _lockJson({
  Object? schemaVersion = _unset,
  Object? nodeVersion = _unset,
  Object? baseline = _unset,
  Object? entry = _unset,
  Object? dependencies = _unset,
  Object? optionalDependencies = _unset,
  Object? packages = _unset,
  Map<String, Object?> extra = const <String, Object?>{},
}) {
  return <String, dynamic>{
    'schemaVersion': schemaVersion == _unset ? 1 : schemaVersion,
    'nodeVersion': nodeVersion == _unset ? '24.24.0' : nodeVersion,
    'baseline': baseline == _unset ? _baseline() : baseline,
    'entry': entry == _unset ? _entry : entry,
    'dependencies': dependencies == _unset ? _dependencies(_rc3) : dependencies,
    'optionalDependencies': optionalDependencies == _unset
        ? <String, String>{}
        : optionalDependencies,
    'packages': packages == _unset
        ? <Object?>[
            _packageEntry(
              'node_modules/@deepseek-ai/dsh-base',
              '@deepseek-ai/dsh-base',
              _rc3,
            ),
          ]
        : packages,
    ...extra,
  };
}

Map<String, dynamic> _packageJson(
  String version, {
  Object? name = _unset,
  Object? license = _unset,
  Object? bin = _unset,
  Object? engines = _unset,
  Map<String, String>? dependencies,
  Object? optionalDependencies = _unset,
  Object? bundledDependencies = _unset,
  Object? bundleDependencies = _unset,
  Object? scripts = _unset,
}) {
  final json = <String, dynamic>{
    'name': name == _unset ? '@deepseek-ai/dsh' : name,
    'version': version,
    'license': license == _unset ? 'MIT' : license,
    'type': 'module',
    'bin': bin == _unset ? <String, dynamic>{'dsh': _entry} : bin,
    'exports': <String, dynamic>{
      './lib/*': './lib/*',
      './package.json': './package.json',
      './profile-boot': <String, dynamic>{
        'types': './lib/types/profile-boot.d.ts',
        'default': './lib/profile-boot.js',
      },
    },
    'engines': engines == _unset
        ? <String, dynamic>{'node': _enginesNode}
        : engines,
    'dependencies': dependencies ?? _dependencies(version),
  };
  if (optionalDependencies != _unset) {
    json['optionalDependencies'] = optionalDependencies;
  }
  if (bundledDependencies != _unset) {
    json['bundledDependencies'] = bundledDependencies;
  }
  if (bundleDependencies != _unset) {
    json['bundleDependencies'] = bundleDependencies;
  }
  if (scripts != _unset) json['scripts'] = scripts;
  return json;
}

AndroidDshPackage _candidatePackage(
  String version,
  Map<String, String> dependencies, {
  Map<String, String> optionalDependencies = const <String, String>{},
}) => AndroidDshPackage(
  version: version,
  uri: Uri.parse(
    'https://registry.npmjs.org/@deepseek-ai/dsh/-/dsh-$version.tgz',
  ),
  integrity: version == _rc4 ? _rc4Integrity : _rc3Integrity,
  dependencies: dependencies,
  optionalDependencies: optionalDependencies,
  bin: const <String, String>{'dsh': _entry},
  enginesNode: _enginesNode,
  unpackedSize: _unpackedBytes,
  fileCount: 843,
  metadata: const <String, Object?>{'name': '@deepseek-ai/dsh'},
);

void main() {
  group('AndroidDshLock.parse', () {
    test('解析真实基线锁，暴露只读 packages、baseline、entry 与原始 UTF-8 哈希', () {
      final packages = <Object?>[
        <String, dynamic>{
          ..._packageEntry(
            'node_modules/@deepseek-ai/dsh-base',
            '@deepseek-ai/dsh-base',
            _rc3,
          ),
          'note': '排除原生包',
        },
      ];
      final text = jsonEncode(
        _lockJson(
          packages: packages,
          extra: <String, Object?>{
            'note': '不含原生包',
            'excludedNativePackages': <String>['@esbuild/linux-x64'],
          },
        ),
      );

      final lock = AndroidDshLock.parse(text);

      expect(lock.baseline.runtimeVersion, _rc3);
      expect(lock.baseline.distributionVersion, _rc3);
      expect(lock.baseline.isAndroidNpm, isTrue);
      expect(lock.baseline.npmIntegrity, _rc3Integrity);
      expect(lock.baseline.unpackedBytes, _unpackedBytes);
      expect(
        lock.baseline.uri.toString(),
        'https://registry.npmjs.org/@deepseek-ai/dsh/-/dsh-$_rc3.tgz',
      );
      expect(lock.entry, _entry);
      expect(lock.packages, hasLength(1));
      final first = lock.packages.single as Map<String, dynamic>;
      expect(first['path'], 'node_modules/@deepseek-ai/dsh-base');
      expect(first['name'], '@deepseek-ai/dsh-base');
      expect(first['version'], _rc3);
      expect(first['note'], '排除原生包');
      expect(lock.lockHash, sha256.convert(utf8.encode(text)).toString());
      expect(lock.lockHash, matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(
        () => lock.packages.add(<String, Object?>{}),
        throwsUnsupportedError,
      );
      expect(
        () => first['path'] = 'node_modules/other',
        throwsUnsupportedError,
      );
    });

    test('允许 baseline 与 packages 中的额外元数据字段', () {
      final baseline = _baseline();
      baseline['source'] = 'registry.npmjs.org';
      final entry = _packageEntry('node_modules/foo', 'foo', '1.2.3');
      entry['excludedNative'] = true;
      final lock = AndroidDshLock.parse(
        jsonEncode(
          _lockJson(
            baseline: baseline,
            packages: <Object?>[entry],
            extra: <String, Object?>{'generatedAt': '2026-12-24'},
          ),
        ),
      );
      expect(lock.baseline.runtimeVersion, _rc3);
      expect(
        (lock.packages.single as Map<String, dynamic>)['excludedNative'],
        isTrue,
      );
    });

    test('拒绝非法 JSON、非对象与错误 schemaVersion', () {
      expect(() => AndroidDshLock.parse('not json'), throwsFormatException);
      expect(() => AndroidDshLock.parse('[]'), throwsFormatException);
      expect(() => AndroidDshLock.parse('"text"'), throwsFormatException);
      expect(
        () => AndroidDshLock.parse(jsonEncode(_lockJson(schemaVersion: 2))),
        throwsFormatException,
      );
      expect(
        () => AndroidDshLock.parse(jsonEncode(_lockJson(schemaVersion: '1'))),
        throwsFormatException,
      );
      expect(
        () => AndroidDshLock.parse(jsonEncode(_lockJson(schemaVersion: true))),
        throwsFormatException,
      );
      final missing = _lockJson()..remove('schemaVersion');
      expect(
        () => AndroidDshLock.parse(jsonEncode(missing)),
        throwsFormatException,
      );
    });

    test('nodeVersion 必须等于内嵌 Node 版本', () {
      for (final bad in <Object?>['24.23.0', '24.24.1', 'v24.24.0', 24, null]) {
        expect(
          () => AndroidDshLock.parse(jsonEncode(_lockJson(nodeVersion: bad))),
          throwsFormatException,
          reason: 'nodeVersion=$bad',
        );
      }
    });

    test('拒绝非法 baseline 字段', () {
      final badBaselines = <Object?>[
        null,
        <Object?>[],
        _baseline(version: '0.3.0-beta.1'),
        _baseline(version: 'v0.3.0-rc.3'),
        _baseline(version: ''),
        _baseline(version: 3),
        _baseline(integrity: 'sha512-not-base64'),
        _baseline(integrity: ''),
        _baseline(unpackedBytes: -1),
        _baseline(unpackedBytes: 64 * 1024 * 1024 + 1),
        _baseline(unpackedBytes: '10885572'),
        _baseline(unpackedBytes: null),
      ];
      for (final bad in badBaselines) {
        expect(
          () => AndroidDshLock.parse(jsonEncode(_lockJson(baseline: bad))),
          throwsFormatException,
          reason: 'baseline=$bad',
        );
      }
      final missing = _lockJson()..remove('baseline');
      expect(
        () => AndroidDshLock.parse(jsonEncode(missing)),
        throwsFormatException,
      );
      final missingVersion = _baseline()..remove('version');
      expect(
        () => AndroidDshLock.parse(
          jsonEncode(_lockJson(baseline: missingVersion)),
        ),
        throwsFormatException,
      );
    });

    test('拒绝非法 entry', () {
      for (final bad in <Object?>[
        '',
        '/lib/bin.js',
        '../lib/bin.js',
        'lib/../bin.js',
        'lib/./bin.js',
        'lib//bin.js',
        'lib\\bin.js',
        'lib/bin.js/',
        123,
        null,
      ]) {
        expect(
          () => AndroidDshLock.parse(jsonEncode(_lockJson(entry: bad))),
          throwsFormatException,
          reason: 'entry=$bad',
        );
      }
    });

    test('拒绝非法 dependencies / optionalDependencies', () {
      final badMaps = <Object?>[
        null,
        <Object?>[],
        <String, Object?>{'foo': 1},
        <String, Object?>{'foo': ''},
        <String, Object?>{'': '1.0.0'},
        <String, Object?>{'foo': null},
      ];
      for (final bad in badMaps) {
        expect(
          () => AndroidDshLock.parse(jsonEncode(_lockJson(dependencies: bad))),
          throwsFormatException,
          reason: 'dependencies=$bad',
        );
        expect(
          () => AndroidDshLock.parse(
            jsonEncode(_lockJson(optionalDependencies: bad)),
          ),
          throwsFormatException,
          reason: 'optionalDependencies=$bad',
        );
      }
      expect(
        () => AndroidDshLock.parse(
          jsonEncode(_lockJson(dependencies: <String, String>{})),
        ),
        throwsFormatException,
      );
      expect(
        () => AndroidDshLock.parse(
          jsonEncode(_lockJson(optionalDependencies: <String, String>{})),
        ),
        returnsNormally,
      );
      final missingDeps = _lockJson()..remove('dependencies');
      expect(
        () => AndroidDshLock.parse(jsonEncode(missingDeps)),
        throwsFormatException,
      );
      final missingOptional = _lockJson()..remove('optionalDependencies');
      expect(
        () => AndroidDshLock.parse(jsonEncode(missingOptional)),
        throwsFormatException,
      );
    });

    test('packages 结构与基本字段校验', () {
      final validEntry = _packageEntry('node_modules/foo', 'foo', '1.2.3');
      final invalidEntries = <Object?>[
        null,
        <Object?>[],
        <String, Object?>{...validEntry}..remove('path'),
        <String, Object?>{...validEntry}..remove('name'),
        <String, Object?>{...validEntry}..remove('version'),
        <String, Object?>{...validEntry}..remove('uri'),
        <String, Object?>{...validEntry}..remove('integrity'),
        <String, Object?>{...validEntry, 'path': ''},
        <String, Object?>{...validEntry, 'path': 'foo/bar'},
        <String, Object?>{...validEntry, 'path': '/node_modules/foo'},
        <String, Object?>{...validEntry, 'path': 'node_modules/../foo'},
        <String, Object?>{...validEntry, 'path': 'node_modules/foo/../bar'},
        <String, Object?>{...validEntry, 'path': 'node_modules//foo'},
        <String, Object?>{...validEntry, 'path': 'node_modules/foo/'},
        <String, Object?>{...validEntry, 'path': 'node_modules\\foo'},
        <String, Object?>{...validEntry, 'name': ''},
        <String, Object?>{...validEntry, 'name': '@scope'},
        <String, Object?>{...validEntry, 'name': '@scope/'},
        <String, Object?>{...validEntry, 'name': 'a b'},
        <String, Object?>{...validEntry, 'version': 'v1.2.3'},
        <String, Object?>{...validEntry, 'version': 'latest'},
        <String, Object?>{...validEntry, 'version': '1.2'},
        <String, Object?>{
          ...validEntry,
          'uri': 'http://registry.npmjs.org/foo',
        },
        <String, Object?>{...validEntry, 'uri': 'not a uri'},
        <String, Object?>{
          ...validEntry,
          'uri': 'https://user:pass@registry.npmjs.org/foo',
        },
        <String, Object?>{...validEntry, 'integrity': 'sha512-xxx'},
        <String, Object?>{...validEntry, 'integrity': 'sha256-abc'},
      ];
      for (final bad in invalidEntries) {
        expect(
          () => AndroidDshLock.parse(
            jsonEncode(_lockJson(packages: <Object?>[bad])),
          ),
          throwsFormatException,
          reason: 'entry=$bad',
        );
      }

      expect(
        () => AndroidDshLock.parse(
          jsonEncode(
            _lockJson(
              packages: <Object?>[
                validEntry,
                _packageEntry('node_modules/foo', 'foo', '1.2.4'),
              ],
            ),
          ),
        ),
        throwsFormatException,
      );
      expect(
        () => AndroidDshLock.parse(jsonEncode(_lockJson(packages: null))),
        throwsFormatException,
      );
      expect(
        () =>
            AndroidDshLock.parse(jsonEncode(_lockJson(packages: <Object?>[]))),
        throwsFormatException,
      );
      expect(
        () => AndroidDshLock.parse(
          jsonEncode(_lockJson(packages: <String, Object?>{})),
        ),
        throwsFormatException,
      );
      final missingPackages = _lockJson()..remove('packages');
      expect(
        () => AndroidDshLock.parse(jsonEncode(missingPackages)),
        throwsFormatException,
      );
    });

    test('packages 上限为 1024：1024 通过，1025 拒绝', () {
      final maxPackages = List<Object?>.generate(
        AndroidDshLock.maxPackages,
        (index) =>
            _packageEntry('node_modules/pkg-$index', 'pkg-$index', '1.0.0'),
      );
      expect(
        () =>
            AndroidDshLock.parse(jsonEncode(_lockJson(packages: maxPackages))),
        returnsNormally,
      );
      expect(
        () => AndroidDshLock.parse(
          jsonEncode(
            _lockJson(
              packages: <Object?>[
                ...maxPackages,
                _packageEntry('node_modules/pkg-1024', 'pkg-1024', '1.0.0'),
              ],
            ),
          ),
        ),
        throwsFormatException,
      );
    });

    test('lockHash 按原始 UTF-8 文本计算，与 JSON 格式无关', () {
      final compact = jsonEncode(
        _lockJson(extra: <String, Object?>{'note': '中文备注'}),
      );
      final spaced = const JsonEncoder.withIndent('  ')
          .convert(_lockJson(extra: <String, Object?>{'note': '中文备注'}));
      final compactHash = AndroidDshLock.parse(compact).lockHash;
      final spacedHash = AndroidDshLock.parse(spaced).lockHash;
      expect(compactHash, sha256.convert(utf8.encode(compact)).toString());
      expect(spacedHash, sha256.convert(utf8.encode(spaced)).toString());
      expect(compactHash, isNot(spacedHash));
    });
  });

  group('AndroidDshLock.validatePackageJson', () {
    test('公开基线元数据与真实依赖清单自检（90 内部 + 8 第三方 = 98）', () {
      expect(_internalDependencies, hasLength(90));
      expect(_thirdPartyDependencies, hasLength(8));
      expect(_dependencies(_rc3), hasLength(98));
      expect(_dependencies(_rc4), hasLength(98));
    });

    test('真实 rc.3 package.json 通过基线 release 校验', () {
      final lock = AndroidDshLock.parse(jsonEncode(_lockJson()));
      final json = _packageJson(_rc3);
      expect(json['dependencies'] as Map<String, String>, hasLength(98));
      expect(
        () => lock.validatePackageJson(json, _release(_rc3)),
        returnsNormally,
      );
    });

    test('真实 rc.4 package.json（90 内部依赖全部同版本）通过升级 release 校验', () {
      final lock = AndroidDshLock.parse(jsonEncode(_lockJson()));
      final json = _packageJson(_rc4);
      final deps = json['dependencies'] as Map<String, String>;
      expect(deps['@deepseek-ai/dsh-base'], _rc4);
      expect(
        deps['@deepseek-ai/dsh-experimental-cot-translation-bundle'],
        _rc4,
      );
      expect(deps['js-yaml'], '^4.3.2');
      expect(deps['commander'], '^15.0.0');
      expect(
        () => lock.validatePackageJson(json, _release(_rc4)),
        returnsNormally,
      );
    });

    test('拒绝包名、版本或许可证不符', () {
      final lock = AndroidDshLock.parse(jsonEncode(_lockJson()));
      expect(
        () => lock.validatePackageJson(
          _packageJson(_rc3, name: '@deepseek-ai/other'),
          _release(_rc3),
        ),
        throwsFormatException,
      );
      expect(
        () => lock.validatePackageJson(_packageJson(_rc4), _release(_rc3)),
        throwsFormatException,
      );
      expect(
        () => lock.validatePackageJson(_packageJson(_rc3), _release(_rc4)),
        throwsFormatException,
      );
      for (final bad in <Object?>['Apache-2.0', 'mit', '', null]) {
        expect(
          () => lock.validatePackageJson(
            _packageJson(_rc3, license: bad),
            _release(_rc3),
          ),
          throwsFormatException,
          reason: 'license=$bad',
        );
      }
      final missingLicense = _packageJson(_rc3)..remove('license');
      expect(
        () => lock.validatePackageJson(missingLicense, _release(_rc3)),
        throwsFormatException,
      );
    });

    test('校验 engines.node 可被内嵌 Node 24.24.0 满足', () {
      final lock = AndroidDshLock.parse(jsonEncode(_lockJson()));
      for (final ok in <String>[
        _enginesNode,
        '^24.22.3',
        '>=24.0.0 <25.0.0',
        '>=24.22.3 || >=26.13.1',
        '24.x',
      ]) {
        expect(
          () => lock.validatePackageJson(
            _packageJson(_rc3, engines: <String, Object?>{'node': ok}),
            _release(_rc3),
          ),
          returnsNormally,
          reason: 'engines.node=$ok',
        );
      }
      for (final bad in <String>[
        '>=26.13.1',
        '^25.0.0',
        '>=24.24.1',
        '24.22.3',
        '>=25.0.0 <26.0.0',
        'not-a-range',
      ]) {
        expect(
          () => lock.validatePackageJson(
            _packageJson(_rc3, engines: <String, Object?>{'node': bad}),
            _release(_rc3),
          ),
          throwsFormatException,
          reason: 'engines.node=$bad',
        );
      }
      for (final badEngines in <Object?>[
        null,
        <String, Object?>{},
        <String, Object?>{'node': ''},
        <String, Object?>{'node': 24},
        <String, Object?>{'npm': '>=10'},
      ]) {
        expect(
          () => lock.validatePackageJson(
            _packageJson(_rc3, engines: badEngines),
            _release(_rc3),
          ),
          throwsFormatException,
          reason: 'engines=$badEngines',
        );
      }
    });

    test('入口 bin 必须恰好为 {"dsh": "lib/bin.js"}', () {
      final lock = AndroidDshLock.parse(jsonEncode(_lockJson()));
      final badBins = <Object?>[
        null,
        'lib/bin.js',
        <String, Object?>{},
        <String, Object?>{'dsh': 'lib/other.js'},
        <String, Object?>{'other': _entry},
        <String, Object?>{'dsh': _entry, 'other': _entry},
      ];
      for (final bad in badBins) {
        expect(
          () => lock.validatePackageJson(
            _packageJson(_rc3, bin: bad),
            _release(_rc3),
          ),
          throwsFormatException,
          reason: 'bin=$bad',
        );
      }
    });

    test('拒绝 bundledDependencies 及其 npm 别名', () {
      final lock = AndroidDshLock.parse(jsonEncode(_lockJson()));
      for (final value in <Object?>[
        <String>[],
        <String>['@deepseek-ai/dsh-base'],
        null,
      ]) {
        expect(
          () => lock.validatePackageJson(
            _packageJson(_rc3, bundledDependencies: value),
            _release(_rc3),
          ),
          throwsFormatException,
          reason: 'bundledDependencies=$value',
        );
        expect(
          () => lock.validatePackageJson(
            _packageJson(_rc3, bundleDependencies: value),
            _release(_rc3),
          ),
          throwsFormatException,
          reason: 'bundleDependencies=$value',
        );
      }
    });

    test('存在 scripts 字段时只忽略、不执行', () {
      final lock = AndroidDshLock.parse(jsonEncode(_lockJson()));
      expect(
        () => lock.validatePackageJson(
          _packageJson(
            _rc3,
            scripts: <String, String>{
              'postinstall': 'touch should-never-run',
              'prepare': 'npm run build',
            },
          ),
          _release(_rc3),
        ),
        returnsNormally,
      );
    });

    test('升级时 90 个内部依赖必须全部精确提升到 release 版本', () {
      final lock = AndroidDshLock.parse(jsonEncode(_lockJson()));
      final release = _release(_rc4);

      for (final name in _internalDependencies) {
        final deps = _dependencies(_rc4)..[name] = _rc3;
        expect(
          () => lock.validatePackageJson(
            _packageJson(_rc4, dependencies: deps),
            release,
          ),
          throwsFormatException,
          reason: '未提升 $name',
        );
      }
      final wrongPin = _dependencies(_rc4)
        ..['@deepseek-ai/dsh-base'] = '0.3.0-rc.5';
      expect(
        () => lock.validatePackageJson(
          _packageJson(_rc4, dependencies: wrongPin),
          release,
        ),
        throwsFormatException,
      );
    });

    test('第三方依赖必须严格不变，不接受新增或缺失', () {
      final lock = AndroidDshLock.parse(jsonEncode(_lockJson()));
      final release = _release(_rc4);

      for (final entry in _thirdPartyDependencies.entries) {
        final changed = _dependencies(_rc4)..[entry.key] = '9.9.9';
        expect(
          () => lock.validatePackageJson(
            _packageJson(_rc4, dependencies: changed),
            release,
          ),
          throwsFormatException,
          reason: '${entry.key} 被改动',
        );
      }

      final extra = _dependencies(_rc4)..['left-pad'] = '^1.3.0';
      expect(
        () => lock.validatePackageJson(
          _packageJson(_rc4, dependencies: extra),
          release,
        ),
        throwsFormatException,
      );

      final missing = _dependencies(_rc4)..remove('@deepseek-ai/dsh-base');
      expect(
        () => lock.validatePackageJson(
          _packageJson(_rc4, dependencies: missing),
          release,
        ),
        throwsFormatException,
      );

      final missingKey = _packageJson(_rc4)..remove('dependencies');
      expect(
        () => lock.validatePackageJson(missingKey, release),
        throwsFormatException,
      );

      final badValue = _packageJson(_rc4)
        ..['dependencies'] = <String, Object?>{
          ..._dependencies(_rc4),
          'js-yaml': 4,
        };
      expect(
        () => lock.validatePackageJson(badValue, release),
        throwsFormatException,
      );
    });

    test('仅 pin == baseline.version 的内部依赖允许随 release 提升', () {
      final lockDeps = <String, String>{
        '@deepseek-ai/dsh-base': '0.3.0-rc.2',
        '@deepseek-ai/dsh-hmr': _rc3,
        'js-yaml': '^4.3.2',
      };
      final lock = AndroidDshLock.parse(
        jsonEncode(_lockJson(dependencies: lockDeps)),
      );
      final release = _release(_rc4);

      final compatible = <String, String>{
        '@deepseek-ai/dsh-base': '0.3.0-rc.2',
        '@deepseek-ai/dsh-hmr': _rc4,
        'js-yaml': '^4.3.2',
      };
      expect(
        () => lock.validatePackageJson(
          _packageJson(_rc4, dependencies: compatible),
          release,
        ),
        returnsNormally,
      );

      final bumpedNonBaselinePin = <String, String>{
        ...compatible,
        '@deepseek-ai/dsh-base': _rc4,
      };
      expect(
        () => lock.validatePackageJson(
          _packageJson(_rc4, dependencies: bumpedNonBaselinePin),
          release,
        ),
        throwsFormatException,
      );

      final keptOldFlexible = <String, String>{
        ...compatible,
        '@deepseek-ai/dsh-hmr': _rc3,
      };
      expect(
        () => lock.validatePackageJson(
          _packageJson(_rc4, dependencies: keptOldFlexible),
          release,
        ),
        throwsFormatException,
      );
    });

    test('optionalDependencies 缺省视为空，并应用同样的精确规则', () {
      final lock = AndroidDshLock.parse(jsonEncode(_lockJson()));
      expect(
        () => lock.validatePackageJson(_packageJson(_rc3), _release(_rc3)),
        returnsNormally,
      );
      expect(
        () => lock.validatePackageJson(
          _packageJson(_rc3, optionalDependencies: <String, Object?>{}),
          _release(_rc3),
        ),
        returnsNormally,
      );
      expect(
        () => lock.validatePackageJson(
          _packageJson(
            _rc3,
            optionalDependencies: <String, String>{'native-x': '^1.0.0'},
          ),
          _release(_rc3),
        ),
        throwsFormatException,
      );
      expect(
        () => lock.validatePackageJson(
          _packageJson(_rc3, optionalDependencies: <Object?>[]),
          _release(_rc3),
        ),
        throwsFormatException,
      );

      final optionalLockDeps = <String, String>{
        '@deepseek-ai/dsh-extra': _rc3,
        'native-x': '^1.0.0',
      };
      final optionalLock = AndroidDshLock.parse(
        jsonEncode(
          _lockJson(
            dependencies: <String, String>{'@deepseek-ai/dsh-base': _rc3},
            optionalDependencies: optionalLockDeps,
          ),
        ),
      );
      final release = _release(_rc4);
      final compatible = _packageJson(
        _rc4,
        dependencies: <String, String>{'@deepseek-ai/dsh-base': _rc4},
        optionalDependencies: <String, String>{
          '@deepseek-ai/dsh-extra': _rc4,
          'native-x': '^1.0.0',
        },
      );
      expect(
        () => optionalLock.validatePackageJson(compatible, release),
        returnsNormally,
      );
      final changedStrict = _packageJson(
        _rc4,
        dependencies: <String, String>{'@deepseek-ai/dsh-base': _rc4},
        optionalDependencies: <String, String>{
          '@deepseek-ai/dsh-extra': _rc4,
          'native-x': '^2.0.0',
        },
      );
      expect(
        () => optionalLock.validatePackageJson(changedStrict, release),
        throwsFormatException,
      );
      final notBumped = _packageJson(
        _rc4,
        dependencies: <String, String>{'@deepseek-ai/dsh-base': _rc4},
        optionalDependencies: <String, String>{
          '@deepseek-ai/dsh-extra': _rc3,
          'native-x': '^1.0.0',
        },
      );
      expect(
        () => optionalLock.validatePackageJson(notBumped, release),
        throwsFormatException,
      );
    });

    test('拒绝非 Android npm release 与字段非法的 release', () {
      final lock = AndroidDshLock.parse(jsonEncode(_lockJson()));
      final wheel = RuntimeRelease(
        runtimeVersion: '0.3.0',
        distributionVersion: '0.3.0',
        platform: 'android',
        arch: 'arm64',
        uri: Uri.parse('https://files.pythonhosted.org/x.whl'),
        sizeBytes: 1,
        sha256: '0' * 64,
      );
      expect(
        () => lock.validatePackageJson(_packageJson(_rc3), wheel),
        throwsArgumentError,
      );
      final badIntegrity = RuntimeRelease.androidNpm(
        version: _rc3,
        integrity: 'sha512-invalid',
        unpackedBytes: _unpackedBytes,
      );
      expect(
        () => lock.validatePackageJson(_packageJson(_rc3), badIntegrity),
        throwsFormatException,
      );
    });
  });

  group('AndroidDshLock.isCompatible', () {
    test('真实 rc.3 与 rc.4 候选包闭包兼容', () {
      final lock = AndroidDshLock.parse(jsonEncode(_lockJson()));
      expect(
        lock.isCompatible(_candidatePackage(_rc3, _dependencies(_rc3))),
        isTrue,
      );
      expect(
        lock.isCompatible(_candidatePackage(_rc4, _dependencies(_rc4))),
        isTrue,
      );
    });

    test('内部依赖未同步、第三方改动、增删依赖均不兼容', () {
      final lock = AndroidDshLock.parse(jsonEncode(_lockJson()));

      final notBumped = _dependencies(_rc4)..['@deepseek-ai/dsh-base'] = _rc3;
      expect(lock.isCompatible(_candidatePackage(_rc4, notBumped)), isFalse);

      final thirdPartyChanged = _dependencies(_rc4)..['commander'] = '^16.0.0';
      expect(
        lock.isCompatible(_candidatePackage(_rc4, thirdPartyChanged)),
        isFalse,
      );

      final extra = _dependencies(_rc4)..['left-pad'] = '^1.3.0';
      expect(lock.isCompatible(_candidatePackage(_rc4, extra)), isFalse);

      final missing = _dependencies(_rc4)..remove('@deepseek-ai/dsh-hmr');
      expect(lock.isCompatible(_candidatePackage(_rc4, missing)), isFalse);
    });

    test('候选包使用其他版本时仍按同一升级规则判断', () {
      final lock = AndroidDshLock.parse(jsonEncode(_lockJson()));
      final rc5Deps = <String, String>{
        for (final name in _internalDependencies) name: '0.3.0-rc.5',
        ..._thirdPartyDependencies,
      };
      expect(
        lock.isCompatible(_candidatePackage('0.3.0-rc.5', rc5Deps)),
        isTrue,
      );

      final oldDeps = _dependencies(_rc3);
      expect(
        lock.isCompatible(_candidatePackage('0.3.0-rc.5', oldDeps)),
        isFalse,
      );
    });

    test('非基线 pin 的内部依赖不随候选版本提升', () {
      final lockDeps = <String, String>{
        '@deepseek-ai/dsh-base': '0.3.0-rc.2',
        '@deepseek-ai/dsh-hmr': _rc3,
        'js-yaml': '^4.3.2',
      };
      final lock = AndroidDshLock.parse(
        jsonEncode(_lockJson(dependencies: lockDeps)),
      );

      final compatible = <String, String>{
        '@deepseek-ai/dsh-base': '0.3.0-rc.2',
        '@deepseek-ai/dsh-hmr': _rc4,
        'js-yaml': '^4.3.2',
      };
      expect(lock.isCompatible(_candidatePackage(_rc4, compatible)), isTrue);

      final bumped = <String, String>{
        ...compatible,
        '@deepseek-ai/dsh-base': _rc4,
      };
      expect(lock.isCompatible(_candidatePackage(_rc4, bumped)), isFalse);
    });

    test('optionalDependencies 同样参与兼容判断', () {
      final optionalLockDeps = <String, String>{
        '@deepseek-ai/dsh-extra': _rc3,
        'native-x': '^1.0.0',
      };
      final lock = AndroidDshLock.parse(
        jsonEncode(
          _lockJson(
            dependencies: <String, String>{'@deepseek-ai/dsh-base': _rc3},
            optionalDependencies: optionalLockDeps,
          ),
        ),
      );
      final baseDeps = <String, String>{'@deepseek-ai/dsh-base': _rc4};

      expect(
        lock.isCompatible(
          _candidatePackage(
            _rc4,
            baseDeps,
            optionalDependencies: <String, String>{
              '@deepseek-ai/dsh-extra': _rc4,
              'native-x': '^1.0.0',
            },
          ),
        ),
        isTrue,
      );
      expect(
        lock.isCompatible(
          _candidatePackage(
            _rc4,
            baseDeps,
            optionalDependencies: <String, String>{
              '@deepseek-ai/dsh-extra': _rc4,
              'native-x': '^2.0.0',
            },
          ),
        ),
        isFalse,
      );
      expect(
        lock.isCompatible(
          _candidatePackage(
            _rc4,
            baseDeps,
            optionalDependencies: <String, String>{
              '@deepseek-ai/dsh-extra': _rc4,
            },
          ),
        ),
        isFalse,
      );
      expect(
        lock.isCompatible(
          _candidatePackage(
            _rc4,
            baseDeps,
            optionalDependencies: <String, String>{
              '@deepseek-ai/dsh-extra': _rc4,
              'native-x': '^1.0.0',
              'native-y': '^1.0.0',
            },
          ),
        ),
        isFalse,
      );
    });
  });

  group('AndroidDshLock.load', () {
    test('从 rootBundle 读取 assets/dsh/android-dsh-lock.json 并解析', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final text = jsonEncode(
        _lockJson(extra: <String, Object?>{'note': '中文备注'}),
      );
      final bytes = Uint8List.fromList(utf8.encode(text));
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final requestedKeys = <String>[];
      messenger.setMockMessageHandler('flutter/assets', (
        ByteData? message,
      ) async {
        if (message == null) return null;
        final key = utf8.decode(
          message.buffer.asUint8List(
            message.offsetInBytes,
            message.lengthInBytes,
          ),
        );
        requestedKeys.add(key);
        if (key != AndroidDshLock.assetPath) return null;
        return ByteData.sublistView(bytes);
      });
      addTearDown(() {
        messenger.setMockMessageHandler('flutter/assets', null);
      });

      final lock = await AndroidDshLock.load();

      expect(requestedKeys, contains(AndroidDshLock.assetPath));
      expect(lock.entry, _entry);
      expect(lock.baseline.runtimeVersion, _rc3);
      expect(lock.lockHash, sha256.convert(utf8.encode(text)).toString());
    });
  });

  group('AndroidDshLock 正式锁文件离线回归', () {
    test('随包 assets/dsh/android-dsh-lock.json 可加载且基线、依赖与全部锁条目自洽', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      // 真实资源必须存在并可直接从 rootBundle 读取；缺失时让测试失败而不是跳过。
      // 清掉同文件 mock 用例可能留下的字符串缓存，并在结束后再清一次。
      rootBundle.evict(AndroidDshLock.assetPath);
      addTearDown(() {
        rootBundle.evict(AndroidDshLock.assetPath);
      });

      final text = await rootBundle.loadString(AndroidDshLock.assetPath);
      final lock = await AndroidDshLock.load();

      final decoded = jsonDecode(text);
      expect(decoded, isA<Map<String, dynamic>>());
      final json = decoded as Map<String, dynamic>;

      // 固定的 schema 与内嵌 Node 版本。
      expect(json['schemaVersion'], AndroidDshLock.schemaVersion);
      final nodeVersion = json['nodeVersion'];
      expect(nodeVersion, isA<String>());
      expect(nodeVersion, matches(RegExp(r'^\d+\.\d+\.\d+$')));
      expect(nodeVersion, androidEmbeddedNodeVersion);

      // baseline 与公开的 RuntimeRelease 一致且通过自身校验。
      final rawBaseline = json['baseline'];
      expect(rawBaseline, isA<Map<String, dynamic>>());
      final baseline = rawBaseline as Map<String, dynamic>;
      expect(baseline['version'], isA<String>());
      expect(baseline['integrity'], isA<String>());
      expect(baseline['unpackedBytes'], isA<int>());
      expect(lock.baseline.runtimeVersion, baseline['version']);
      expect(lock.baseline.distributionVersion, lock.baseline.runtimeVersion);
      expect(lock.baseline.isAndroidNpm, isTrue);
      expect(lock.baseline.npmIntegrity, baseline['integrity']);
      expect(lock.baseline.unpackedBytes, baseline['unpackedBytes']);
      expect(() => lock.baseline.validate(), returnsNormally);

      // entry 与主包入口一致。
      final rawEntry = json['entry'];
      expect(rawEntry, isA<String>());
      expect((rawEntry as String).isNotEmpty, isTrue);
      expect(lock.entry, rawEntry);

      // dependencies 非空，optionalDependencies 结构合法。
      final rawDependencies = json['dependencies'];
      expect(rawDependencies, isA<Map<String, dynamic>>());
      final dependencies = rawDependencies as Map<String, dynamic>;
      expect(dependencies, isNotEmpty);
      for (final dependency in dependencies.entries) {
        expect(dependency.key, isNotEmpty, reason: 'dependency name');
        expect(
          dependency.value,
          isA<String>(),
          reason: 'dependencies["${dependency.key}"]',
        );
        expect(
          (dependency.value as String).isNotEmpty,
          isTrue,
          reason: 'dependencies["${dependency.key}"]',
        );
      }
      final rawOptional = json['optionalDependencies'];
      expect(rawOptional, isA<Map<String, dynamic>>());
      for (final dependency in (rawOptional as Map<String, dynamic>).entries) {
        expect(dependency.key, isNotEmpty, reason: 'optional dependency name');
        expect(
          dependency.value,
          isA<String>(),
          reason: 'optionalDependencies["${dependency.key}"]',
        );
        expect(
          (dependency.value as String).isNotEmpty,
          isTrue,
          reason: 'optionalDependencies["${dependency.key}"]',
        );
      }

      // 原始哈希与加载文本一致（不依赖固定哈希值）。
      expect(lock.lockHash, sha256.convert(utf8.encode(text)).toString());
      expect(lock.lockHash, hasLength(64));

      // packages 数量合法，并逐条按锁 schema 的基本结构校验。
      final rawPackages = json['packages'];
      expect(rawPackages, isA<List<dynamic>>());
      final packages = lock.packages;
      expect(packages, isNotEmpty);
      expect(packages.length, (rawPackages as List<dynamic>).length);
      expect(packages.length, lessThanOrEqualTo(AndroidDshLock.maxPackages));
      final semVerPattern = RegExp(
        r'^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?$',
      );
      final seenPaths = <String>{};
      for (var index = 0; index < packages.length; index++) {
        final item = packages[index];
        expect(item, isA<Map<String, dynamic>>(), reason: 'packages[$index]');
        final map = item as Map<String, dynamic>;
        final path = map['path'];
        final name = map['name'];
        final version = map['version'];
        final uri = map['uri'];
        final integrity = map['integrity'];

        expect(path, isA<String>(), reason: 'packages[$index].path');
        expect(name, isA<String>(), reason: 'packages[$index].name');
        expect(version, isA<String>(), reason: 'packages[$index].version');
        expect(uri, isA<String>(), reason: 'packages[$index].uri');
        expect(integrity, isA<String>(), reason: 'packages[$index].integrity');

        final pathValue = path as String;
        final nameValue = name as String;
        final versionValue = version as String;
        final uriValue = uri as String;
        final integrityValue = integrity as String;

        expect(
          pathValue.startsWith('node_modules/'),
          isTrue,
          reason: 'packages[$index].path',
        );
        expect(
          pathValue
              .split('/')
              .every(
                (segment) =>
                    segment.isNotEmpty && segment != '.' && segment != '..',
              ),
          isTrue,
          reason: 'packages[$index].path',
        );
        expect(
          seenPaths.add(pathValue),
          isTrue,
          reason: 'duplicate package path $pathValue',
        );
        expect(nameValue, isNotEmpty, reason: 'packages[$index].name');
        expect(
          nameValue.contains(' '),
          isFalse,
          reason: 'packages[$index].name',
        );
        expect(
          semVerPattern.hasMatch(versionValue),
          isTrue,
          reason: 'packages[$index].version',
        );
        final parsedUri = Uri.tryParse(uriValue);
        expect(parsedUri, isNotNull, reason: 'packages[$index].uri');
        expect(parsedUri!.scheme, 'https', reason: 'packages[$index].uri');
        expect(parsedUri.host, isNotEmpty, reason: 'packages[$index].uri');
        expect(parsedUri.userInfo, isEmpty, reason: 'packages[$index].uri');
        expect(
          AndroidDshPackage.isValidIntegrity(integrityValue),
          isTrue,
          reason: 'packages[$index].integrity',
        );
      }

      // 真实 DSH Node 24 启动会只读 package.json + cordis.patch.yml 加载
      // sdk-minimal 配置包，模块 trace 会遗漏它，缺少就无法启动，因此它必须随
      // 纯 JS 清单下载且与根包同版本；纯 JS 清单也不得携带任何 node-addon-*
      // 原生包或其原生变体（运行时由 Android compat shim 替换/排除）。
      final byName = <String, Map<String, dynamic>>{};
      for (final item in packages) {
        final map = item as Map<String, dynamic>;
        byName[map['name'] as String] = map;
      }
      const String sdkMinimalName = '@deepseek-ai/dsh-sdk-minimal';
      final sdkMinimal = byName[sdkMinimalName];
      expect(
        sdkMinimal,
        isNotNull,
        reason: '真实 DSH 启动必须包含 $sdkMinimalName 配置包',
      );
      expect(sdkMinimal!['version'], lock.baseline.runtimeVersion);
      expect(sdkMinimal['path'], 'node_modules/$sdkMinimalName');
      expect(dependencies[sdkMinimalName], lock.baseline.runtimeVersion);

      // dsh-http-proxy 在模型代理场景动态加载官方 undici 作为全局 dispatcher：
      // 真实清单必须同时包含该非 dsh 包，且版本与 http-proxy 的精确声明一致。
      const String httpProxyName = '@deepseek-ai/dsh-http-proxy';
      final httpProxy = byName[httpProxyName];
      expect(httpProxy, isNotNull, reason: '真实清单必须包含 $httpProxyName');
      expect(httpProxy!['version'], lock.baseline.runtimeVersion);
      expect(httpProxy['path'], 'node_modules/$httpProxyName');
      final httpProxyDeps = httpProxy['dependencies'];
      expect(
        httpProxyDeps,
        isA<Map<String, dynamic>>(),
        reason: '$httpProxyName.dependencies 必须存在',
      );
      expect(
        httpProxyDeps,
        <String, dynamic>{'undici': '8.12.4'},
        reason: '$httpProxyName 必须精确声明官方 undici 8.12.4',
      );
      final undici = byName['undici'];
      expect(
        undici,
        isNotNull,
        reason: '正式锁必须包含 $httpProxyName 依赖的官方 undici 包',
      );
      expect(undici!['name'], 'undici');
      expect(
        (undici['name'] as String).startsWith('@deepseek-ai/dsh-'),
        isFalse,
        reason: 'undici 必须是官方非 dsh 第三方包',
      );
      expect(undici['path'], 'node_modules/undici');
      expect(
        undici['version'],
        (httpProxyDeps as Map<String, dynamic>)['undici'],
        reason: 'undici 锁版本必须与 $httpProxyName 声明一致',
      );
      expect(undici['version'], '8.12.4');
      expect(
        undici['uri'],
        'https://registry.npmjs.org/undici/-/undici-8.12.4.tgz',
      );
      expect(
        AndroidDshPackage.isValidIntegrity(undici['integrity'] as String),
        isTrue,
        reason: 'undici 必须携带合法 sha512 SRI',
      );

      for (final entry in byName.entries) {
        expect(
          entry.key.startsWith('node-addon-'),
          isFalse,
          reason: '纯 JS 清单不得包含原生包 ${entry.key}',
        );
        expect(
          entry.value['path'] as String,
          isNot(contains('node-addon-')),
          reason: '纯 JS 清单路径不得包含原生包 ${entry.value['path']}',
        );
        if (entry.key.startsWith('@deepseek-ai/dsh-')) {
          expect(
            entry.value['version'],
            lock.baseline.runtimeVersion,
            reason: '${entry.key} 必须与根包同版本',
          );
        }
      }

      for (final dependency in dependencies.entries) {
        if (dependency.key.startsWith('@deepseek-ai/dsh-')) {
          expect(
            dependency.value,
            lock.baseline.runtimeVersion,
            reason: '根包依赖 ${dependency.key} 必须与根包同版本',
          );
        }
      }

      // 每个 @deepseek-ai/dsh-* 子包必须带 dependencies、optionalDependencies、
      // peerDependencies 三张表（无则 {}），供 resolver 在 rc.4 stage 正确解析；
      // 生产锁曾遗漏这三张表导致 rc.4 stage 拒绝，这里做回归。
      for (final entry in byName.entries) {
        if (!entry.key.startsWith('@deepseek-ai/dsh-')) continue;
        for (final field in <String>[
          'dependencies',
          'optionalDependencies',
          'peerDependencies',
        ]) {
          final table = entry.value[field];
          expect(
            table,
            isA<Map<String, dynamic>>(),
            reason: '${entry.key}.$field 必须存在且为对象',
          );
          for (final dependency in (table as Map<String, dynamic>).entries) {
            expect(dependency.key, isNotEmpty, reason: '${entry.key}.$field key');
            expect(
              dependency.value,
              isA<String>(),
              reason: '${entry.key}.$field["${dependency.key}"]',
            );
            expect(
              (dependency.value as String).isNotEmpty,
              isTrue,
              reason: '${entry.key}.$field["${dependency.key}"]',
            );
          }
        }
      }

      // 已核对 rc.3 nonative 探针内 dsh-attachment/package.json 的实际声明：
      // peerDependencies = {"@deepseek-ai/dsh-error":"0.3.0-rc.3",
      // "@deepseek-ai/cordis":"~4.2.1"}，必须非空且保留这两项。
      final attachment = byName['@deepseek-ai/dsh-attachment'];
      expect(attachment, isNotNull);
      final attachmentPeers =
          attachment!['peerDependencies'] as Map<String, dynamic>;
      expect(attachmentPeers, isNotEmpty);
      expect(
        attachmentPeers.keys,
        containsAll(<String>[
          '@deepseek-ai/dsh-error',
          '@deepseek-ai/cordis',
        ]),
      );
    });
  });
}
