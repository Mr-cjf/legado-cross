import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/agent_host/android_dsh_catalog.dart';
import 'package:legado_cross/services/agent_host/android_dsh_upgrade.dart';

const String _baseline = '0.3.0-rc.3';
const String _next = '0.3.0-rc.4';
const String _registry = 'https://registry.npmjs.org';

String _tarball(String name, String version) {
  final unscoped = name.substring(name.indexOf('/') + 1);
  return '$_registry/$name/-/$unscoped-$version.tgz';
}

String _defaultIntegrity(String name, String version) =>
    AndroidDshPackage.computeIntegrity(utf8.encode('manifest:$name@$version'));

final class _FakeTransport implements AndroidDshMetadataTransport {
  _FakeTransport(this.handler);

  final Future<String> Function(Uri uri) handler;
  final List<Uri> requests = <Uri>[];
  int active = 0;
  int maxActive = 0;

  @override
  Future<String> fetch(Uri uri) {
    requests.add(uri);
    active++;
    if (active > maxActive) maxActive = active;
    return handler(uri).whenComplete(() {
      active--;
    });
  }
}

/// 测试用注入错误：不属于网络瞬时错误分类，用于验证首错语义。
final class _InjectedFailure implements Exception {
  const _InjectedFailure(this.message);

  final String message;

  @override
  String toString() => '_InjectedFailure($message)';
}

Map<String, String>? _stringMap(Object? value) {
  if (value is! Map) return null;
  return <String, String>{
    for (final entry in value.entries)
      entry.key as String: entry.value as String,
  };
}

Map<String, Object?> _manifest({
  required String name,
  required String version,
  Object? license = 'MIT',
  String? tarball,
  String? integrity,
  Map<String, String>? dependencies,
  Map<String, String>? optionalDependencies,
  Map<String, String>? peerDependencies,
  Object? peerDependenciesMeta,
  Object? deprecated,
  Object? bundledDependencies,
  Object? os,
  Object? cpu,
  Object? engines,
  Object? unpackedSize = 1024,
  Object? fileCount = 12,
  Map<String, Object?> distOverrides = const <String, Object?>{},
  Map<String, Object?> extra = const <String, Object?>{},
}) {
  final dist = <String, Object?>{
    'tarball': tarball ?? _tarball(name, version),
    'integrity': integrity ?? _defaultIntegrity(name, version),
    'unpackedSize': ?unpackedSize,
    'fileCount': ?fileCount,
    ...distOverrides,
  };
  return <String, Object?>{
    'name': name,
    'version': version,
    'license': license,
    'dist': dist,
    'dependencies': ?dependencies,
    'optionalDependencies': ?optionalDependencies,
    'peerDependencies': ?peerDependencies,
    'peerDependenciesMeta': ?peerDependenciesMeta,
    'deprecated': ?deprecated,
    'bundledDependencies': ?bundledDependencies,
    'os': ?os,
    'cpu': ?cpu,
    'engines': ?engines,
    ...extra,
  };
}

Map<String, Object?> _lockEntry(
  String name, {
  String version = _baseline,
  String? path,
  String? uri,
  String? integrity,
  Map<String, String>? dependencies,
  Map<String, String>? optionalDependencies,
  Map<String, String>? peerDependencies,
}) => <String, Object?>{
  'path': path ?? 'node_modules/$name',
  'name': name,
  'version': version,
  'uri': uri ?? _tarball(name, version),
  'integrity':
      integrity ??
      AndroidDshPackage.computeIntegrity(utf8.encode('lock:$name@$version')),
  'license': 'MIT',
  'dependencies': dependencies ?? const <String, String>{},
  'optionalDependencies': optionalDependencies ?? const <String, String>{},
  'peerDependencies': peerDependencies ?? const <String, String>{},
};

Map<String, Object?> _lockFromManifest(
  Map<String, Object?> manifest, {
  String? path,
}) {
  final name = manifest['name'] as String;
  final version = manifest['version'] as String;
  final dist = manifest['dist'] as Map<String, Object?>;
  return _lockEntry(
    name,
    version: version,
    path: path,
    uri: dist['tarball'] as String?,
    integrity: dist['integrity'] as String?,
    dependencies: _stringMap(manifest['dependencies']),
    optionalDependencies: _stringMap(manifest['optionalDependencies']),
    peerDependencies: _stringMap(manifest['peerDependencies']),
  );
}

/// 真实 npm registry 元数据节选（@deepseek-ai/dsh-headless 0.3.0-rc.3）。
Map<String, Object?> _realHeadlessRc3() => <String, Object?>{
  'name': '@deepseek-ai/dsh-headless',
  'version': '0.3.0-rc.3',
  'license': 'MIT',
  'dist': <String, Object?>{
    'tarball': _tarball('@deepseek-ai/dsh-headless', '0.3.0-rc.3'),
    'integrity': 'sha512-6FjTEuUQyHqnZAbed5gbnRNXkjGp6InwEqrKIYIX0Q6rwfiOaCHVyqBcMLMfo87NQrq9nzh9H+3cazOIUfx6cQ==',
    'unpackedSize': 168073,
    'fileCount': 37,
  },
  'dependencies': <String, String>{
    'commander': '^15.0.0',
    '@deepseek-ai/dsh-brand': '0.3.0-rc.3',
    '@deepseek-ai/dsh-cmdline': '0.3.0-rc.3',
    '@deepseek-ai/schemastery': '~3.20.1',
    '@deepseek-ai/dsh-util-values': '0.3.0-rc.3',
    '@deepseek-ai/dsh-agent-preset-registry': '0.3.0-rc.3',
  },
  'peerDependencies': <String, String>{
    '@deepseek-ai/cordis': '~4.2.1',
    '@deepseek-ai/dsh-fs': '0.3.0-rc.3',
    '@deepseek-ai/dsh-llm': '0.3.0-rc.3',
    '@deepseek-ai/dsh-agent': '0.3.0-rc.3',
    '@deepseek-ai/dsh-session': '0.3.0-rc.3',
    '@deepseek-ai/dsh-subagent': '0.3.0-rc.3',
    '@deepseek-ai/dsh-session-query': '0.3.0-rc.3',
    '@deepseek-ai/dsh-user-approval': '0.3.0-rc.3',
    '@deepseek-ai/dsh-sandbox-policy': '0.3.0-rc.3',
    '@deepseek-ai/cordis-plugin-loader': '~1.2.1',
    '@deepseek-ai/dsh-permission-presets': '0.3.0-rc.3',
    '@deepseek-ai/dsh-agent-default-model': '0.3.0-rc.3',
  },
  'peerDependenciesMeta': <String, Object?>{
    '@deepseek-ai/dsh-subagent': <String, Object?>{'optional': true},
    '@deepseek-ai/dsh-sandbox-policy': <String, Object?>{'optional': true},
    '@deepseek-ai/dsh-permission-presets': <String, Object?>{'optional': true},
  },
};

/// 真实 npm registry 元数据节选（@deepseek-ai/dsh-headless 0.3.0-rc.4）。
Map<String, Object?> _realHeadlessRc4() => <String, Object?>{
  'name': '@deepseek-ai/dsh-headless',
  'version': '0.3.0-rc.4',
  'license': 'MIT',
  'dist': <String, Object?>{
    'tarball': _tarball('@deepseek-ai/dsh-headless', '0.3.0-rc.4'),
    'integrity': 'sha512-9CbXcmuVw35PyJG8iGADYwxPvanBmfhT60A2A4GkwzuRFsouh9JZtm2uzlEZ1g2/ZJ6N+s52Bx0685tNMB8m0g==',
    'unpackedSize': 168073,
    'fileCount': 37,
  },
  'dependencies': <String, String>{
    'commander': '^15.0.0',
    '@deepseek-ai/dsh-brand': '0.3.0-rc.4',
    '@deepseek-ai/dsh-cmdline': '0.3.0-rc.4',
    '@deepseek-ai/schemastery': '~3.20.1',
    '@deepseek-ai/dsh-util-values': '0.3.0-rc.4',
    '@deepseek-ai/dsh-agent-preset-registry': '0.3.0-rc.4',
  },
  'peerDependencies': <String, String>{
    '@deepseek-ai/cordis': '~4.2.1',
    '@deepseek-ai/dsh-fs': '0.3.0-rc.4',
    '@deepseek-ai/dsh-llm': '0.3.0-rc.4',
    '@deepseek-ai/dsh-agent': '0.3.0-rc.4',
    '@deepseek-ai/dsh-session': '0.3.0-rc.4',
    '@deepseek-ai/dsh-subagent': '0.3.0-rc.4',
    '@deepseek-ai/dsh-session-query': '0.3.0-rc.4',
    '@deepseek-ai/dsh-user-approval': '0.3.0-rc.4',
    '@deepseek-ai/dsh-sandbox-policy': '0.3.0-rc.4',
    '@deepseek-ai/cordis-plugin-loader': '~1.2.1',
    '@deepseek-ai/dsh-permission-presets': '0.3.0-rc.4',
    '@deepseek-ai/dsh-agent-default-model': '0.3.0-rc.4',
  },
  'peerDependenciesMeta': <String, Object?>{
    '@deepseek-ai/dsh-subagent': <String, Object?>{'optional': true},
    '@deepseek-ai/dsh-sandbox-policy': <String, Object?>{'optional': true},
    '@deepseek-ai/dsh-permission-presets': <String, Object?>{'optional': true},
  },
};

const List<String> _cuaMcpDshDeps = <String>[
  '@deepseek-ai/dsh-cua',
  '@deepseek-ai/dsh-llm',
  '@deepseek-ai/dsh-agent',
  '@deepseek-ai/dsh-brand',
  '@deepseek-ai/dsh-tools',
  '@deepseek-ai/dsh-cmdline',
  '@deepseek-ai/dsh-session',
  '@deepseek-ai/dsh-storage',
  '@deepseek-ai/dsh-agent-loop',
  '@deepseek-ai/dsh-fs-sandbox',
  '@deepseek-ai/dsh-agent-preset',
  '@deepseek-ai/dsh-computer-use',
  '@deepseek-ai/dsh-storage-json',
  '@deepseek-ai/dsh-sandbox-local',
  '@deepseek-ai/dsh-session-store',
  '@deepseek-ai/dsh-system-prompt',
  '@deepseek-ai/dsh-user-approval',
  '@deepseek-ai/dsh-sandbox-policy',
  '@deepseek-ai/dsh-storage-domain',
  '@deepseek-ai/dsh-user-questions',
  '@deepseek-ai/dsh-attachment-local',
  '@deepseek-ai/dsh-subprocess-local',
  '@deepseek-ai/dsh-working-directory',
  '@deepseek-ai/dsh-session-projection',
  '@deepseek-ai/dsh-tool-registry-native',
  '@deepseek-ai/dsh-agent-preset-registry',
  '@deepseek-ai/dsh-session-data-persisted',
  '@deepseek-ai/dsh-session-persistence-jsonl',
];

Map<String, String> _cuaMcpDeps(String version) => <String, String>{
  'commander': '^15.0.0',
  for (final name in _cuaMcpDshDeps) name: version,
  '@deepseek-ai/schemastery': '~3.20.1',
  '@modelcontextprotocol/server': '2.2.0',
};

Map<String, Object?> _realCuaMcp(String version) {
  final isRc3 = version == '0.3.0-rc.3';
  return <String, Object?>{
    'name': '@deepseek-ai/dsh-cua-mcp',
    'version': version,
    'license': 'MIT',
    'dist': <String, Object?>{
      'tarball': _tarball('@deepseek-ai/dsh-cua-mcp', version),
      'integrity': isRc3
          ? 'sha512-AlDzIVznhUPt07zslGMdbYtrjLlL336tgfi/mEG5t5+h0nt1mFPCDSzWBmW7R6J37C5dg7/IQHDzHY6wH0kAlw=='
          : 'sha512-Vc3f1tg3U7F2GmcHj5J20iKH7JHSJaRdcwcJrIHhpXWemCIBxGVcMdsc6YUHmFNYJNaJxFKVO4GfBDjizIFi3g==',
      'unpackedSize': 140963,
      'fileCount': 32,
    },
    'dependencies': _cuaMcpDeps(version),
    'optionalDependencies': <String, String>{
      '@deepseek-ai/dsh-cua-macos': version,
      '@deepseek-ai/dsh-cua-windows': version,
    },
    'peerDependencies': <String, String>{
      '@deepseek-ai/cordis': '~4.2.1',
      '@deepseek-ai/dsh-app-boot': version,
      '@deepseek-ai/dsh-attachment': version,
    },
  };
}

Map<String, Object?> _realWorktree(String version) {
  final isRc3 = version == '0.3.0-rc.3';
  return <String, Object?>{
    'name': '@deepseek-ai/dsh-experimental-tool-worktree',
    'version': version,
    'license': 'MIT',
    'dist': <String, Object?>{
      'tarball': _tarball(
        '@deepseek-ai/dsh-experimental-tool-worktree',
        version,
      ),
      'integrity': isRc3
          ? 'sha512-qB2kIu7yiztdwwplFOcGn879TuZmzoTri1SRYIWFI3/bPzbrAnNmrkpXjKijOwDTkQs89Z0vtbno+7HvrNGs0w=='
          : 'sha512-l2sBPnSW0cF1C9X+8lhXTM5QepsCWGkBW0APzkWEjvK9F+NNHracqZxe/oVEy+Ns1PODFW+emN9hCYgPhkKYYg==',
      'unpackedSize': 214326,
      'fileCount': 24,
    },
    'dependencies': <String, String>{
      '@deepseek-ai/dsh-experimental-worktree': version,
    },
    'peerDependencies': <String, String>{
      '@deepseek-ai/cordis': '~4.2.1',
      '@deepseek-ai/dsh-tools': version,
      '@deepseek-ai/dsh-experimental-worktree': version,
    },
  };
}

Map<String, Object?> _realFixture(String name, String version) {
  switch (name) {
    case '@deepseek-ai/dsh-headless':
      return version == '0.3.0-rc.3' ? _realHeadlessRc3() : _realHeadlessRc4();
    case '@deepseek-ai/dsh-cua-mcp':
      return _realCuaMcp(version);
    case '@deepseek-ai/dsh-experimental-tool-worktree':
      return _realWorktree(version);
    default:
      throw StateError('unknown real fixture $name@$version');
  }
}

/// 真实 npm registry 元数据节选（0.3.0-rc.4），用于正式资产锁离线回归。
/// 覆盖 0 依赖（cmdline）、少量依赖 + optional peer（agent）、
/// 第三方与 dsh 混合依赖（app-boot）、38 依赖（sdk-minimal）、
/// 依赖官方非 dsh 包 undici（http-proxy）五种形态。
Map<String, Object?> _realCmdlineRc4() => <String, Object?>{
  'name': '@deepseek-ai/dsh-cmdline',
  'version': _next,
  'license': 'MIT',
  'dist': <String, Object?>{
    'tarball': _tarball('@deepseek-ai/dsh-cmdline', _next),
    'integrity': 'sha512-QF0QHCU+QaEvrTXLC/hzwWLxZh3wG6jDTh8p+aMHsWOEFAJsvBbZj/DSFFsZNVoO+QLDwXuEadEyhdXbtWW4qA==',
    'unpackedSize': 49068,
    'fileCount': 10,
  },
  'peerDependencies': <String, String>{
    '@deepseek-ai/cordis': '~4.2.1',
    '@deepseek-ai/cordis-plugin-loader': '~1.2.1',
  },
};

Map<String, Object?> _realAgentRc4() => <String, Object?>{
  'name': '@deepseek-ai/dsh-agent',
  'version': _next,
  'license': 'MIT',
  'dist': <String, Object?>{
    'tarball': _tarball('@deepseek-ai/dsh-agent', _next),
    'integrity': 'sha512-Qlhtl2cExNJfN+Zd5HMtHHkknbQzrNDr0G9rwip3ZfLrfw2q4w6RWg5iFp6Dn0+gdY1Y/OGU4VnWxFwGi1/tug==',
    'unpackedSize': 316640,
    'fileCount': 54,
  },
  'dependencies': <String, String>{
    'zod': '4.6.6',
    '@deepseek-ai/dsh-brand': _next,
  },
  'peerDependencies': <String, String>{
    '@deepseek-ai/cordis': '~4.2.1',
    '@deepseek-ai/dsh-llm': _next,
    '@deepseek-ai/dsh-scope': _next,
    '@deepseek-ai/dsh-session': _next,
    '@deepseek-ai/dsh-workspace': _next,
    '@deepseek-ai/dsh-util-values': _next,
    '@deepseek-ai/dsh-session-data': _next,
    '@deepseek-ai/dsh-system-prompt': _next,
    '@deepseek-ai/dsh-typert-protocol': _next,
    '@deepseek-ai/dsh-session-projection': _next,
  },
  'peerDependenciesMeta': <String, Object?>{
    '@deepseek-ai/dsh-workspace': <String, Object?>{'optional': true},
  },
};

Map<String, Object?> _realAppBootRc4() => <String, Object?>{
  'name': '@deepseek-ai/dsh-app-boot',
  'version': _next,
  'license': 'MIT',
  'dist': <String, Object?>{
    'tarball': _tarball('@deepseek-ai/dsh-app-boot', _next),
    'integrity': 'sha512-omNGDt9ASG++NbKPl1/lavpeHuQiipQwCWl/e3ZGgjb0Fx0aULRKVYwNX179Cpn5oGT+ObiVickEx+d9xqvWfQ==',
    'unpackedSize': 954185,
    'fileCount': 103,
  },
  'dependencies': <String, String>{
    'ajv': '^8.20.0',
    'yaml': '^2.8.1',
    'semver': '^7.8.5',
    'resolve.exports': '^2.0.3',
    '@eslint-community/regexpp': '^4.12.2',
    'node-addon-require-builtin': '^0.1.10',
    '@deepseek-ai/dsh-atomic-write': _next,
    '@deepseek-ai/dsh-native-command': _next,
    '@deepseek-ai/dsh-official-bundles': _next,
    '@deepseek-ai/dsh-package-manifest': _next,
  },
  'peerDependencies': <String, String>{
    '@deepseek-ai/cordis': '~4.2.1',
    '@deepseek-ai/dsh-home-paths': _next,
    '@deepseek-ai/cordis-plugin-group': '~1.2.1',
    '@deepseek-ai/cordis-plugin-loader': '~1.2.1',
    '@deepseek-ai/cordis-plugin-include': '~1.2.1',
    '@deepseek-ai/dsh-launch-environment': _next,
  },
};

/// 真实 npm registry 元数据节选（@deepseek-ai/dsh-http-proxy 0.3.0-rc.4）。
/// 该包动态加载官方 undici 作为全局 dispatcher；rc.4 仍精确声明 undici 8.12.4。
Map<String, Object?> _realHttpProxyRc4() => <String, Object?>{
  'name': '@deepseek-ai/dsh-http-proxy',
  'version': _next,
  'license': 'MIT',
  'dist': <String, Object?>{
    'tarball': _tarball('@deepseek-ai/dsh-http-proxy', _next),
    'integrity': 'sha512-7kYdkHLChibeZaMIf97emtcgcM5XbSeUpk2KMRsdCBJWB0NU074gSENezczWIRQ2cYBzaNnfEUwtJGXiVnjKqQ==',
    'unpackedSize': 117244,
    'fileCount': 18,
  },
  'dependencies': <String, String>{'undici': '8.12.4'},
  'peerDependencies': <String, String>{'@deepseek-ai/cordis': '~4.2.1'},
};

Map<String, Object?> _realSdkMinimalRc4() => <String, Object?>{
  'name': '@deepseek-ai/dsh-sdk-minimal',
  'version': _next,
  'license': 'MIT',
  'dist': <String, Object?>{
    'tarball': _tarball('@deepseek-ai/dsh-sdk-minimal', _next),
    'integrity': 'sha512-x/jK6/F3OlYkHH7frs+Ib9Mb9sVTklFFPhti3anKdLqc9JxBh+IEJ8ABWplsz8gNm0sBMHEzeFny3HHaudm8PA==',
    'unpackedSize': 27339,
    'fileCount': 11,
  },
  'dependencies': <String, String>{
    '@deepseek-ai/dsh-llm': _next,
    '@deepseek-ai/dsh-agent': _next,
    '@deepseek-ai/dsh-tools': _next,
    '@deepseek-ai/dsh-sdk-app': _next,
    '@deepseek-ai/dsh-tool-fs': _next,
    '@deepseek-ai/dsh-fs-local': _next,
    '@deepseek-ai/dsh-terminal': _next,
    '@deepseek-ai/dsh-llm-retry': _next,
    '@deepseek-ai/dsh-agent-loop': _next,
    '@deepseek-ai/dsh-jobs-local': _next,
    '@deepseek-ai/dsh-token-meter': _next,
    '@deepseek-ai/dsh-deepseek-auth': _next,
    '@deepseek-ai/dsh-mcp-resources': _next,
    '@deepseek-ai/dsh-sandbox-local': _next,
    '@deepseek-ai/dsh-session-store': _next,
    '@deepseek-ai/dsh-session-title': _next,
    '@deepseek-ai/dsh-system-prompt': _next,
    '@deepseek-ai/dsh-terminal-bash': _next,
    '@deepseek-ai/dsh-sandbox-policy': _next,
    '@deepseek-ai/cordis-plugin-timer': '~1.3.1',
    '@deepseek-ai/dsh-attachment-local': _next,
    '@deepseek-ai/dsh-compaction-basic': _next,
    '@deepseek-ai/dsh-subprocess-local': _next,
    '@deepseek-ai/dsh-working-directory': _next,
    '@deepseek-ai/dsh-sdk-jsonrpc-server': _next,
    '@deepseek-ai/dsh-session-projection': _next,
    '@deepseek-ai/dsh-llm-deepseek-api-key': _next,
    '@deepseek-ai/dsh-session-log-deepseek': _next,
    '@deepseek-ai/dsh-tool-bash-persistent': _next,
    '@deepseek-ai/dsh-tool-pwsh-persistent': _next,
    '@deepseek-ai/dsh-tool-registry-native': _next,
    '@deepseek-ai/dsh-session-data-persisted': _next,
    '@deepseek-ai/dsh-compaction-image-offload': _next,
    '@deepseek-ai/dsh-session-checkpoint-policy': _next,
    '@deepseek-ai/dsh-session-persistence-jsonl': _next,
    '@deepseek-ai/dsh-working-directory-context': _next,
    '@deepseek-ai/dsh-deepseek-llm-api-extensions': _next,
    '@deepseek-ai/dsh-plugin-package-inventory-deepseek': _next,
  },
  'peerDependencies': <String, String>{'@deepseek-ai/cordis': '~4.2.1'},
};

Map<String, Map<String, Object?>> _assetRc4Fixtures() =>
    <String, Map<String, Object?>>{
      '@deepseek-ai/dsh-cmdline': _realCmdlineRc4(),
      '@deepseek-ai/dsh-agent': _realAgentRc4(),
      '@deepseek-ai/dsh-app-boot': _realAppBootRc4(),
      '@deepseek-ai/dsh-http-proxy': _realHttpProxyRc4(),
      '@deepseek-ai/dsh-sdk-minimal': _realSdkMinimalRc4(),
    };

/// 上述五个子包在真实 0.3.0-rc.3 package.json 中的依赖三表。
Map<String, Map<String, Map<String, String>>> _realRc3DependencyTables() {
  Map<String, String> pins(Iterable<String> names) => <String, String>{
    for (final name in names) name: _baseline,
  };
  return <String, Map<String, Map<String, String>>>{
    '@deepseek-ai/dsh-cmdline': <String, Map<String, String>>{
      'dependencies': const <String, String>{},
      'optionalDependencies': const <String, String>{},
      'peerDependencies': <String, String>{
        '@deepseek-ai/cordis': '~4.2.1',
        '@deepseek-ai/cordis-plugin-loader': '~1.2.1',
      },
    },
    '@deepseek-ai/dsh-agent': <String, Map<String, String>>{
      'dependencies': <String, String>{
        '@deepseek-ai/dsh-brand': _baseline,
        'zod': '4.6.6',
      },
      'optionalDependencies': const <String, String>{},
      'peerDependencies': <String, String>{
        '@deepseek-ai/cordis': '~4.2.1',
        ...pins(<String>[
          '@deepseek-ai/dsh-llm',
          '@deepseek-ai/dsh-scope',
          '@deepseek-ai/dsh-session',
          '@deepseek-ai/dsh-workspace',
          '@deepseek-ai/dsh-util-values',
          '@deepseek-ai/dsh-session-data',
          '@deepseek-ai/dsh-system-prompt',
          '@deepseek-ai/dsh-typert-protocol',
          '@deepseek-ai/dsh-session-projection',
        ]),
      },
    },
    '@deepseek-ai/dsh-app-boot': <String, Map<String, String>>{
      'dependencies': <String, String>{
        ...pins(<String>[
          '@deepseek-ai/dsh-atomic-write',
          '@deepseek-ai/dsh-native-command',
          '@deepseek-ai/dsh-official-bundles',
          '@deepseek-ai/dsh-package-manifest',
        ]),
        '@eslint-community/regexpp': '^4.12.2',
        'ajv': '^8.20.0',
        'node-addon-require-builtin': '^0.1.10',
        'resolve.exports': '^2.0.3',
        'semver': '^7.8.5',
        'yaml': '^2.8.1',
      },
      'optionalDependencies': const <String, String>{},
      'peerDependencies': <String, String>{
        '@deepseek-ai/cordis': '~4.2.1',
        '@deepseek-ai/cordis-plugin-group': '~1.2.1',
        '@deepseek-ai/cordis-plugin-include': '~1.2.1',
        '@deepseek-ai/cordis-plugin-loader': '~1.2.1',
        '@deepseek-ai/dsh-home-paths': _baseline,
        '@deepseek-ai/dsh-launch-environment': _baseline,
      },
    },
    '@deepseek-ai/dsh-http-proxy': <String, Map<String, String>>{
      'dependencies': <String, String>{'undici': '8.12.4'},
      'optionalDependencies': const <String, String>{},
      'peerDependencies': <String, String>{'@deepseek-ai/cordis': '~4.2.1'},
    },
    '@deepseek-ai/dsh-sdk-minimal': <String, Map<String, String>>{
      'dependencies': <String, String>{
        '@deepseek-ai/cordis-plugin-timer': '~1.3.1',
        ...pins(<String>[
          '@deepseek-ai/dsh-agent',
          '@deepseek-ai/dsh-agent-loop',
          '@deepseek-ai/dsh-attachment-local',
          '@deepseek-ai/dsh-compaction-basic',
          '@deepseek-ai/dsh-compaction-image-offload',
          '@deepseek-ai/dsh-deepseek-llm-api-extensions',
          '@deepseek-ai/dsh-jobs-local',
          '@deepseek-ai/dsh-llm',
          '@deepseek-ai/dsh-llm-deepseek-api-key',
          '@deepseek-ai/dsh-llm-retry',
          '@deepseek-ai/dsh-mcp-resources',
          '@deepseek-ai/dsh-plugin-package-inventory-deepseek',
          '@deepseek-ai/dsh-sandbox-local',
          '@deepseek-ai/dsh-sandbox-policy',
          '@deepseek-ai/dsh-sdk-app',
          '@deepseek-ai/dsh-sdk-jsonrpc-server',
          '@deepseek-ai/dsh-session-checkpoint-policy',
          '@deepseek-ai/dsh-session-data-persisted',
          '@deepseek-ai/dsh-session-log-deepseek',
          '@deepseek-ai/dsh-session-persistence-jsonl',
          '@deepseek-ai/dsh-session-projection',
          '@deepseek-ai/dsh-session-store',
          '@deepseek-ai/dsh-session-title',
          '@deepseek-ai/dsh-subprocess-local',
          '@deepseek-ai/dsh-system-prompt',
          '@deepseek-ai/dsh-terminal',
          '@deepseek-ai/dsh-terminal-bash',
          '@deepseek-ai/dsh-token-meter',
          '@deepseek-ai/dsh-tool-bash-persistent',
          '@deepseek-ai/dsh-tool-registry-native',
          '@deepseek-ai/dsh-tool-fs',
          '@deepseek-ai/dsh-tool-pwsh-persistent',
          '@deepseek-ai/dsh-tools',
          '@deepseek-ai/dsh-working-directory',
          '@deepseek-ai/dsh-working-directory-context',
          '@deepseek-ai/dsh-fs-local',
          '@deepseek-ai/dsh-deepseek-auth',
        ]),
      },
      'optionalDependencies': const <String, String>{},
      'peerDependencies': <String, String>{'@deepseek-ai/cordis': '~4.2.1'},
    },
  };
}

const String _assetLockPath = 'assets/dsh/android-dsh-lock.json';

List<Map<String, dynamic>> _readAssetLockPackages() {
  final lock = jsonDecode(
    File(_assetLockPath).readAsStringSync(),
  ) as Map<String, dynamic>;
  return (lock['packages'] as List<dynamic>).cast<Map<String, dynamic>>();
}

Map<String, String> _stringTable(Object? raw) => <String, String>{
  for (final entry in (raw as Map).entries)
    entry.key as String: entry.value as String,
};

Future<void> _expectRejected({
  required Map<String, Object?> manifest,
  Map<String, Object?>? lockEntry,
  String? messageContains,
  AndroidDshUpgrade? upgrade,
  String baseline = _baseline,
  String next = _next,
}) async {
  final name = manifest['name'] as String;
  final entry =
      lockEntry ??
      _lockEntry(
        name,
        dependencies: _stringMap(manifest['dependencies']),
        optionalDependencies: _stringMap(manifest['optionalDependencies']),
        peerDependencies: _stringMap(manifest['peerDependencies']),
      );
  final transport = _FakeTransport((_) async => jsonEncode(manifest));
  final resolver =
      upgrade ??
      AndroidDshUpgrade(transport: transport, retryDelay: Duration.zero);
  await expectLater(
    () => resolver.resolve(
      packages: <dynamic>[entry],
      baselineVersion: baseline,
      version: next,
    ),
    throwsA(
      isA<AndroidDshCatalogException>().having(
        (error) => error.message,
        'message',
        contains(messageContains ?? 'rejected'),
      ),
    ),
  );
}

void main() {
  group('baseline copy', () {
    test(
      'version == baselineVersion copies array without network or checks',
      () async {
        final transport = _FakeTransport(
          (_) async => fail('transport must not be called for baseline copy'),
        );
        final upgrade = AndroidDshUpgrade(transport: transport);
        final original = <dynamic>[
          <String, Object?>{'raw': 'not even validated'},
          _lockEntry('@deepseek-ai/dsh-headless'),
          <String, Object?>{'name': 'third-party', 'version': '1.0.0'},
        ];
        final snapshot = List<dynamic>.of(original);
        final progress = <String>[];

        final result = await upgrade.resolve(
          packages: original,
          baselineVersion: _baseline,
          version: _baseline,
          onProgress: (completed, total) => progress.add('$completed/$total'),
        );

        expect(transport.requests, isEmpty);
        expect(progress, isEmpty);
        expect(result, isNot(same(original)));
        expect(result, hasLength(original.length));
        for (var i = 0; i < original.length; i++) {
          expect(result[i], same(original[i]));
        }
        expect(original, snapshot);
      },
    );

    test('empty package list copies to empty list', () async {
      final transport = _FakeTransport(
        (_) async => fail('transport must not be called'),
      );
      final result = await AndroidDshUpgrade(transport: transport).resolve(
        packages: <dynamic>[],
        baselineVersion: _baseline,
        version: _baseline,
      );
      expect(result, isEmpty);
      expect(transport.requests, isEmpty);
    });

    test('no dsh targets keeps entries and reports 0/0', () async {
      final transport = _FakeTransport(
        (_) async => fail('transport must not be called'),
      );
      final thirdParty = _lockEntry('commander', version: '15.0.0');
      final main = _lockEntry('@deepseek-ai/dsh');
      final older = _lockEntry(
        '@deepseek-ai/dsh-headless',
        version: '0.3.0-rc.2',
      );
      final progress = <String>[];

      final result = await AndroidDshUpgrade(transport: transport).resolve(
        packages: <dynamic>[thirdParty, main, older],
        baselineVersion: _baseline,
        version: _next,
        onProgress: (completed, total) => progress.add('$completed/$total'),
      );

      expect(transport.requests, isEmpty);
      expect(progress, <String>['0/0']);
      expect(result, hasLength(3));
      expect(result[0], same(thirdParty));
      expect(result[1], same(main));
      expect(result[2], same(older));
    });
  });

  group('input validation', () {
    test('rejects non-canonical baselineVersion and version', () async {
      final transport = _FakeTransport((_) async => fail('no network'));
      final upgrade = AndroidDshUpgrade(transport: transport);
      final packages = <dynamic>[_lockEntry('@deepseek-ai/dsh-headless')];

      for (final bad in <String>[
        '',
        'latest',
        'v0.3.0-rc.3',
        '0.3',
        '0.3.0-beta.1',
        '0.3.0-rc.3+build',
        '0.3.0-rc.03',
        '01.3.0',
      ]) {
        await expectLater(
          () => upgrade.resolve(
            packages: packages,
            baselineVersion: bad,
            version: _next,
          ),
          throwsFormatException,
        );
        await expectLater(
          () => upgrade.resolve(
            packages: packages,
            baselineVersion: _baseline,
            version: bad,
          ),
          throwsFormatException,
        );
      }
      expect(transport.requests, isEmpty);
    });

    test('rejects more than maxPackages entries before network', () async {
      final transport = _FakeTransport((_) async => fail('no network'));
      final upgrade = AndroidDshUpgrade(transport: transport);
      final packages = List<dynamic>.generate(
        androidDshUpgradeMaxPackages + 1,
        (index) => _lockEntry('third-party-$index', version: '1.0.0'),
      );
      await expectLater(
        () => upgrade.resolve(
          packages: packages,
          baselineVersion: _baseline,
          version: _next,
        ),
        throwsFormatException,
      );
      expect(transport.requests, isEmpty);

      final smaller = AndroidDshUpgrade(transport: transport, maxPackages: 2);
      await expectLater(
        () => smaller.resolve(
          packages: packages.take(3).toList(),
          baselineVersion: _baseline,
          version: _next,
        ),
        throwsFormatException,
      );
      expect(transport.requests, isEmpty);
    });

    test('accepts boundary maxPackages = 1024', () async {
      final transport = _FakeTransport((_) async => fail('no network'));
      final upgrade = AndroidDshUpgrade(transport: transport);
      final packages = List<dynamic>.generate(
        androidDshUpgradeMaxPackages,
        (index) => _lockEntry('third-party-$index', version: '1.0.0'),
      );
      final result = await upgrade.resolve(
        packages: packages,
        baselineVersion: _baseline,
        version: _next,
      );
      expect(result, hasLength(androidDshUpgradeMaxPackages));
      expect(transport.requests, isEmpty);
    });

    test('constructor validates bounds', () {
      final transport = _FakeTransport((_) async => '');
      expect(
        () => AndroidDshUpgrade(transport: transport, maxConcurrency: 0),
        throwsArgumentError,
      );
      expect(
        () => AndroidDshUpgrade(transport: transport, maxConcurrency: 9),
        throwsArgumentError,
      );
      expect(
        () => AndroidDshUpgrade(transport: transport, maxRetries: -1),
        throwsArgumentError,
      );
      expect(
        () => AndroidDshUpgrade(transport: transport, maxRetries: 6),
        throwsArgumentError,
      );
      expect(
        () => AndroidDshUpgrade(
          transport: transport,
          retryDelay: const Duration(milliseconds: -1),
        ),
        throwsArgumentError,
      );
      expect(
        () => AndroidDshUpgrade(
          transport: transport,
          requestTimeout: Duration.zero,
        ),
        throwsArgumentError,
      );
      expect(
        () => AndroidDshUpgrade(
          transport: transport,
          totalTimeout: Duration.zero,
        ),
        throwsArgumentError,
      );
      expect(
        () => AndroidDshUpgrade(transport: transport, maxPackages: 0),
        throwsArgumentError,
      );
      expect(
        () => AndroidDshUpgrade(transport: transport, maxPackages: 1025),
        throwsArgumentError,
      );
      expect(
        () => AndroidDshUpgrade(transport: transport, nodeVersion: 'abc'),
        throwsArgumentError,
      );

      final defaults = AndroidDshUpgrade(transport: transport);
      expect(defaults.totalTimeout, const Duration(minutes: 10));
      expect(defaults.requestTimeout, const Duration(seconds: 20));
      expect(defaults.maxConcurrency, 6);
      expect(defaults.maxRetries, 2);

      final edge = AndroidDshUpgrade(
        transport: transport,
        maxConcurrency: 8,
        maxRetries: 5,
        maxPackages: 1024,
      );
      expect(edge.maxConcurrency, 8);
      expect(edge.maxRetries, 5);
      expect(edge.nodeVersion, androidEmbeddedNodeVersion);
      expect(androidDshUpgradeDefaultConcurrency, 6);
      expect(androidDshUpgradeMaxPackages, 1024);
    });

    test('rejects malformed entries and duplicate paths', () async {
      final transport = _FakeTransport((_) async => fail('no network'));
      final upgrade = AndroidDshUpgrade(transport: transport);

      Future<void> bad(List<dynamic> packages) => expectLater(
        () => upgrade.resolve(
          packages: packages,
          baselineVersion: _baseline,
          version: _next,
        ),
        throwsFormatException,
      );

      await bad(<dynamic>['not a map']);
      await bad(<dynamic>[
        <String, Object?>{'name': 'x', 'version': _baseline},
      ]);
      await bad(<dynamic>[
        <String, Object?>{'path': 'node_modules/x', 'version': _baseline},
      ]);
      await bad(<dynamic>[
        <String, Object?>{
          'path': 'node_modules/Other',
          'name': 'other',
          'version': _baseline,
        },
      ]);
      await bad(<dynamic>[
        <String, Object?>{
          'path': 'node_modules/other',
          'name': '@scope/other',
          'version': _baseline,
        },
      ]);
      await bad(<dynamic>[
        <String, Object?>{
          'path': '../node_modules/other',
          'name': 'other',
          'version': _baseline,
        },
      ]);
      await bad(<dynamic>[
        <String, Object?>{
          'path': 'node_modules/other/',
          'name': 'other',
          'version': _baseline,
        },
      ]);
      await bad(<dynamic>[
        <String, Object?>{
          'path': r'node_modules\other',
          'name': 'other',
          'version': _baseline,
        },
      ]);
      await bad(<dynamic>[
        _lockEntry('other', version: '1.0.0'),
        _lockEntry('other', version: '1.0.0'),
      ]);
      await bad(<dynamic>[
        _lockEntry('@deepseek-ai/dsh-headless', version: ''),
      ]);
      await bad(<dynamic>[
        _lockEntry('@deepseek-ai/dsh-Bad', version: _baseline),
      ]);
      await bad(<dynamic>[_lockEntry('@deepseek-ai/dsh-', version: _baseline)]);
      await bad(<dynamic>[
        _lockEntry(
          '@deepseek-ai/dsh-headless',
          dependencies: <String, String>{'@deepseek-ai/dsh-foo': '^0.3.0-rc.3'},
        ),
      ]);
      await bad(<dynamic>[
        _lockEntry(
          '@deepseek-ai/dsh-headless',
          dependencies: <String, String>{
            'left-pad': 'git+https://example.com/left-pad.git',
          },
        ),
      ]);
      await bad(<dynamic>[
        _lockEntry(
          '@deepseek-ai/dsh-headless',
          peerDependencies: <String, String>{'@deepseek-ai/dsh-foo': 'latest'},
        ),
      ]);
      expect(transport.requests, isEmpty);
    });
  });

  group('real npm metadata rc.3 -> rc.4', () {
    test(
      'upgrades real subpackages with canonical URIs and strict SRI',
      () async {
        final rc3 = <String, Map<String, Object?>>{
          '@deepseek-ai/dsh-headless': _realFixture(
            '@deepseek-ai/dsh-headless',
            _baseline,
          ),
          '@deepseek-ai/dsh-cua-mcp': _realFixture(
            '@deepseek-ai/dsh-cua-mcp',
            _baseline,
          ),
          '@deepseek-ai/dsh-experimental-tool-worktree': _realFixture(
            '@deepseek-ai/dsh-experimental-tool-worktree',
            _baseline,
          ),
        };
        final rc4 = <String, Map<String, Object?>>{
          for (final name in rc3.keys) name: _realFixture(name, _next),
        };
        final transport = _FakeTransport((uri) async {
          expect(uri.scheme, 'https');
          expect(uri.host, 'registry.npmjs.org');
          expect(uri.hasPort, isFalse);
          expect(uri.hasQuery, isFalse);
          expect(uri.hasFragment, isFalse);
          expect(uri.pathSegments, hasLength(2));
          final name = uri.pathSegments[0];
          final version = uri.pathSegments[1];
          expect(version, _next);
          final manifest = rc4[name];
          expect(manifest, isNotNull, reason: 'unexpected request $uri');
          return jsonEncode(manifest);
        });

        final commander = _lockEntry(
          'commander',
          version: '15.0.0',
          dependencies: const <String, String>{},
        );
        final schemastery = _lockEntry(
          '@deepseek-ai/schemastery',
          version: '3.20.1',
        );
        final mcpServer = _lockEntry(
          '@modelcontextprotocol/server',
          version: '2.2.0',
        );
        final mainPackage = _lockEntry('@deepseek-ai/dsh');
        final olderSubpackage = _lockEntry(
          '@deepseek-ai/dsh-util-values',
          version: '0.3.0-rc.2',
        );

        final packages = <dynamic>[
          mainPackage,
          commander,
          _lockFromManifest(rc3['@deepseek-ai/dsh-headless']!),
          schemastery,
          _lockFromManifest(rc3['@deepseek-ai/dsh-cua-mcp']!),
          olderSubpackage,
          mcpServer,
          _lockFromManifest(
            rc3['@deepseek-ai/dsh-experimental-tool-worktree']!,
          ),
        ];
        final progress = <String>[];

        final result = await AndroidDshUpgrade(transport: transport).resolve(
          packages: packages,
          baselineVersion: _baseline,
          version: _next,
          onProgress: (completed, total) => progress.add('$completed/$total'),
        );

        expect(transport.requests, hasLength(3));
        expect(
          transport.requests.map((uri) => uri.toString()).toSet(),
          <String>{
            'https://registry.npmjs.org/@deepseek-ai%2Fdsh-headless/0.3.0-rc.4',
            'https://registry.npmjs.org/@deepseek-ai%2Fdsh-cua-mcp/0.3.0-rc.4',
            'https://registry.npmjs.org/@deepseek-ai%2Fdsh-experimental-tool-worktree/0.3.0-rc.4',
          },
        );
        expect(progress.first, '0/3');
        expect(progress.last, '3/3');
        expect(progress, hasLength(4));
        expect(result, hasLength(packages.length));
        expect(result[0], same(mainPackage));
        expect(result[1], same(commander));
        expect(result[3], same(schemastery));
        expect(result[5], same(olderSubpackage));
        expect(result[6], same(mcpServer));

        for (final index in <int>[2, 4, 7]) {
          final entry = result[index] as Map<String, dynamic>;
          final name = entry['name'] as String;
          final expected = rc4[name]!;
          final dist = expected['dist'] as Map<String, Object?>;
          expect(entry.keys.toSet(), <String>{
            'path',
            'name',
            'version',
            'uri',
            'integrity',
            'license',
            'dependencies',
            'optionalDependencies',
            'peerDependencies',
          });
          expect(entry['path'], 'node_modules/$name');
          expect(entry['name'], name);
          expect(entry['version'], _next);
          expect(entry['uri'], dist['tarball']);
          expect(entry['integrity'], dist['integrity']);
          expect(entry['license'], 'MIT');
          expect(entry['dependencies'], expected['dependencies']);
          expect(
            entry['optionalDependencies'],
            expected['optionalDependencies'] ?? const <String, String>{},
          );
          expect(entry['peerDependencies'], expected['peerDependencies']);
        }

        final cua = result[4] as Map<String, dynamic>;
        expect(
          (cua['optionalDependencies'] as Map<String, String>).keys,
          <String>{
            '@deepseek-ai/dsh-cua-macos',
            '@deepseek-ai/dsh-cua-windows',
          },
        );
        expect(
          (cua['optionalDependencies']
              as Map<String, String>)['@deepseek-ai/dsh-cua-macos'],
          _next,
        );
      },
    );

    test(
      'real main package engines range accepts default Node 24.24.0',
      () async {
        const nodeRange = '^24.22.3 || >=26.13.1';
        final manifest = _manifest(
          name: '@deepseek-ai/dsh-headless',
          version: _next,
          engines: <String, Object?>{'node': nodeRange},
        );
        final lock = _lockEntry('@deepseek-ai/dsh-headless');

        final transport = _FakeTransport((_) async => jsonEncode(manifest));
        final result = await AndroidDshUpgrade(transport: transport).resolve(
          packages: <dynamic>[lock],
          baselineVersion: _baseline,
          version: _next,
        );
        expect(result, hasLength(1));
        expect((result.single as Map)['version'], _next);

        await _expectRejected(
          manifest: manifest,
          lockEntry: lock,
          upgrade: AndroidDshUpgrade(
            transport: _FakeTransport((_) async => jsonEncode(manifest)),
            nodeVersion: '25.0.0',
            retryDelay: Duration.zero,
          ),
          messageContains: 'engines.node',
        );
      },
    );

    test(
      'third-party and non-baseline dsh lock values stay untouched',
      () async {
        final manifest = _manifest(
          name: '@deepseek-ai/dsh-headless',
          version: _next,
          dependencies: <String, String>{
            'commander': '^15.0.0',
            '@deepseek-ai/dsh-brand': _next,
            '@deepseek-ai/dsh-stable': '0.3.0-rc.2',
          },
        );
        final lock = _lockEntry(
          '@deepseek-ai/dsh-headless',
          dependencies: <String, String>{
            'commander': '^15.0.0',
            '@deepseek-ai/dsh-brand': _baseline,
            '@deepseek-ai/dsh-stable': '0.3.0-rc.2',
          },
        );
        final transport = _FakeTransport((_) async => jsonEncode(manifest));
        final result = await AndroidDshUpgrade(transport: transport).resolve(
          packages: <dynamic>[lock],
          baselineVersion: _baseline,
          version: _next,
        );
        final entry = result.single as Map<String, dynamic>;
        expect(entry['dependencies'], <String, String>{
          'commander': '^15.0.0',
          '@deepseek-ai/dsh-brand': _next,
          '@deepseek-ai/dsh-stable': '0.3.0-rc.2',
        });
      },
    );
  });

  group('dependency graph verification', () {
    test(
      'accepts npm lock optional overlap dedup when manifest lists both',
      () async {
        final manifest = _manifest(
          name: '@deepseek-ai/dsh-headless',
          version: _next,
          dependencies: <String, String>{
            'commander': '^15.0.0',
            '@deepseek-ai/dsh-foo': _next,
          },
          optionalDependencies: <String, String>{'@deepseek-ai/dsh-foo': _next},
        );
        final lock = _lockEntry(
          '@deepseek-ai/dsh-headless',
          dependencies: <String, String>{'commander': '^15.0.0'},
          optionalDependencies: <String, String>{
            '@deepseek-ai/dsh-foo': _baseline,
          },
        );
        final transport = _FakeTransport((_) async => jsonEncode(manifest));
        final result = await AndroidDshUpgrade(transport: transport).resolve(
          packages: <dynamic>[lock],
          baselineVersion: _baseline,
          version: _next,
        );
        final entry = result.single as Map<String, dynamic>;
        expect(entry['dependencies'], <String, String>{
          'commander': '^15.0.0',
          '@deepseek-ai/dsh-foo': _next,
        });
        expect(entry['optionalDependencies'], <String, String>{
          '@deepseek-ai/dsh-foo': _next,
        });
      },
    );

    test(
      'accepts lock overlap dedup when baseline kept key in both maps',
      () async {
        final manifest = _manifest(
          name: '@deepseek-ai/dsh-headless',
          version: _next,
          dependencies: <String, String>{
            '@deepseek-ai/dsh-foo': _next,
            'commander': '^15.0.0',
          },
          optionalDependencies: <String, String>{'@deepseek-ai/dsh-foo': _next},
        );
        final lock = _lockEntry(
          '@deepseek-ai/dsh-headless',
          dependencies: <String, String>{
            '@deepseek-ai/dsh-foo': _baseline,
            'commander': '^15.0.0',
          },
          optionalDependencies: <String, String>{
            '@deepseek-ai/dsh-foo': _baseline,
          },
        );
        final transport = _FakeTransport((_) async => jsonEncode(manifest));
        final result = await AndroidDshUpgrade(transport: transport).resolve(
          packages: <dynamic>[lock],
          baselineVersion: _baseline,
          version: _next,
        );
        expect((result.single as Map)['version'], _next);
      },
    );

    test('rejects required/optional promotion or demotion', () async {
      final baseManifest = _manifest(
        name: '@deepseek-ai/dsh-headless',
        version: _next,
        optionalDependencies: <String, String>{'commander': '^15.0.0'},
      );
      await _expectRejected(
        manifest: baseManifest,
        lockEntry: _lockEntry(
          '@deepseek-ai/dsh-headless',
          dependencies: <String, String>{'commander': '^15.0.0'},
        ),
        messageContains: 'must stay required',
      );

      final requiredManifest = _manifest(
        name: '@deepseek-ai/dsh-headless',
        version: _next,
        dependencies: <String, String>{'commander': '^15.0.0'},
      );
      await _expectRejected(
        manifest: requiredManifest,
        lockEntry: _lockEntry(
          '@deepseek-ai/dsh-headless',
          optionalDependencies: <String, String>{'commander': '^15.0.0'},
        ),
        messageContains: 'must stay optional',
      );
    });

    test('rejects new, removed, or changed dependencies', () async {
      final lock = _lockEntry(
        '@deepseek-ai/dsh-headless',
        dependencies: <String, String>{
          'commander': '^15.0.0',
          '@deepseek-ai/dsh-brand': _baseline,
        },
        optionalDependencies: <String, String>{
          '@deepseek-ai/dsh-opt': _baseline,
        },
        peerDependencies: <String, String>{
          '@deepseek-ai/cordis': '~4.2.1',
          '@deepseek-ai/dsh-peer': _baseline,
        },
      );

      await _expectRejected(
        manifest: _manifest(
          name: '@deepseek-ai/dsh-headless',
          version: _next,
          dependencies: <String, String>{
            'commander': '^15.0.0',
            '@deepseek-ai/dsh-brand': _next,
            'left-pad': '^1.3.0',
          },
          optionalDependencies: <String, String>{'@deepseek-ai/dsh-opt': _next},
          peerDependencies: <String, String>{
            '@deepseek-ai/cordis': '~4.2.1',
            '@deepseek-ai/dsh-peer': _next,
          },
        ),
        lockEntry: lock,
        messageContains: 'is a new dependency',
      );

      await _expectRejected(
        manifest: _manifest(
          name: '@deepseek-ai/dsh-headless',
          version: _next,
          dependencies: <String, String>{'commander': '^15.0.0'},
          optionalDependencies: <String, String>{'@deepseek-ai/dsh-opt': _next},
          peerDependencies: <String, String>{
            '@deepseek-ai/cordis': '~4.2.1',
            '@deepseek-ai/dsh-peer': _next,
          },
        ),
        lockEntry: lock,
        messageContains: 'is missing or changed',
      );

      await _expectRejected(
        manifest: _manifest(
          name: '@deepseek-ai/dsh-headless',
          version: _next,
          dependencies: <String, String>{
            'commander': '^15.0.1',
            '@deepseek-ai/dsh-brand': _next,
          },
          optionalDependencies: <String, String>{'@deepseek-ai/dsh-opt': _next},
          peerDependencies: <String, String>{
            '@deepseek-ai/cordis': '~4.2.1',
            '@deepseek-ai/dsh-peer': _next,
          },
        ),
        lockEntry: lock,
        messageContains: 'changed from',
      );

      await _expectRejected(
        manifest: _manifest(
          name: '@deepseek-ai/dsh-headless',
          version: _next,
          dependencies: <String, String>{
            'commander': '^15.0.0',
            '@deepseek-ai/dsh-brand': _baseline,
          },
          optionalDependencies: <String, String>{'@deepseek-ai/dsh-opt': _next},
          peerDependencies: <String, String>{
            '@deepseek-ai/cordis': '~4.2.1',
            '@deepseek-ai/dsh-peer': _next,
          },
        ),
        lockEntry: lock,
        messageContains: 'changed from',
      );

      await _expectRejected(
        manifest: _manifest(
          name: '@deepseek-ai/dsh-headless',
          version: _next,
          dependencies: <String, String>{
            'commander': '^15.0.0',
            '@deepseek-ai/dsh-brand': _next,
          },
          optionalDependencies: <String, String>{'@deepseek-ai/dsh-opt': _next},
          peerDependencies: <String, String>{
            '@deepseek-ai/cordis': '~4.2.1',
            '@deepseek-ai/dsh-peer': '^0.3.0-rc.4',
          },
        ),
        lockEntry: lock,
        messageContains: 'exact canonical version pin',
      );

      await _expectRejected(
        manifest: _manifest(
          name: '@deepseek-ai/dsh-headless',
          version: _next,
          dependencies: <String, String>{
            'commander': '^15.0.0',
            '@deepseek-ai/dsh-brand': _next,
          },
          optionalDependencies: <String, String>{'@deepseek-ai/dsh-opt': _next},
          peerDependencies: <String, String>{
            '@deepseek-ai/cordis': '~4.2.1',
            '@deepseek-ai/dsh-peer': _next,
            '@deepseek-ai/dsh-extra': _next,
          },
        ),
        lockEntry: lock,
        messageContains: 'peerDependencies changed',
      );

      await _expectRejected(
        manifest: _manifest(
          name: '@deepseek-ai/dsh-headless',
          version: _next,
          dependencies: <String, String>{
            'commander': '^15.0.0',
            '@deepseek-ai/dsh-brand': _next,
          },
          optionalDependencies: <String, String>{
            '@deepseek-ai/dsh-opt': _next,
            '@deepseek-ai/dsh-extra': _next,
          },
          peerDependencies: <String, String>{
            '@deepseek-ai/cordis': '~4.2.1',
            '@deepseek-ai/dsh-peer': _next,
          },
        ),
        lockEntry: lock,
        messageContains: 'is a new dependency',
      );
    });

    test('rejects non-registry or alias specifiers in new metadata', () async {
      for (final spec in <String>[
        'https://example.com/a.tgz',
        'git+https://github.com/a/b.git',
        'file:../a',
        'link:../a',
        'npm:other@1.0.0',
        'workspace:*',
        'latest',
        '>=1.0.0 ||',
        '1.0.0 ..2.0.0',
      ]) {
        await _expectRejected(
          manifest: _manifest(
            name: '@deepseek-ai/dsh-headless',
            version: _next,
            dependencies: <String, String>{'commander': spec},
          ),
          lockEntry: _lockEntry(
            '@deepseek-ai/dsh-headless',
            dependencies: <String, String>{'commander': '^15.0.0'},
          ),
          messageContains: 'rejected',
        );
      }

      final valid = _manifest(
        name: '@deepseek-ai/dsh-headless',
        version: _next,
        dependencies: <String, String>{
          'commander': '^15.0.0',
          'range-a': '>=1.0.0 <2.0.0',
          'range-b': '1.x || 2.x',
          'range-c': '*',
        },
      );
      final transport = _FakeTransport((_) async => jsonEncode(valid));
      final result = await AndroidDshUpgrade(transport: transport).resolve(
        packages: <dynamic>[
          _lockEntry(
            '@deepseek-ai/dsh-headless',
            dependencies: <String, String>{
              'commander': '^15.0.0',
              'range-a': '>=1.0.0 <2.0.0',
              'range-b': '1.x || 2.x',
              'range-c': '*',
            },
          ),
        ],
        baselineVersion: _baseline,
        version: _next,
      );
      expect((result.single as Map)['version'], _next);
    });
  });

  group('strict manifest validation', () {
    test('rejects name, version, license, and deprecated mismatches', () async {
      await _expectRejected(
        manifest: _manifest(name: '@deepseek-ai/dsh-other', version: _next),
        lockEntry: _lockEntry('@deepseek-ai/dsh-headless'),
        messageContains: 'name mismatch',
      );
      await _expectRejected(
        manifest: _manifest(
          name: '@deepseek-ai/dsh-headless',
          version: _baseline,
        ),
        messageContains: 'version mismatch',
      );
      for (final license in <Object?>[
        null,
        'Apache-2.0',
        'mit',
        '',
        <String, Object?>{'type': 'MIT'},
      ]) {
        await _expectRejected(
          manifest: _manifest(
            name: '@deepseek-ai/dsh-headless',
            version: _next,
            license: license,
          ),
          messageContains: 'license must be MIT',
        );
      }
      await _expectRejected(
        manifest: _manifest(
          name: '@deepseek-ai/dsh-headless',
          version: _next,
          deprecated: 'use newer version',
        ),
        messageContains: 'deprecated',
      );
      await _expectRejected(
        manifest: _manifest(
          name: '@deepseek-ai/dsh-headless',
          version: _next,
          deprecated: true,
        ),
        messageContains: 'deprecated',
      );

      final emptyDeprecated = _manifest(
        name: '@deepseek-ai/dsh-headless',
        version: _next,
        deprecated: '',
      );
      final transport = _FakeTransport(
        (_) async => jsonEncode(emptyDeprecated),
      );
      final result = await AndroidDshUpgrade(transport: transport).resolve(
        packages: <dynamic>[_lockEntry('@deepseek-ai/dsh-headless')],
        baselineVersion: _baseline,
        version: _next,
      );
      expect((result.single as Map)['version'], _next);
    });

    test('rejects bundled dependencies', () async {
      for (final bundled in <Object?>[
        <String>['@deepseek-ai/dsh-foo'],
        true,
        <String, Object?>{'a': '1.0.0'},
      ]) {
        await _expectRejected(
          manifest: _manifest(
            name: '@deepseek-ai/dsh-headless',
            version: _next,
            bundledDependencies: bundled,
          ),
          messageContains: 'bundled dependencies',
        );
      }
      for (final bundled in <Object?>[<String>[], false]) {
        final manifest = _manifest(
          name: '@deepseek-ai/dsh-headless',
          version: _next,
          bundledDependencies: bundled,
        );
        final transport = _FakeTransport((_) async => jsonEncode(manifest));
        final result = await AndroidDshUpgrade(transport: transport).resolve(
          packages: <dynamic>[_lockEntry('@deepseek-ai/dsh-headless')],
          baselineVersion: _baseline,
          version: _next,
        );
        expect((result.single as Map)['version'], _next);
      }
    });

    test('rejects non-canonical tarball URLs', () async {
      const name = '@deepseek-ai/dsh-headless';
      for (final tarball in <String>[
        _tarball(name, _next).replaceFirst('https://', 'http://'),
        _tarball(
          name,
          _next,
        ).replaceFirst('registry.npmjs.org', 'evil.example'),
        _tarball(
          name,
          _next,
        ).replaceFirst('registry.npmjs.org', 'registry.npmjs.org:8443'),
        _tarball(name, _next).replaceFirst('https://', 'https://user:pass@'),
        '${_tarball(name, _next)}?x=1',
        '${_tarball(name, _next)}#frag',
        _tarball(name, _baseline),
        _tarball('@deepseek-ai/dsh-other', _next),
        'https://registry.npmjs.org/@deepseek-ai/dsh-headless/-/dsh-headless-0.3.0-rc.4.TGZ',
        'https://registry.npmjs.org/@deepseek-ai%2Fdsh-headless/-/dsh-headless-0.3.0-rc.4.tgz',
      ]) {
        await _expectRejected(
          manifest: _manifest(name: name, version: _next, tarball: tarball),
          messageContains: 'dist.tarball',
        );
      }
      await _expectRejected(
        manifest: _manifest(
          name: name,
          version: _next,
          distOverrides: <String, Object?>{'tarball': 42},
        ),
        messageContains: 'dist.tarball',
      );
    });

    test('rejects non-sha512 or malformed integrity values', () async {
      const name = '@deepseek-ai/dsh-headless';
      final valid = _defaultIntegrity(name, _next);
      final body = valid.substring('sha512-'.length);
      for (final integrity in <String>[
        'sha1-${base64Encode(utf8.encode('01234567890123456789'))}',
        'sha256-${base64Encode(utf8.encode('0' * 32))}',
        'sha512-',
        'sha512-abc',
        'sha512-$body=',
        'sha512-$body\$extra',
        body,
        'SHA512-$body',
        'sha512-$body ',
      ]) {
        await _expectRejected(
          manifest: _manifest(name: name, version: _next, integrity: integrity),
          messageContains: 'dist.integrity',
        );
      }
      await _expectRejected(
        manifest: _manifest(
          name: name,
          version: _next,
          distOverrides: <String, Object?>{'integrity': null},
        ),
        messageContains: 'dist.integrity',
      );
      await _expectRejected(
        manifest: _manifest(
          name: name,
          version: _next,
          distOverrides: <String, Object?>{'integrity': 123},
        ),
        messageContains: 'dist.integrity',
      );
    });

    test('rejects invalid dist size fields', () async {
      const name = '@deepseek-ai/dsh-headless';
      for (final value in <Object?>[0, -1, '1024', 1.5, true]) {
        await _expectRejected(
          manifest: _manifest(name: name, version: _next, unpackedSize: value),
          messageContains: 'dist.unpackedSize',
        );
        await _expectRejected(
          manifest: _manifest(name: name, version: _next, fileCount: value),
          messageContains: 'dist.fileCount',
        );
      }
      final manifest = _manifest(
        name: name,
        version: _next,
        unpackedSize: null,
        fileCount: null,
      );
      final transport = _FakeTransport((_) async => jsonEncode(manifest));
      final result = await AndroidDshUpgrade(transport: transport).resolve(
        packages: <dynamic>[_lockEntry(name)],
        baselineVersion: _baseline,
        version: _next,
      );
      expect((result.single as Map)['version'], _next);
    });

    test('rejects os/cpu restrictions and malformed engines', () async {
      const name = '@deepseek-ai/dsh-headless';
      await _expectRejected(
        manifest: _manifest(name: name, version: _next, os: <String>['darwin']),
        messageContains: 'os restrictions',
      );
      await _expectRejected(
        manifest: _manifest(name: name, version: _next, cpu: <String>['arm64']),
        messageContains: 'cpu restrictions',
      );
      await _expectRejected(
        manifest: _manifest(name: name, version: _next, os: 'linux'),
        messageContains: 'os must be a list',
      );
      await _expectRejected(
        manifest: _manifest(name: name, version: _next, cpu: 64),
        messageContains: 'cpu must be a list',
      );
      await _expectRejected(
        manifest: _manifest(
          name: name,
          version: _next,
          engines: <String>['node>=24'],
        ),
        messageContains: 'engines must be an object',
      );
      await _expectRejected(
        manifest: _manifest(
          name: name,
          version: _next,
          engines: <String, Object?>{'node': 24},
        ),
        messageContains: 'engines.node must be a non-empty string',
      );
      await _expectRejected(
        manifest: _manifest(
          name: name,
          version: _next,
          engines: <String, Object?>{'': '24'},
        ),
        messageContains: 'engines keys must be non-empty strings',
      );
      await _expectRejected(
        manifest: _manifest(
          name: name,
          version: _next,
          engines: <String, Object?>{'node': '>=26.13.1'},
        ),
        messageContains: 'engines.node',
      );
      await _expectRejected(
        manifest: _manifest(
          name: name,
          version: _next,
          engines: <String, Object?>{'node': 'not a range'},
        ),
        messageContains: 'engines.node',
      );

      for (final range in <String>[
        '>=24.0.0',
        '^24.22.3',
        '24.x',
        '>=22 <25',
        '24.24.0',
        '~24.24.0',
        '^24.22.3 || >=26.13.1',
        '>=24.22.3 <25.0.0',
      ]) {
        final manifest = _manifest(
          name: name,
          version: _next,
          engines: <String, Object?>{'node': range, 'npm': '>=10'},
        );
        final transport = _FakeTransport((_) async => jsonEncode(manifest));
        final result = await AndroidDshUpgrade(transport: transport).resolve(
          packages: <dynamic>[_lockEntry(name)],
          baselineVersion: _baseline,
          version: _next,
        );
        expect(
          (result.single as Map)['version'],
          _next,
          reason: 'range $range should accept $androidEmbeddedNodeVersion',
        );
      }

      for (final os in <Object?>[<String>[], null]) {
        final manifest = _manifest(name: name, version: _next, os: os);
        final transport = _FakeTransport((_) async => jsonEncode(manifest));
        final result = await AndroidDshUpgrade(transport: transport).resolve(
          packages: <dynamic>[_lockEntry(name)],
          baselineVersion: _baseline,
          version: _next,
        );
        expect((result.single as Map)['version'], _next);
      }
    });

    test('rejects non-object JSON and invalid JSON', () async {
      for (final text in <String>[
        'not-json',
        '[]',
        '"string"',
        'null',
        '{"name":',
      ]) {
        final transport = _FakeTransport((_) async => text);
        final upgrade = AndroidDshUpgrade(
          transport: transport,
          retryDelay: Duration.zero,
        );
        await expectLater(
          () => upgrade.resolve(
            packages: <dynamic>[_lockEntry('@deepseek-ai/dsh-headless')],
            baselineVersion: _baseline,
            version: _next,
          ),
          throwsA(isA<AndroidDshCatalogException>()),
        );
        expect(
          transport.requests,
          hasLength(1),
          reason: 'invalid JSON is not transient: $text',
        );
      }
    });

    test('validates peerDependenciesMeta structure', () async {
      const name = '@deepseek-ai/dsh-headless';
      final lock = _lockEntry(
        name,
        peerDependencies: <String, String>{'@deepseek-ai/cordis': '~4.2.1'},
      );
      await _expectRejected(
        manifest: _manifest(
          name: name,
          version: _next,
          peerDependencies: <String, String>{'@deepseek-ai/cordis': '~4.2.1'},
          peerDependenciesMeta: <String, Object?>{
            '@deepseek-ai/dsh-unknown': <String, Object?>{'optional': true},
          },
        ),
        lockEntry: lock,
        messageContains: 'not a declared peer dependency',
      );
      await _expectRejected(
        manifest: _manifest(
          name: name,
          version: _next,
          peerDependencies: <String, String>{'@deepseek-ai/cordis': '~4.2.1'},
          peerDependenciesMeta: <String, Object?>{
            '@deepseek-ai/cordis': <String, Object?>{'optional': 'yes'},
          },
        ),
        lockEntry: lock,
        messageContains: 'must be a boolean',
      );
      await _expectRejected(
        manifest: _manifest(
          name: name,
          version: _next,
          peerDependencies: <String, String>{'@deepseek-ai/cordis': '~4.2.1'},
          peerDependenciesMeta: <String, Object?>{
            '@deepseek-ai/cordis': <String, Object?>{'other': true},
          },
        ),
        lockEntry: lock,
        messageContains: 'unsupported key',
      );
      await _expectRejected(
        manifest: _manifest(
          name: name,
          version: _next,
          peerDependencies: <String, String>{'@deepseek-ai/cordis': '~4.2.1'},
          peerDependenciesMeta: <String, Object?>{'@deepseek-ai/cordis': true},
        ),
        lockEntry: lock,
        messageContains: 'must be an object',
      );

      final valid = _manifest(
        name: name,
        version: _next,
        peerDependencies: <String, String>{'@deepseek-ai/cordis': '~4.2.1'},
        peerDependenciesMeta: <String, Object?>{
          '@deepseek-ai/cordis': <String, Object?>{'optional': true},
        },
      );
      final transport = _FakeTransport((_) async => jsonEncode(valid));
      final result = await AndroidDshUpgrade(transport: transport).resolve(
        packages: <dynamic>[lock],
        baselineVersion: _baseline,
        version: _next,
      );
      expect((result.single as Map)['version'], _next);
    });
  });

  group('network behavior', () {
    test('bounds batch concurrency to maxConcurrency (default 6)', () async {
      const count = 20;
      final release = Completer<void>();
      var started = 0;
      final transport = _FakeTransport((uri) async {
        started++;
        if (started >= 6 && !release.isCompleted) release.complete();
        await release.future;
        final name = uri.pathSegments[0];
        return jsonEncode(_manifest(name: name, version: _next));
      });

      final packages = List<dynamic>.generate(
        count,
        (index) => _lockEntry('@deepseek-ai/dsh-p$index'),
      );
      final result = await AndroidDshUpgrade(
        transport: transport,
      ).resolve(packages: packages, baselineVersion: _baseline, version: _next);

      expect(result, hasLength(count));
      expect(transport.requests, hasLength(count));
      expect(transport.maxActive, 6);
      for (final entry in result) {
        expect((entry as Map)['version'], _next);
      }
    });

    test('respects custom maxConcurrency = 1', () async {
      var activeNow = 0;
      var peak = 0;
      final transport = _FakeTransport((uri) async {
        activeNow++;
        if (activeNow > peak) peak = activeNow;
        await Future<void>.delayed(Duration.zero);
        activeNow--;
        final name = uri.pathSegments[0];
        return jsonEncode(_manifest(name: name, version: _next));
      });
      final result =
          await AndroidDshUpgrade(
            transport: transport,
            maxConcurrency: 1,
          ).resolve(
            packages: List<dynamic>.generate(
              4,
              (index) => _lockEntry('@deepseek-ai/dsh-s$index'),
            ),
            baselineVersion: _baseline,
            version: _next,
          );
      expect(peak, 1);
      expect(result, hasLength(4));
      expect(transport.maxActive, 1);
    });

    test('retries transient failures up to maxRetries then succeeds', () async {
      var attempt = 0;
      final transport = _FakeTransport((uri) async {
        attempt++;
        if (attempt == 1) {
          throw const SocketException('connection reset');
        }
        if (attempt == 2) {
          throw AndroidDshCatalogException(
            'temporary metadata failure',
            cause: const HttpException('service unavailable'),
          );
        }
        final name = uri.pathSegments[0];
        return jsonEncode(_manifest(name: name, version: _next));
      });

      final result =
          await AndroidDshUpgrade(
            transport: transport,
            maxRetries: 2,
            retryDelay: Duration.zero,
          ).resolve(
            packages: <dynamic>[_lockEntry('@deepseek-ai/dsh-headless')],
            baselineVersion: _baseline,
            version: _next,
          );

      expect(transport.requests, hasLength(3));
      expect((result.single as Map)['version'], _next);
    });

    test('fails after retries are exhausted with catalog exception', () async {
      final transport = _FakeTransport((_) async {
        throw const SocketException('offline');
      });
      final upgrade = AndroidDshUpgrade(
        transport: transport,
        maxRetries: 2,
        retryDelay: Duration.zero,
      );
      await expectLater(
        () => upgrade.resolve(
          packages: <dynamic>[_lockEntry('@deepseek-ai/dsh-headless')],
          baselineVersion: _baseline,
          version: _next,
        ),
        throwsA(
          isA<AndroidDshCatalogException>()
              .having((error) => error.message, 'message', contains('failed'))
              .having((error) => error.cause, 'cause', isA<SocketException>()),
        ),
      );
      expect(transport.requests, hasLength(3));
    });

    test('does not retry non-transient catalog errors', () async {
      final transport = _FakeTransport((_) async {
        throw AndroidDshCatalogException('permanent rejection');
      });
      final upgrade = AndroidDshUpgrade(
        transport: transport,
        maxRetries: 3,
        retryDelay: Duration.zero,
      );
      await expectLater(
        () => upgrade.resolve(
          packages: <dynamic>[_lockEntry('@deepseek-ai/dsh-headless')],
          baselineVersion: _baseline,
          version: _next,
        ),
        throwsA(
          isA<AndroidDshCatalogException>().having(
            (error) => error.message,
            'message',
            contains('permanent rejection'),
          ),
        ),
      );
      expect(transport.requests, hasLength(1));
    });

    test('request timeout triggers retry then bounded failure', () async {
      final pending = Completer<String>();
      final transport = _FakeTransport((_) => pending.future);
      final upgrade = AndroidDshUpgrade(
        transport: transport,
        maxRetries: 1,
        retryDelay: Duration.zero,
        requestTimeout: const Duration(milliseconds: 20),
      );
      await expectLater(
        () => upgrade.resolve(
          packages: <dynamic>[_lockEntry('@deepseek-ai/dsh-headless')],
          baselineVersion: _baseline,
          version: _next,
        ),
        throwsA(
          isA<AndroidDshCatalogException>()
              .having(
                (error) => error.message,
                'message',
                contains('timed out'),
              )
              .having((error) => error.cause, 'cause', isA<TimeoutException>()),
        ),
      );
      expect(transport.requests, hasLength(2));
    });

    test('total timeout bounds the whole batch', () async {
      final pending = Completer<String>();
      final transport = _FakeTransport((_) => pending.future);
      final upgrade = AndroidDshUpgrade(
        transport: transport,
        maxRetries: 5,
        retryDelay: Duration.zero,
        requestTimeout: const Duration(seconds: 5),
        totalTimeout: const Duration(milliseconds: 40),
      );
      final stopwatch = Stopwatch()..start();
      await expectLater(
        () => upgrade.resolve(
          packages: <dynamic>[_lockEntry('@deepseek-ai/dsh-headless')],
          baselineVersion: _baseline,
          version: _next,
        ),
        throwsA(
          isA<AndroidDshCatalogException>()
              .having(
                (error) => error.message,
                'message',
                contains('timed out after 40 ms'),
              )
              .having((error) => error.cause, 'cause', isA<TimeoutException>()),
        ),
      );
      stopwatch.stop();
      expect(transport.requests, hasLength(1));
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 5)));
    });

    test('request timeout retries while total budget remains', () async {
      final pending = Completer<String>();
      var attempt = 0;
      final transport = _FakeTransport((uri) {
        attempt++;
        if (attempt == 1) return pending.future;
        final name = uri.pathSegments[0];
        return Future<String>.value(
          jsonEncode(_manifest(name: name, version: _next)),
        );
      });
      final upgrade = AndroidDshUpgrade(
        transport: transport,
        maxRetries: 2,
        retryDelay: Duration.zero,
        requestTimeout: const Duration(milliseconds: 20),
        totalTimeout: const Duration(seconds: 10),
      );
      final result = await upgrade.resolve(
        packages: <dynamic>[_lockEntry('@deepseek-ai/dsh-headless')],
        baselineVersion: _baseline,
        version: _next,
      );
      expect(transport.requests, hasLength(2));
      expect((result.single as Map)['version'], _next);
    });

    test('rejects oversized metadata payload', () async {
      final transport = _FakeTransport(
        (_) async => 'x' * (androidDshUpgradeMaxMetadataBytes + 1),
      );
      final upgrade = AndroidDshUpgrade(
        transport: transport,
        retryDelay: Duration.zero,
      );
      await expectLater(
        () => upgrade.resolve(
          packages: <dynamic>[_lockEntry('@deepseek-ai/dsh-headless')],
          baselineVersion: _baseline,
          version: _next,
        ),
        throwsA(
          isA<AndroidDshCatalogException>().having(
            (error) => error.message,
            'message',
            contains('exceeded'),
          ),
        ),
      );
      expect(transport.requests, hasLength(1));
    });

    test('fails fast when one target rejects', () async {
      final pending = Completer<String>();
      final transport = _FakeTransport((uri) {
        if (uri.pathSegments[0] == '@deepseek-ai/dsh-bad') {
          return Future<String>.value(
            jsonEncode(
              _manifest(
                name: '@deepseek-ai/dsh-bad',
                version: _next,
                license: 'GPL-3.0',
              ),
            ),
          );
        }
        return pending.future;
      });
      final progress = <String>[];
      final upgrade = AndroidDshUpgrade(
        transport: transport,
        retryDelay: Duration.zero,
      );
      try {
        await expectLater(
          () => upgrade.resolve(
            packages: <dynamic>[
              _lockEntry('@deepseek-ai/dsh-bad'),
              _lockEntry('@deepseek-ai/dsh-slow'),
            ],
            baselineVersion: _baseline,
            version: _next,
            onProgress: (completed, total) => progress.add('$completed/$total'),
          ),
          throwsA(
            isA<AndroidDshCatalogException>().having(
              (error) => error.message,
              'message',
              contains('license must be MIT'),
            ),
          ),
        );
      } finally {
        if (!pending.isCompleted) pending.complete('{}');
      }
      expect(progress.first, '0/2');
      expect(progress, isNot(contains('2/2')));
    });

    test('progress reports every completed target exactly once', () async {
      final transport = _FakeTransport((uri) async {
        final name = uri.pathSegments[0];
        return jsonEncode(_manifest(name: name, version: _next));
      });
      final progress = <String>[];
      final result =
          await AndroidDshUpgrade(
            transport: transport,
            maxConcurrency: 3,
          ).resolve(
            packages: List<dynamic>.generate(
              7,
              (index) => _lockEntry('@deepseek-ai/dsh-g$index'),
            ),
            baselineVersion: _baseline,
            version: _next,
            onProgress: (completed, total) => progress.add('$completed/$total'),
          );

      expect(result, hasLength(7));
      expect(progress.first, '0/7');
      expect(progress.last, '7/7');
      expect(progress, hasLength(8));
      for (var i = 1; i < progress.length; i++) {
        expect(progress[i], '$i/7');
      }
    });
  });

  group('first error isolation', () {
    test(
      'late success after failure reports no progress and starts no new work',
      () async {
        final failure = _InjectedFailure('dsh metadata boom');
        final failing = Completer<String>();
        final slow = Completer<String>();
        final extra = Completer<String>();
        var extraRequested = false;

        final transport = _FakeTransport((uri) {
          final name = uri.pathSegments[0];
          if (name == '@deepseek-ai/dsh-fail') return failing.future;
          if (name == '@deepseek-ai/dsh-slow') return slow.future;
          extraRequested = true;
          return extra.future;
        });
        final progress = <String>[];
        final upgrade = AndroidDshUpgrade(
          transport: transport,
          maxConcurrency: 2,
          maxRetries: 0,
          retryDelay: Duration.zero,
        );

        final resolve = upgrade.resolve(
          packages: <dynamic>[
            _lockEntry('@deepseek-ai/dsh-fail'),
            _lockEntry('@deepseek-ai/dsh-slow'),
            _lockEntry('@deepseek-ai/dsh-extra'),
          ],
          baselineVersion: _baseline,
          version: _next,
          onProgress: (completed, total) => progress.add('$completed/$total'),
        );

        // 首个失败必须原样抛出，且不能等待仍在途的 worker。
        failing.completeError(failure);
        await expectLater(resolve, throwsA(same(failure)));
        expect(progress, <String>['0/3']);

        // 失败后才返回的在途 worker：不得再回写进度，也不得启动新工作。
        slow.complete(
          jsonEncode(
            _manifest(name: '@deepseek-ai/dsh-slow', version: _next),
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));

        expect(progress, <String>['0/3']);
        expect(extraRequested, isFalse);
        expect(transport.requests, hasLength(2));
      },
    );
  });

  group('asset lock offline regression', () {
    const dshPrefix = '@deepseek-ai/dsh-';
    const depFields = <String>[
      'dependencies',
      'optionalDependencies',
      'peerDependencies',
    ];

    test(
      'asset lock baseline tables match real rc.3 manifests and exact pins',
      () {
        final packages = _readAssetLockPackages();
        final byName = <String, Map<String, dynamic>>{
          for (final entry in packages) entry['name'] as String: entry,
        };
        final realTables = _realRc3DependencyTables();
        for (final entry in realTables.entries) {
          final name = entry.key;
          final asset = byName[name];
          expect(asset, isNotNull, reason: 'asset lock missing $name');
          expect(
            asset!['version'],
            _baseline,
            reason: '$name baseline version',
          );
          for (final field in depFields) {
            expect(
              _stringTable(asset[field]),
              entry.value[field],
              reason: '$name baseline $field must match real rc.3 package.json',
            );
          }
        }
        // 防“空表造假”：真实 rc.3 中这些包确实带依赖。
        expect(
          _stringTable(byName['@deepseek-ai/dsh-app-boot']!['dependencies']),
          hasLength(10),
        );
        expect(
          _stringTable(byName['@deepseek-ai/dsh-sdk-minimal']!['dependencies']),
          hasLength(38),
        );
        expect(
          _stringTable(byName['@deepseek-ai/dsh-agent']!['peerDependencies']),
          hasLength(10),
        );
        expect(
          _stringTable(byName['@deepseek-ai/dsh-cmdline']!['peerDependencies']),
          hasLength(2),
        );

        // dsh-http-proxy 动态加载官方 undici 作为全局 dispatcher：
        // 真实清单必须同时含声明与对应的官方非 dsh 包，版本与声明严格一致。
        final httpProxyName = '@deepseek-ai/dsh-http-proxy';
        final httpProxy = byName[httpProxyName];
        expect(httpProxy, isNotNull, reason: 'asset lock missing $httpProxyName');
        expect(httpProxy!['version'], _baseline);
        final httpProxyDeps = _stringTable(httpProxy['dependencies']);
        expect(
          httpProxyDeps,
          <String, String>{'undici': '8.12.4'},
          reason: '$httpProxyName 必须声明官方 undici 8.12.4',
        );
        final undici = byName['undici'];
        expect(
          undici,
          isNotNull,
          reason: '正式资产锁必须包含 $httpProxyName 依赖的官方 undici 包',
        );
        expect(undici!['name'], 'undici');
        expect(undici['name'], isNot(startsWith(dshPrefix)));
        expect(undici['path'], 'node_modules/undici');
        expect(
          undici['version'],
          httpProxyDeps['undici'],
          reason: 'undici 锁版本必须与 $httpProxyName 声明完全一致',
        );
        expect(undici['version'], '8.12.4');
        expect(
          undici['uri'],
          'https://registry.npmjs.org/undici/-/undici-8.12.4.tgz',
        );
        expect(
          AndroidDshPackage.isValidIntegrity(undici['integrity'] as String),
          isTrue,
        );

        final dshEntries = packages
            .where((entry) => (entry['name'] as String).startsWith(dshPrefix))
            .toList();
        expect(dshEntries, isNotEmpty);
        var withDeps = 0;
        var withPeers = 0;
        for (final entry in dshEntries) {
          final name = entry['name'] as String;
          expect(entry['version'], _baseline, reason: '$name baseline version');
          for (final field in depFields) {
            expect(
              entry[field],
              isA<Map<String, dynamic>>(),
              reason: '$name must carry $field table',
            );
            final table = _stringTable(entry[field]);
            for (final pin in table.entries) {
              if (pin.key.startsWith(dshPrefix)) {
                expect(
                  pin.value,
                  _baseline,
                  reason: '$name $field.${pin.key} must be exact baseline pin',
                );
              }
            }
          }
          if ((entry['dependencies'] as Map).isNotEmpty) withDeps++;
          if ((entry['peerDependencies'] as Map).isNotEmpty) withPeers++;
        }
        expect(withDeps, greaterThan(0));
        expect(withPeers, greaterThan(0));
      },
    );

    test('real rc.4 fixtures upgrade selected asset lock entries offline', () async {
      final packages = _readAssetLockPackages();
      final byName = <String, Map<String, dynamic>>{
        for (final entry in packages) entry['name'] as String: entry,
      };
      final fixtures = _assetRc4Fixtures();
      final nonDshNames = <String>[
        '@deepseek-ai/cordis',
        'zod',
        'commander',
        'undici',
      ];
      final order = <String>[
        '@deepseek-ai/cordis',
        '@deepseek-ai/dsh-cmdline',
        'zod',
        'undici',
        '@deepseek-ai/dsh-http-proxy',
        '@deepseek-ai/dsh-agent',
        '@deepseek-ai/dsh-sdk-minimal',
        'commander',
        '@deepseek-ai/dsh-app-boot',
      ];
      final selected = <dynamic>[for (final name in order) byName[name]!];
      final snapshot = jsonEncode(selected);

      final transport = _FakeTransport((uri) async {
        expect(uri.scheme, 'https');
        expect(uri.host, 'registry.npmjs.org');
        expect(uri.hasPort, isFalse);
        expect(uri.hasQuery, isFalse);
        expect(uri.hasFragment, isFalse);
        expect(uri.pathSegments, hasLength(2));
        final name = uri.pathSegments[0];
        expect(uri.pathSegments[1], _next);
        final manifest = fixtures[name];
        expect(manifest, isNotNull, reason: 'unexpected request $uri');
        return jsonEncode(manifest);
      });
      final progress = <String>[];

      final result = await AndroidDshUpgrade(transport: transport).resolve(
        packages: selected,
        baselineVersion: _baseline,
        version: _next,
        onProgress: (completed, total) => progress.add('$completed/$total'),
      );

      expect(transport.requests, hasLength(fixtures.length));
      expect(transport.requests.map((uri) => uri.toString()).toSet(), <String>{
        'https://registry.npmjs.org/@deepseek-ai%2Fdsh-cmdline/0.3.0-rc.4',
        'https://registry.npmjs.org/@deepseek-ai%2Fdsh-http-proxy/0.3.0-rc.4',
        'https://registry.npmjs.org/@deepseek-ai%2Fdsh-agent/0.3.0-rc.4',
        'https://registry.npmjs.org/@deepseek-ai%2Fdsh-sdk-minimal/0.3.0-rc.4',
        'https://registry.npmjs.org/@deepseek-ai%2Fdsh-app-boot/0.3.0-rc.4',
      });
      expect(progress, <String>['0/5', '1/5', '2/5', '3/5', '4/5', '5/5']);
      expect(result, hasLength(selected.length));

      for (var index = 0; index < order.length; index++) {
        final name = order[index];
        final original = selected[index];
        final resolved = result[index];
        if (nonDshNames.contains(name)) {
          expect(resolved, same(original), reason: '$name must stay untouched');
          continue;
        }
        final fixture = fixtures[name]!;
        final dist = fixture['dist'] as Map<String, Object?>;
        final entry = resolved as Map<String, dynamic>;
        expect(entry.keys.toSet(), <String>{
          'path',
          'name',
          'version',
          'uri',
          'integrity',
          'license',
          'dependencies',
          'optionalDependencies',
          'peerDependencies',
        });
        expect(entry['path'], 'node_modules/$name');
        expect(entry['name'], name);
        expect(entry['version'], _next);
        expect(entry['uri'], dist['tarball']);
        expect(entry['integrity'], dist['integrity']);
        expect(
          AndroidDshPackage.isValidIntegrity(entry['integrity'] as String),
          isTrue,
        );
        expect(entry['license'], 'MIT');
        expect(
          entry['dependencies'],
          fixture['dependencies'] ?? const <String, String>{},
        );
        expect(
          entry['optionalDependencies'],
          fixture['optionalDependencies'] ?? const <String, String>{},
        );
        expect(entry['peerDependencies'], fixture['peerDependencies']);
        for (final field in depFields) {
          final table = _stringTable(entry[field]);
          for (final pin in table.entries) {
            if (pin.key.startsWith(dshPrefix)) {
              expect(pin.value, _next, reason: '$name $field.${pin.key}');
            }
          }
        }
      }
      // dsh-http-proxy 升级到 rc.4 后仍精确声明 undici 8.12.4，非 dsh 的
      // undici 条目原样保留（不重下、不校验、不升级）。
      final proxyIndex = order.indexOf('@deepseek-ai/dsh-http-proxy');
      final undiciIndex = order.indexOf('undici');
      final upgradedProxy = result[proxyIndex] as Map<String, dynamic>;
      expect(upgradedProxy['dependencies'], <String, String>{'undici': '8.12.4'});
      expect(result[undiciIndex], same(selected[undiciIndex]));
      expect(
        (result[undiciIndex] as Map<String, dynamic>)['version'],
        upgradedProxy['dependencies']['undici'],
      );
      expect(
        (result[undiciIndex] as Map<String, dynamic>)['name'],
        'undici',
      );
      // 资产锁条目未被就地修改。
      expect(jsonEncode(selected), snapshot);
    });

    test('rc.4 dsh-http-proxy must keep official undici dependency', () async {
      final packages = _readAssetLockPackages();
      final byName = <String, Map<String, dynamic>>{
        for (final entry in packages) entry['name'] as String: entry,
      };
      final proxy = byName['@deepseek-ai/dsh-http-proxy']!;
      final fixture = _realHttpProxyRc4();
      final variants = <(Map<String, Object?>, String)>[
        (
          <String, Object?>{
            ...fixture,
            'dependencies': const <String, String>{},
          },
          'dependencies.undici is missing or changed',
        ),
        (
          <String, Object?>{
            ...fixture,
            'dependencies': const <String, String>{'undici': '8.12.3'},
          },
          'dependencies.undici changed from "8.12.4" to "8.12.3"',
        ),
        (
          <String, Object?>{
            ...fixture,
            'dependencies': const <String, String>{'undici': '^8.12.4'},
          },
          'dependencies.undici changed from "8.12.4" to "^8.12.4"',
        ),
      ];
      for (final (manifest, expectedMessage) in variants) {
        final transport = _FakeTransport((_) async => jsonEncode(manifest));
        await expectLater(
          () => AndroidDshUpgrade(
            transport: transport,
            retryDelay: Duration.zero,
          ).resolve(
            packages: <dynamic>[proxy],
            baselineVersion: _baseline,
            version: _next,
          ),
          throwsA(
            isA<AndroidDshCatalogException>().having(
              (error) => error.message,
              'message',
              allOf(
                contains('@deepseek-ai/dsh-http-proxy'),
                contains(expectedMessage),
              ),
            ),
          ),
        );
        expect(transport.requests, hasLength(1));
      }
    });

    test('missing or empty baseline dependency tables are rejected', () async {
      final packages = _readAssetLockPackages();
      final byName = <String, Map<String, dynamic>>{
        for (final entry in packages) entry['name'] as String: entry,
      };
      final fixtures = _assetRc4Fixtures();

      Map<String, dynamic> withoutTables(
        Map<String, dynamic> entry, {
        Set<String> drop = const <String>{},
        Map<String, Object?> override = const <String, Object?>{},
      }) => <String, dynamic>{
        for (final field in entry.entries)
          if (!drop.contains(field.key)) field.key: field.value,
        ...override,
      };

      final cases = <(String, Map<String, dynamic>, String)>[
        (
          '@deepseek-ai/dsh-app-boot',
          withoutTables(
            byName['@deepseek-ai/dsh-app-boot']!,
            drop: depFields.toSet(),
          ),
          'dependencies.ajv is a new dependency',
        ),
        (
          '@deepseek-ai/dsh-app-boot',
          withoutTables(
            byName['@deepseek-ai/dsh-app-boot']!,
            override: const <String, Object?>{
              'dependencies': <String, String>{},
            },
          ),
          'dependencies.ajv is a new dependency',
        ),
        (
          '@deepseek-ai/dsh-app-boot',
          withoutTables(
            byName['@deepseek-ai/dsh-app-boot']!,
            drop: const <String>{'dependencies'},
          ),
          'dependencies.ajv is a new dependency',
        ),
        (
          '@deepseek-ai/dsh-agent',
          withoutTables(
            byName['@deepseek-ai/dsh-agent']!,
            drop: depFields.toSet(),
          ),
          'dependencies.zod is a new dependency',
        ),
        (
          '@deepseek-ai/dsh-sdk-minimal',
          withoutTables(
            byName['@deepseek-ai/dsh-sdk-minimal']!,
            drop: depFields.toSet(),
          ),
          'dependencies.@deepseek-ai/dsh-llm is a new dependency',
        ),
        (
          '@deepseek-ai/dsh-cmdline',
          withoutTables(
            byName['@deepseek-ai/dsh-cmdline']!,
            drop: depFields.toSet(),
          ),
          'peerDependencies changed',
        ),
      ];

      for (final (name, entry, expectedMessage) in cases) {
        final transport = _FakeTransport(
          (_) async => jsonEncode(fixtures[name]),
        );
        await expectLater(
          () =>
              AndroidDshUpgrade(
                transport: transport,
                retryDelay: Duration.zero,
              ).resolve(
                packages: <dynamic>[entry],
                baselineVersion: _baseline,
                version: _next,
              ),
          throwsA(
            isA<AndroidDshCatalogException>().having(
              (error) => error.message,
              'message',
              allOf(contains(name), contains(expectedMessage)),
            ),
          ),
          reason: '$name must reject when baseline tables are absent/empty',
        );
        expect(transport.requests, hasLength(1));
      }
    });

    test('every asset lock dsh entry upgrades in one full offline pass', () async {
      final packages = _readAssetLockPackages();
      final byName = <String, Map<String, dynamic>>{
        for (final entry in packages) entry['name'] as String: entry,
      };
      final snapshot = jsonEncode(packages);
      final targets = packages
          .where(
            (entry) =>
                (entry['name'] as String).startsWith(dshPrefix) &&
                entry['version'] == _baseline,
          )
          .toList();
      expect(targets, isNotEmpty);

      Map<String, String> rewrite(Map<String, String> table) =>
          <String, String>{
            for (final pin in table.entries)
              pin.key: pin.key.startsWith(dshPrefix) && pin.value == _baseline
                  ? _next
                  : pin.value,
          };

      final transport = _FakeTransport((uri) async {
        expect(uri.scheme, 'https');
        expect(uri.host, 'registry.npmjs.org');
        expect(uri.pathSegments, hasLength(2));
        final name = uri.pathSegments[0];
        expect(uri.pathSegments[1], _next);
        expect(
          uri.toString(),
          'https://registry.npmjs.org/@deepseek-ai%2F${name.substring('@deepseek-ai/'.length)}/$_next',
        );
        final baseline = byName[name]!;
        return jsonEncode(
          _manifest(
            name: name,
            version: _next,
            dependencies: rewrite(_stringTable(baseline['dependencies'])),
            optionalDependencies: rewrite(
              _stringTable(baseline['optionalDependencies']),
            ),
            peerDependencies: rewrite(
              _stringTable(baseline['peerDependencies']),
            ),
            integrity: AndroidDshPackage.computeIntegrity(
              utf8.encode('derived-rc4:$name@$_next'),
            ),
          ),
        );
      });
      final progress = <String>[];

      final result = await AndroidDshUpgrade(transport: transport).resolve(
        packages: packages,
        baselineVersion: _baseline,
        version: _next,
        onProgress: (completed, total) => progress.add('$completed/$total'),
      );

      expect(transport.requests, hasLength(targets.length));
      expect(transport.maxActive, lessThanOrEqualTo(6));
      expect(progress.first, '0/${targets.length}');
      expect(progress.last, '${targets.length}/${targets.length}');
      expect(progress, hasLength(targets.length + 1));
      expect(result, hasLength(packages.length));

      for (var index = 0; index < packages.length; index++) {
        final baseline = packages[index];
        final name = baseline['name'] as String;
        final resolved = result[index];
        if (!name.startsWith(dshPrefix) || baseline['version'] != _baseline) {
          expect(resolved, same(baseline), reason: '$name must stay untouched');
          continue;
        }
        final entry = resolved as Map<String, dynamic>;
        expect(entry['path'], baseline['path']);
        expect(entry['name'], name);
        expect(entry['version'], _next);
        expect(
          AndroidDshPackage.isValidIntegrity(entry['integrity'] as String),
          isTrue,
        );
        for (final field in depFields) {
          final expected = rewrite(_stringTable(baseline[field]));
          final actual = _stringTable(entry[field]);
          expect(actual, expected, reason: '$name $field');
          for (final pin in actual.entries) {
            if (pin.key.startsWith(dshPrefix)) {
              expect(pin.value, _next, reason: '$name $field.${pin.key}');
            }
          }
        }
      }

      // 升 rc.4 后官方 undici（非 dsh 包）必须原样保留并与 http-proxy 声明一致；
      // 纯 JS 清单任何情况下都不得混入 node-addon-* 原生包。
      final undiciIndex = packages.indexWhere((e) => e['name'] == 'undici');
      expect(
        undiciIndex,
        greaterThanOrEqualTo(0),
        reason: '正式资产锁必须包含官方 undici 包',
      );
      final undici = packages[undiciIndex];
      expect(result[undiciIndex], same(undici));
      expect(undici['version'], '8.12.4');
      final proxyIndex = packages.indexWhere(
        (e) => e['name'] == '@deepseek-ai/dsh-http-proxy',
      );
      expect(proxyIndex, greaterThanOrEqualTo(0));
      final upgradedProxy = result[proxyIndex] as Map<String, dynamic>;
      expect(upgradedProxy['version'], _next);
      expect(upgradedProxy['dependencies'], <String, String>{
        'undici': undici['version'] as String,
      });
      expect(
        (result[undiciIndex] as Map<String, dynamic>)['name'],
        'undici',
      );
      for (final item in result) {
        final entry = item as Map<String, dynamic>;
        expect(
          (entry['name'] as String).startsWith('node-addon-'),
          isFalse,
          reason: '升级结果不得包含原生包 ${entry['name']}',
        );
        expect(
          entry['path'] as String,
          isNot(contains('node-addon-')),
          reason: '升级结果路径不得包含原生包 ${entry['path']}',
        );
      }
      expect(jsonEncode(packages), snapshot);
    });
  });
}
