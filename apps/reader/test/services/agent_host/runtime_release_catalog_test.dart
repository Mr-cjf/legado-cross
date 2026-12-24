import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/agent_host/agent_host_errors.dart';
import 'package:legado_cross/services/agent_host/runtime_release_catalog.dart';

const Object _unset = Object();
const String _packageName = 'deepseek-harness-runtime-bin';

String _sha(int seed) {
  final byte = seed.toRadixString(16).padLeft(2, '0');
  return byte * 32;
}

String _fileName(String version, String platformTag) =>
    'deepseek_harness_runtime_bin-$version-py3-none-$platformTag.whl';

String _artifactUrl(String name, {String path = 'aa/bb/cc'}) =>
    'https://files.pythonhosted.org/packages/$path/$name';

Map<String, Object?> _file({
  required String version,
  required String platformTag,
  Object? fileName,
  Object? url,
  Object? yanked = _unset,
  Object? size = 1024,
  Object? sha256 = _unset,
  Object? digests = _unset,
}) {
  final name = fileName is String
      ? fileName
      : _fileName(version, platformTag);
  return <String, Object?>{
    'filename': name,
    'url': url ?? _artifactUrl(name),
    'digests': digests == _unset
        ? <String, Object?>{
            'md5': '0' * 32,
            'sha256': sha256 == _unset ? _sha(1) : sha256,
          }
        : digests,
    'size': size,
    'yanked': yanked == _unset ? false : yanked,
    'packagetype': 'bdist_wheel',
    'python_version': 'py3',
  };
}

String _metadata(Object? releases) => jsonEncode(<String, Object?>{
      'info': <String, Object?>{'name': _packageName},
      'releases': releases,
    });

final class _FakeTransport implements RuntimeReleaseMetadataTransport {
  _FakeTransport(this.body, {this.error, this.hold});

  final String? body;
  final Object? error;
  final Future<String>? hold;
  final List<Uri> requests = <Uri>[];

  @override
  Future<String> fetch(Uri uri) async {
    requests.add(uri);
    final pending = hold;
    if (pending != null) return pending;
    if (error != null) throw error!;
    return body!;
  }
}

final class _SwitchTransport implements RuntimeReleaseMetadataTransport {
  _SwitchTransport(this._responses);

  final List<FutureOr<String> Function()> _responses;
  var _calls = 0;

  @override
  Future<String> fetch(Uri uri) async {
    final index = _calls++;
    if (index >= _responses.length) {
      throw StateError('unexpected extra request');
    }
    return _responses[index]();
  }
}

final Matcher _throwsCatalogError = throwsA(
  isA<RuntimeReleaseCatalogException>()
      .having((e) => e.code, 'code', AgentHostErrorCode.runtimeDownloadFailed),
);

RuntimeRelease _winRelease({
  String runtimeVersion = '0.3.0-rc.2',
  String distributionVersion = '0.3.0rc2',
  String platform = 'win',
  String arch = 'x64',
  Uri? uri,
  int sizeBytes = 1024,
  String? sha256,
}) {
  final fileName = _fileName(distributionVersion, 'win_amd64');
  return RuntimeRelease(
    runtimeVersion: runtimeVersion,
    distributionVersion: distributionVersion,
    platform: platform,
    arch: arch,
    uri: uri ?? Uri.parse(_artifactUrl(fileName)),
    sizeBytes: sizeBytes,
    sha256: sha256 ?? _sha(1),
  );
}

PyPiRuntimeReleaseCatalog _catalogFor(
  Object? releases, {
  int maxMetadataBytes = 4 * 1024 * 1024,
  int maxArtifactBytes = RuntimeRelease.maxArtifactSizeBytes,
  Duration metadataTimeout = const Duration(seconds: 5),
}) =>
    PyPiRuntimeReleaseCatalog(
      transport: _FakeTransport(_metadata(releases)),
      maxMetadataBytes: maxMetadataBytes,
      maxArtifactBytes: maxArtifactBytes,
      metadataTimeout: metadataTimeout,
    );

Future<RuntimeRelease?> _latestWin(
  Object? releases, {
  String currentVersion = '0.3.0-rc.2',
}) =>
    _catalogFor(releases).latest(
      platform: 'win',
      arch: 'x64',
      currentVersion: currentVersion,
    );

void main() {
  group('compareRuntimeVersions', () {
    test('按数字段排序而非字典序', () {
      expect(compareRuntimeVersions('0.9.0', '0.10.0'), lessThan(0));
      expect(compareRuntimeVersions('1.2.3', '1.2.10'), lessThan(0));
      expect(compareRuntimeVersions('2.0.0', '10.0.0'), lessThan(0));
      expect(compareRuntimeVersions('0.3.0', '0.3.0'), 0);
      expect(compareRuntimeVersions('1.0.1', '1.0.0'), greaterThan(0));
    });

    test('rc 按数字比较，稳定版高于同版本 rc，rcN 与 -rc.N 等价', () {
      expect(compareRuntimeVersions('0.3.0-rc.2', '0.3.0-rc.10'), lessThan(0));
      expect(compareRuntimeVersions('0.3.0-rc.10', '0.3.0-rc.3'), greaterThan(0));
      expect(compareRuntimeVersions('0.3.0-rc.2', '0.3.0rc2'), 0);
      expect(compareRuntimeVersions('0.3.0rc2', '0.3.0'), lessThan(0));
      expect(compareRuntimeVersions('0.3.0-rc.2', '0.3.0'), lessThan(0));
      expect(compareRuntimeVersions('0.3.0', '0.3.0-rc.99'), greaterThan(0));
      expect(compareRuntimeVersions('0.3.0', '0.3.1rc1'), lessThan(0));
      expect(compareRuntimeVersions('0.3.1rc1', '0.3.0'), greaterThan(0));
      expect(compareRuntimeVersions('0.3.0rc1', '0.2.9'), greaterThan(0));
      expect(compareRuntimeVersions('0.3.0-rc.0', '0.3.0-rc.1'), lessThan(0));
    });

    test('未知或恶意版本格式安全报错', () {
      const invalid = <String>[
        '',
        ' ',
        'v1.0.0',
        '1.2',
        '1.2.3.4',
        '1.2.3-rc',
        '1.2.3-rc.',
        '1.2.3-rc2',
        '1.2.3rc.1',
        '01.0.0',
        '0.03.0',
        '0.3.0-rc.02',
        '0.3.0rc01',
        ' 0.3.0',
        '0.3.0 ',
        '0.3.0\n',
        '0.3.0+local',
        '0.3.0-rc.1-extra',
        '1234567890.0.0',
        '0.0.1234567890',
        '0.3.0-rc.1234567890',
      ];
      for (final bad in invalid) {
        expect(
          () => compareRuntimeVersions(bad, '1.0.0'),
          throwsFormatException,
          reason: bad,
        );
        expect(
          () => compareRuntimeVersions('1.0.0', bad),
          throwsFormatException,
          reason: bad,
        );
      }
    });
  });

  group('RuntimeRelease', () {
    test('fileName 由平台/架构/发行版本推导', () {
      expect(
        _winRelease().fileName,
        'deepseek_harness_runtime_bin-0.3.0rc2-py3-none-win_amd64.whl',
      );
      final linuxX64 = RuntimeRelease(
        runtimeVersion: '0.4.0',
        distributionVersion: '0.4.0',
        platform: 'linux',
        arch: 'x64',
        uri: Uri.parse(_artifactUrl(_fileName('0.4.0', 'manylinux_2_28_x86_64'))),
        sizeBytes: 100,
        sha256: _sha(2),
      )..validate();
      expect(
        linuxX64.fileName,
        'deepseek_harness_runtime_bin-0.4.0-py3-none-manylinux_2_28_x86_64.whl',
      );
      final linuxArm64 = RuntimeRelease(
        runtimeVersion: '0.4.0-rc.1',
        distributionVersion: '0.4.0rc1',
        platform: 'linux',
        arch: 'arm64',
        uri: Uri.parse(
          _artifactUrl(_fileName('0.4.0rc1', 'manylinux_2_28_aarch64')),
        ),
        sizeBytes: 100,
        sha256: _sha(3),
      )..validate();
      expect(
        linuxArm64.fileName,
        'deepseek_harness_runtime_bin-0.4.0rc1-py3-none-manylinux_2_28_aarch64.whl',
      );
    });

    test('toJson/fromJson 往返并保持字段', () {
      final release = _winRelease();
      release.validate();
      final json = release.toJson();
      expect(json, <String, dynamic>{
        'runtimeVersion': '0.3.0-rc.2',
        'distributionVersion': '0.3.0rc2',
        'platform': 'win',
        'arch': 'x64',
        'uri': release.uri.toString(),
        'sizeBytes': 1024,
        'sha256': _sha(1),
      });
      final parsed = RuntimeRelease.fromJson(json);
      expect(parsed, release);
      expect(parsed.hashCode, release.hashCode);
      expect(parsed.fileName, release.fileName);
      expect(
        RuntimeRelease.fromJson(jsonDecode(jsonEncode(json)) as Map<String, dynamic>),
        release,
      );
    });

    test('validate 拒绝版本格式不合法或不一致', () {
      expect(
        () => _winRelease(runtimeVersion: '0.3.0rc2').validate(),
        throwsFormatException,
      );
      expect(
        () => _winRelease(runtimeVersion: 'v0.3.0').validate(),
        throwsFormatException,
      );
      expect(
        () => _winRelease(distributionVersion: '0.3.0-rc.2').validate(),
        throwsFormatException,
      );
      expect(
        () => _winRelease(runtimeVersion: '0.3.0', distributionVersion: '0.3.0rc2')
            .validate(),
        throwsFormatException,
      );
      expect(
        () => _winRelease(runtimeVersion: '0.3.0-rc.1', distributionVersion: '0.3.0rc2')
            .validate(),
        throwsFormatException,
      );
      expect(
        () => _winRelease(runtimeVersion: '0.3.1', distributionVersion: '0.3.0')
            .validate(),
        throwsFormatException,
      );
    });

    test('validate 拒绝不支持的平台/架构（含 Android 不映射 Linux wheel）', () {
      for (final pair in <List<String>>[
        <String>['android', 'arm64'],
        <String>['android', 'x64'],
        <String>['win', 'arm64'],
        <String>['macos', 'arm64'],
        <String>['macos', 'x64'],
        <String>['linux', 'x86'],
        <String>['', 'x64'],
      ]) {
        final release = RuntimeRelease(
          runtimeVersion: '0.3.0',
          distributionVersion: '0.3.0',
          platform: pair[0],
          arch: pair[1],
          uri: Uri.parse(
            _artifactUrl(_fileName('0.3.0', 'win_amd64')),
          ),
          sizeBytes: 10,
          sha256: _sha(1),
        );
        expect(release.validate, throwsFormatException, reason: pair.join('/'));
        expect(() => release.fileName, throwsFormatException, reason: pair.join('/'));
      }
    });

    test('validate 严格限制官方制品 URL', () {
      final name = _fileName('0.3.0rc2', 'win_amd64');
      final badUrls = <String>[
        'http://files.pythonhosted.org/packages/aa/bb/cc/$name',
        'https://evil.example/packages/aa/bb/cc/$name',
        'https://files.pythonhosted.org.evil.example/packages/aa/bb/cc/$name',
        'https://user:pass@files.pythonhosted.org/packages/aa/bb/cc/$name',
        'https://files.pythonhosted.org/packages/aa/bb/cc/$name?token=1',
        'https://files.pythonhosted.org/packages/aa/bb/cc/$name#frag',
        'https://files.pythonhosted.org:8443/packages/aa/bb/cc/$name',
        'https://files.pythonhosted.org/packages/aa/bb/cc/other.whl',
        'https://files.pythonhosted.org/packages/aa/bb/cc/evil%20dir/$name',
        'https://files.pythonhosted.org/packages/aa//bb/$name',
        'https://files.pythonhosted.org/packages/aa/bb/cc/$name%2E',
        '/packages/aa/bb/cc/$name',
        '',
      ];
      for (final bad in badUrls) {
        expect(
          () => _winRelease(uri: Uri.parse(bad)).validate(),
          throwsFormatException,
          reason: bad,
        );
      }
      expect(
        () => _winRelease(uri: Uri.parse(_artifactUrl(name))).validate(),
        returnsNormally,
      );
    });

    test('validate 校验 SHA-256 与尺寸上限', () {
      for (final badSha in <String>[
        '',
        'A' * 64,
        _sha(1).substring(1),
        '${_sha(1)}0',
        'z' * 64,
        '0' * 63,
      ]) {
        expect(
          () => _winRelease(sha256: badSha).validate(),
          throwsFormatException,
          reason: badSha,
        );
      }
      for (final badSize in <int>[0, -1, RuntimeRelease.maxArtifactSizeBytes + 1]) {
        expect(
          () => _winRelease(sizeBytes: badSize).validate(),
          throwsFormatException,
          reason: '$badSize',
        );
      }
      expect(
        () => _winRelease(sizeBytes: RuntimeRelease.maxArtifactSizeBytes).validate(),
        returnsNormally,
      );
    });

    test('fromJson 拒绝缺字段/类型错误/校验失败', () {
      final good = _winRelease().toJson();
      for (final key in <String>[
        'runtimeVersion',
        'distributionVersion',
        'platform',
        'arch',
        'uri',
        'sizeBytes',
        'sha256',
      ]) {
        final missing = Map<String, dynamic>.from(good)..remove(key);
        expect(
          () => RuntimeRelease.fromJson(missing),
          throwsFormatException,
          reason: 'missing $key',
        );
        final wrongType = Map<String, dynamic>.from(good)
          ..[key] = key == 'sizeBytes' ? '123' : 123;
        expect(
          () => RuntimeRelease.fromJson(wrongType),
          throwsFormatException,
          reason: 'wrong type $key',
        );
      }
      expect(
        () => RuntimeRelease.fromJson(
          Map<String, dynamic>.from(good)..['sizeBytes'] = 10.5,
        ),
        throwsFormatException,
      );
      expect(
        () => RuntimeRelease.fromJson(
          Map<String, dynamic>.from(good)..['uri'] = 'not a uri',
        ),
        throwsFormatException,
      );
      expect(
        () => RuntimeRelease.fromJson(
          Map<String, dynamic>.from(good)..['sha256'] = 'bad',
        ),
        throwsFormatException,
      );
      expect(
        () => RuntimeRelease.fromJson(
          Map<String, dynamic>.from(good)..['platform'] = 'android',
        ),
        throwsFormatException,
      );
    });
  });

  group('PyPiRuntimeReleaseCatalog', () {
    test('当前为 rc 时优先稳定版同版本，并正确解析官方 wheel', () async {
      final transport = _FakeTransport(_metadata(<String, Object?>{
        '0.3.0rc1': <Object?>[_file(version: '0.3.0rc1', platformTag: 'win_amd64')],
        '0.3.0rc2': <Object?>[_file(version: '0.3.0rc2', platformTag: 'win_amd64')],
        '0.3.0rc3': <Object?>[_file(version: '0.3.0rc3', platformTag: 'win_amd64')],
        '0.3.0': <Object?>[_file(version: '0.3.0', platformTag: 'win_amd64')],
      }));
      final catalog = PyPiRuntimeReleaseCatalog(transport: transport);
      final release = await catalog.latest(
        platform: 'win',
        arch: 'x64',
        currentVersion: '0.3.0-rc.2',
      );
      expect(release, isNotNull);
      expect(release!.runtimeVersion, '0.3.0');
      expect(release.distributionVersion, '0.3.0');
      expect(release.platform, 'win');
      expect(release.arch, 'x64');
      expect(
        release.fileName,
        'deepseek_harness_runtime_bin-0.3.0-py3-none-win_amd64.whl',
      );
      expect(release.uri.toString(), _artifactUrl(release.fileName));
      expect(release.sizeBytes, 1024);
      expect(release.sha256, _sha(1));
      expect(transport.requests, <Uri>[PyPiRuntimeReleaseCatalog.metadataUri]);
      expect(
        PyPiRuntimeReleaseCatalog.metadataUri.toString(),
        'https://pypi.org/pypi/deepseek-harness-runtime-bin/json',
      );
    });

    test('当前为 rc 可跟随更高 rc，并规范化 -rc.N 发行键', () async {
      final release = await _latestWin(<String, Object?>{
        '0.3.0rc3': <Object?>[_file(version: '0.3.0rc3', platformTag: 'win_amd64')],
      });
      expect(release!.runtimeVersion, '0.3.0-rc.3');
      expect(release.distributionVersion, '0.3.0rc3');
      expect(
        release.fileName,
        'deepseek_harness_runtime_bin-0.3.0rc3-py3-none-win_amd64.whl',
      );

      final normalized = await _latestWin(<String, Object?>{
        '0.3.0-rc.4': <Object?>[
          _file(version: '0.3.0rc4', platformTag: 'win_amd64', sha256: _sha(5)),
        ],
      });
      expect(normalized!.runtimeVersion, '0.3.0-rc.4');
      expect(normalized.distributionVersion, '0.3.0rc4');
      expect(normalized.sha256, _sha(5));
    });

    test('当前为稳定版只跟随稳定版，不跟随任何 rc（即使数字更高）', () async {
      expect(
        await _latestWin(
          <String, Object?>{
            '0.3.1rc1': <Object?>[
              _file(version: '0.3.1rc1', platformTag: 'win_amd64'),
            ],
            '0.4.0rc2': <Object?>[
              _file(version: '0.4.0rc2', platformTag: 'win_amd64'),
            ],
          },
          currentVersion: '0.3.0',
        ),
        isNull,
      );
      final release = await _latestWin(
        <String, Object?>{
          '0.3.1rc1': <Object?>[
            _file(version: '0.3.1rc1', platformTag: 'win_amd64'),
          ],
          '0.3.2': <Object?>[_file(version: '0.3.2', platformTag: 'win_amd64')],
        },
        currentVersion: '0.3.0',
      );
      expect(release!.runtimeVersion, '0.3.2');
    });

    test('不降级：同版本/更旧版本返回 null', () async {
      expect(
        await _latestWin(
          <String, Object?>{
            '0.3.0rc2': <Object?>[
              _file(version: '0.3.0rc2', platformTag: 'win_amd64'),
            ],
            '0.3.0-rc.1': <Object?>[
              _file(version: '0.3.0rc1', platformTag: 'win_amd64'),
            ],
            '0.2.0': <Object?>[_file(version: '0.2.0', platformTag: 'win_amd64')],
          },
          currentVersion: '0.3.0-rc.2',
        ),
        isNull,
      );
      expect(
        await _latestWin(
          <String, Object?>{
            '0.3.9': <Object?>[_file(version: '0.3.9', platformTag: 'win_amd64')],
          },
          currentVersion: '0.4.0',
        ),
        isNull,
      );
      expect(
        await _latestWin(
          <String, Object?>{
            '0.3.0': <Object?>[_file(version: '0.3.0', platformTag: 'win_amd64')],
          },
          currentVersion: '0.3.0',
        ),
        isNull,
      );
    });

    test('版本按数字排序而非字典序（含 rc 序号）', () async {
      final release = await _latestWin(
        <String, Object?>{
          '0.9.10': <Object?>[
            _file(version: '0.9.10', platformTag: 'win_amd64'),
          ],
          '0.10.0': <Object?>[
            _file(version: '0.10.0', platformTag: 'win_amd64'),
          ],
        },
        currentVersion: '0.9.0',
      );
      expect(release!.runtimeVersion, '0.10.0');

      final rcRelease = await _latestWin(
        <String, Object?>{
          '0.3.0rc3': <Object?>[
            _file(version: '0.3.0rc3', platformTag: 'win_amd64'),
          ],
          '0.3.0rc10': <Object?>[
            _file(version: '0.3.0rc10', platformTag: 'win_amd64'),
          ],
        },
        currentVersion: '0.3.0-rc.2',
      );
      expect(rcRelease!.runtimeVersion, '0.3.0-rc.10');
      expect(rcRelease.distributionVersion, '0.3.0rc10');
    });

    test('较新版本无适配资产时回退到适配的新版', () async {
      final release = await _latestWin(<String, Object?>{
        '0.4.0': <Object?>[
          _file(version: '0.4.0', platformTag: 'manylinux_2_28_aarch64'),
        ],
        '0.3.2': <Object?>[_file(version: '0.3.2', platformTag: 'win_amd64')],
        '0.3.1': <Object?>[_file(version: '0.3.1', platformTag: 'win_amd64')],
        '0.3.0rc9': <Object?>[
          _file(version: '0.3.0rc9', platformTag: 'win_amd64'),
        ],
      });
      expect(release!.runtimeVersion, '0.3.2');
      expect(
        release.fileName,
        'deepseek_harness_runtime_bin-0.3.2-py3-none-win_amd64.whl',
      );
      expect(
        await _latestWin(
          <String, Object?>{
            '0.4.0': <Object?>[
              _file(version: '0.4.0', platformTag: 'manylinux_2_28_aarch64'),
            ],
          },
          currentVersion: '0.3.2',
        ),
        isNull,
      );
    });

    test('平台/架构精确映射，Android 与未知平台不取 Linux wheel', () async {
      final files = <Object?>[
        _file(
          version: '0.4.0',
          platformTag: 'win_amd64',
          sha256: _sha(1),
          size: 101,
        ),
        _file(
          version: '0.4.0',
          platformTag: 'manylinux_2_28_x86_64',
          sha256: _sha(2),
          size: 102,
        ),
        _file(
          version: '0.4.0',
          platformTag: 'manylinux_2_28_aarch64',
          sha256: _sha(3),
          size: 103,
        ),
        _file(
          version: '0.4.0',
          platformTag: 'macosx_14_0_arm64',
          sha256: _sha(4),
          size: 104,
        ),
      ];
      final transport = _FakeTransport(_metadata(<String, Object?>{
        '0.4.0': files,
      }));
      final catalog = PyPiRuntimeReleaseCatalog(transport: transport);

      final win = await catalog.latest(
        platform: 'win',
        arch: 'x64',
        currentVersion: '0.3.0-rc.2',
      );
      expect(win!.fileName, _fileName('0.4.0', 'win_amd64'));
      expect(win.sha256, _sha(1));
      expect(win.sizeBytes, 101);
      expect(win.platform, 'win');
      expect(win.arch, 'x64');

      final linuxX64 = await catalog.latest(
        platform: 'linux',
        arch: 'x64',
        currentVersion: '0.3.0-rc.2',
      );
      expect(linuxX64!.fileName, _fileName('0.4.0', 'manylinux_2_28_x86_64'));
      expect(linuxX64.sha256, _sha(2));
      expect(linuxX64.sizeBytes, 102);
      expect(linuxX64.platform, 'linux');
      expect(linuxX64.arch, 'x64');

      final linuxArm64 = await catalog.latest(
        platform: 'linux',
        arch: 'arm64',
        currentVersion: '0.3.0-rc.2',
      );
      expect(linuxArm64!.fileName, _fileName('0.4.0', 'manylinux_2_28_aarch64'));
      expect(linuxArm64.sha256, _sha(3));
      expect(linuxArm64.sizeBytes, 103);
      expect(linuxArm64.platform, 'linux');
      expect(linuxArm64.arch, 'arm64');

      final beforeUnsupported = transport.requests.length;
      for (final pair in <List<String>>[
        <String>['android', 'arm64'],
        <String>['android', 'x64'],
        <String>['macos', 'arm64'],
        <String>['macos', 'x64'],
        <String>['win', 'arm64'],
      ]) {
        expect(
          await catalog.latest(
            platform: pair[0],
            arch: pair[1],
            currentVersion: '0.3.0-rc.2',
          ),
          isNull,
          reason: pair.join('/'),
        );
      }
      expect(transport.requests.length, beforeUnsupported);

      // 默认构造也只读固定官方地址；不支持平台直接返回 null，不联网。
      final defaultCatalog = PyPiRuntimeReleaseCatalog();
      expect(
        await defaultCatalog.latest(
          platform: 'android',
          arch: 'arm64',
          currentVersion: '0.3.0-rc.2',
        ),
        isNull,
      );
    });

    test('拒绝 yanked 文件（true / 原因字符串 / 未知类型）并可回退', () async {
      for (final yanked in <Object?>[true, 'broken build', 123, <String>['x']]) {
        expect(
          await _latestWin(<String, Object?>{
            '0.4.0': <Object?>[
              _file(version: '0.4.0', platformTag: 'win_amd64', yanked: yanked),
            ],
          }),
          isNull,
          reason: '$yanked',
        );
      }

      // 同版本存在非 yanked 的重复条目时选用非 yanked 条目。
      final deduped = await _latestWin(<String, Object?>{
        '0.4.0': <Object?>[
          _file(version: '0.4.0', platformTag: 'win_amd64', yanked: true),
          _file(
            version: '0.4.0',
            platformTag: 'win_amd64',
            yanked: false,
            sha256: _sha(9),
          ),
        ],
      });
      expect(deduped!.sha256, _sha(9));

      // 新版 yanked 时回退到更旧但适配的新版。
      final fallback = await _latestWin(<String, Object?>{
        '0.4.0': <Object?>[
          _file(version: '0.4.0', platformTag: 'win_amd64', yanked: 'bad'),
        ],
        '0.3.5': <Object?>[_file(version: '0.3.5', platformTag: 'win_amd64')],
      });
      expect(fallback!.runtimeVersion, '0.3.5');

      // 缺省 yanked 字段视为未撤回。
      final missingYanked = Map<String, Object?>.from(
        _file(version: '0.4.0', platformTag: 'win_amd64'),
      )..remove('yanked');
      final accepted = await _latestWin(<String, Object?>{
        '0.4.0': <Object?>[missingYanked],
      });
      expect(accepted!.runtimeVersion, '0.4.0');
    });

    test('候选 wheel 文件名/版本/平台精确匹配', () async {
      final badFiles = <String, Map<String, Object?>>{
        '版本不匹配': _file(version: '0.3.9', platformTag: 'win_amd64'),
        '平台不匹配': _file(
          version: '0.4.0',
          platformTag: 'manylinux_2_28_x86_64',
        ),
        'any 平台': _file(version: '0.4.0', platformTag: 'any'),
        '多平台标签': _file(
          version: '0.4.0',
          platformTag: 'win_amd64',
          fileName:
              'deepseek_harness_runtime_bin-0.4.0-py3-none-win_amd64-manylinux_2_28_x86_64.whl',
        ),
        'python 标签不符': _file(
          version: '0.4.0',
          platformTag: 'win_amd64',
          fileName:
              'deepseek_harness_runtime_bin-0.4.0-py2.py3-none-win_amd64.whl',
        ),
        '额外后缀': _file(
          version: '0.4.0',
          platformTag: 'win_amd64',
          fileName:
              'deepseek_harness_runtime_bin-0.4.0-py3-none-win_amd64.whl.sig',
        ),
        '非字符串文件名': <String, Object?>{
          ..._file(version: '0.4.0', platformTag: 'win_amd64'),
          'filename': 123,
        },
        '缺文件名': <String, Object?>{
          ..._file(version: '0.4.0', platformTag: 'win_amd64'),
        }..remove('filename'),
      };
      for (final entry in badFiles.entries) {
        expect(
          await _latestWin(<String, Object?>{
            '0.4.0': <Object?>[entry.value],
          }),
          isNull,
          reason: entry.key,
        );
      }
    });

    test('丢弃恶意或不合格 URL / SHA-256 / 尺寸 / 结构', () async {
      final good = _file(version: '0.4.0', platformTag: 'win_amd64');
      final name = _fileName('0.4.0', 'win_amd64');
      expect((await _latestWin(<String, Object?>{'0.4.0': <Object?>[good]}))!.runtimeVersion,
          '0.4.0');

      final badUrls = <Object?>[
        'http://files.pythonhosted.org/packages/aa/bb/cc/$name',
        'https://evil.example/packages/aa/bb/cc/$name',
        'https://files.pythonhosted.org.evil.example/packages/aa/bb/cc/$name',
        'https://user:pass@files.pythonhosted.org/packages/aa/bb/cc/$name',
        'https://files.pythonhosted.org/packages/aa/bb/cc/$name?token=1',
        'https://files.pythonhosted.org/packages/aa/bb/cc/$name#frag',
        'https://files.pythonhosted.org:8443/packages/aa/bb/cc/$name',
        'https://files.pythonhosted.org/packages/aa/bb/cc/other.whl',
        'https://files.pythonhosted.org/packages/aa/bb/cc/evil%20dir/$name',
        'https://files.pythonhosted.org/packages/aa//bb/$name',
        'https://files.pythonhosted.org/packages/aa/bb/cc/$name%2E',
        '/packages/aa/bb/cc/$name',
        '',
        123,
        null,
      ];
      for (final url in badUrls) {
        expect(
          await _latestWin(<String, Object?>{
            '0.4.0': <Object?>[<String, Object?>{...good, 'url': url}],
          }),
          isNull,
          reason: '$url',
        );
      }

      final badDigests = <Object?>[
        null,
        'digest',
        <String, Object?>{},
        <String, Object?>{'md5': '0' * 32},
        <String, Object?>{'sha256': 'A' * 64},
        <String, Object?>{'sha256': _sha(1).substring(1)},
        <String, Object?>{'sha256': '${_sha(1)}0'},
        <String, Object?>{'sha256': 'z' * 64},
        <String, Object?>{'sha256': 123},
        <String, Object?>{'sha256': null},
      ];
      for (final digests in badDigests) {
        expect(
          await _latestWin(<String, Object?>{
            '0.4.0': <Object?>[
              <String, Object?>{...good, 'digests': digests},
            ],
          }),
          isNull,
          reason: '$digests',
        );
      }
      final missingDigests = Map<String, Object?>.from(good)..remove('digests');
      expect(
        await _latestWin(<String, Object?>{'0.4.0': <Object?>[missingDigests]}),
        isNull,
      );

      for (final size in <Object?>[
        0,
        -1,
        1.5,
        '1024',
        true,
        null,
        RuntimeRelease.maxArtifactSizeBytes + 1,
      ]) {
        expect(
          await _latestWin(<String, Object?>{
            '0.4.0': <Object?>[
              <String, Object?>{...good, 'size': size},
            ],
          }),
          isNull,
          reason: '$size',
        );
      }

      // 可配置的制品大小上限。
      final overConfigured = _file(
        version: '0.4.0',
        platformTag: 'win_amd64',
        size: 1024,
      );
      expect(
        await _catalogFor(
          <String, Object?>{'0.4.0': <Object?>[overConfigured]},
          maxArtifactBytes: 1023,
        ).latest(
          platform: 'win',
          arch: 'x64',
          currentVersion: '0.3.0',
        ),
        isNull,
      );
      final exactConfigured = _file(
        version: '0.4.0',
        platformTag: 'win_amd64',
        size: 1023,
      );
      final accepted = await _catalogFor(
        <String, Object?>{'0.4.0': <Object?>[exactConfigured]},
        maxArtifactBytes: 1023,
      ).latest(
        platform: 'win',
        arch: 'x64',
        currentVersion: '0.3.0',
      );
      expect(accepted!.sizeBytes, 1023);

      // 非列表 / 非对象 / 未知版本键均安全丢弃。
      for (final releases in <Object?>[
        <String, Object?>{'0.4.0': 'not-a-list'},
        <String, Object?>{'0.4.0': null},
        <String, Object?>{'0.4.0': <String, Object?>{}},
        <String, Object?>{
          '0.4.0': <Object?>['text', 1, null, <Object?>[]],
        },
        <String, Object?>{'garbage-version': <Object?>[good]},
        <String, Object?>{'0.4.0.post1': <Object?>[good]},
        <String, Object?>{'0.4.0rc01': <Object?>[good]},
      ]) {
        expect(
          await _latestWin(releases),
          isNull,
          reason: '$releases',
        );
      }
    });

    test('空 releases 返回 null，结构/格式错误抛源异常', () async {
      expect(await _latestWin(<String, Object?>{}), isNull);
      expect(
        await _latestWin(<String, Object?>{
          '0.4.0': <Object?>[],
        }),
        isNull,
      );

      const badBodies = <String>[
        '',
        '   ',
        'not json',
        '[]',
        'null',
        '"text"',
        '123',
        '{}',
        '{"releases": []}',
        '{"releases": "text"}',
        '{"releases": null}',
        '{"releases": 1}',
      ];
      for (final body in badBodies) {
        await expectLater(
          PyPiRuntimeReleaseCatalog(transport: _FakeTransport(body)).latest(
            platform: 'win',
            arch: 'x64',
            currentVersion: '0.3.0',
          ),
          _throwsCatalogError,
          reason: body,
        );
      }
      expect(
        await PyPiRuntimeReleaseCatalog(
          transport: _FakeTransport('{"releases": {}}'),
        ).latest(
          platform: 'win',
          arch: 'x64',
          currentVersion: '0.3.0',
        ),
        isNull,
      );
    });

    test('运输层异常包装为源异常并保留 cause，源异常原样透传', () async {
      final cause = StateError('boom');
      final error = await _captureError(
        PyPiRuntimeReleaseCatalog(
          transport: _FakeTransport('', error: cause),
        ).latest(
          platform: 'win',
          arch: 'x64',
          currentVersion: '0.3.0',
        ),
      );
      expect(error, isA<RuntimeReleaseCatalogException>());
      final catalogError = error as RuntimeReleaseCatalogException;
      expect(catalogError.code, AgentHostErrorCode.runtimeDownloadFailed);
      expect(catalogError.cause, same(cause));
      expect(catalogError, isA<AgentHostException>());

      final timeoutError = await _captureError(
        PyPiRuntimeReleaseCatalog(
          transport: _FakeTransport('', error: TimeoutException('slow')),
        ).latest(
          platform: 'win',
          arch: 'x64',
          currentVersion: '0.3.0',
        ),
      );
      expect(timeoutError, isA<RuntimeReleaseCatalogException>());
      expect((timeoutError as RuntimeReleaseCatalogException).cause,
          isA<TimeoutException>());

      final direct = RuntimeReleaseCatalogException('direct');
      final directError = await _captureError(
        PyPiRuntimeReleaseCatalog(
          transport: _FakeTransport('', error: direct),
        ).latest(
          platform: 'win',
          arch: 'x64',
          currentVersion: '0.3.0',
        ),
      );
      expect(directError, same(direct));

      final unknownCurrent = await _captureError(
        PyPiRuntimeReleaseCatalog(transport: _FakeTransport(_metadata({}))).latest(
          platform: 'win',
          arch: 'x64',
          currentVersion: '0.3-rc1',
        ),
      );
      expect(unknownCurrent, isA<FormatException>());
    });

    test('注入的 transport 行为保持不变，不套用 HTTP 重试', () async {
      var calls = 0;
      final transport = _SwitchTransport(<FutureOr<String> Function()>[
        () {
          calls++;
          throw SocketException('flaky');
        },
        () {
          calls++;
          return _metadata(<String, Object?>{});
        },
      ]);
      final error = await _captureError(
        PyPiRuntimeReleaseCatalog(transport: transport).latest(
          platform: 'win',
          arch: 'x64',
          currentVersion: '0.3.0',
        ),
      );
      expect(error, isA<RuntimeReleaseCatalogException>());
      expect(
        (error as RuntimeReleaseCatalogException).cause,
        isA<SocketException>(),
      );
      expect(calls, 1);
    });

    test('元数据时间与大小限制', () async {
      final body = _metadata(<String, Object?>{
        '0.4.0': <Object?>[_file(version: '0.4.0', platformTag: 'win_amd64')],
      });
      final byteLength = utf8.encode(body).length;
      final exact = await PyPiRuntimeReleaseCatalog(
        transport: _FakeTransport(body),
        maxMetadataBytes: byteLength,
      ).latest(
        platform: 'win',
        arch: 'x64',
        currentVersion: '0.3.0',
      );
      expect(exact!.runtimeVersion, '0.4.0');
      await expectLater(
        PyPiRuntimeReleaseCatalog(
          transport: _FakeTransport(body),
          maxMetadataBytes: byteLength - 1,
        ).latest(
          platform: 'win',
          arch: 'x64',
          currentVersion: '0.3.0',
        ),
        _throwsCatalogError,
      );

      final hold = Completer<String>();
      final stopwatch = Stopwatch()..start();
      await expectLater(
        PyPiRuntimeReleaseCatalog(
          transport: _FakeTransport(null, hold: hold.future),
          metadataTimeout: const Duration(milliseconds: 50),
        ).latest(
          platform: 'win',
          arch: 'x64',
          currentVersion: '0.3.0',
        ),
        _throwsCatalogError,
      );
      stopwatch.stop();
      expect(stopwatch.elapsedMilliseconds, lessThan(2000));
      if (!hold.isCompleted) hold.complete('{"releases":{}}');
    });

    test('构造参数非法时抛 ArgumentError', () {
      expect(
        () => PyPiRuntimeReleaseCatalog(metadataTimeout: Duration.zero),
        throwsArgumentError,
      );
      expect(
        () => PyPiRuntimeReleaseCatalog(maxMetadataBytes: 0),
        throwsArgumentError,
      );
      expect(
        () => PyPiRuntimeReleaseCatalog(maxMetadataBytes: -1),
        throwsArgumentError,
      );
      expect(
        () => PyPiRuntimeReleaseCatalog(maxArtifactBytes: 0),
        throwsArgumentError,
      );
      expect(
        () => PyPiRuntimeReleaseCatalog(
          maxArtifactBytes: RuntimeRelease.maxArtifactSizeBytes + 1,
        ),
        throwsArgumentError,
      );
      expect(
        () => PyPiRuntimeReleaseCatalog(maxRedirects: -1),
        throwsArgumentError,
      );
      expect(
        () => PyPiRuntimeReleaseCatalog(maxRetries: -1),
        throwsArgumentError,
      );
      expect(
        () => PyPiRuntimeReleaseCatalog(maxRetries: 3),
        throwsArgumentError,
      );
    });

    test('中断/失败后无残留状态，后续发现正常', () async {
      final good = _metadata(<String, Object?>{
        '0.4.0': <Object?>[_file(version: '0.4.0', platformTag: 'win_amd64')],
      });
      final transport = _SwitchTransport(<FutureOr<String> Function()>[
        () => throw StateError('first failed'),
        () => good,
        () => throw TimeoutException('second failed'),
        () => good,
      ]);
      final catalog = PyPiRuntimeReleaseCatalog(
        transport: transport,
        metadataTimeout: const Duration(seconds: 2),
      );
      await expectLater(
        catalog.latest(
          platform: 'win',
          arch: 'x64',
          currentVersion: '0.3.0',
        ),
        _throwsCatalogError,
      );
      final second = await catalog.latest(
        platform: 'win',
        arch: 'x64',
        currentVersion: '0.3.0',
      );
      expect(second!.runtimeVersion, '0.4.0');
      await expectLater(
        catalog.latest(
          platform: 'win',
          arch: 'x64',
          currentVersion: '0.3.0',
        ),
        _throwsCatalogError,
      );
      final fourth = await catalog.latest(
        platform: 'win',
        arch: 'x64',
        currentVersion: '0.3.0',
      );
      expect(fourth!.runtimeVersion, '0.4.0');
    });
  });

  group('HttpRuntimeReleaseMetadataTransport', () {
    HttpRuntimeReleaseMetadataTransport loopbackTransport({
      Duration timeout = const Duration(seconds: 5),
      int maxBytes = 4096,
      int maxRedirects = 3,
      int maxRetries = 2,
    }) =>
        HttpRuntimeReleaseMetadataTransport(
          timeout: timeout,
          maxBytes: maxBytes,
          maxRedirects: maxRedirects,
          maxRetries: maxRetries,
          allowedHosts: const <String>{'127.0.0.1'},
          allowedSchemes: const <String>{'http'},
          allowNonDefaultPort: true,
        );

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

    Future<void> writeRawAndDestroy(HttpRequest request, String raw) async {
      final socket = await request.response.detachSocket(writeHeaders: false);
      socket.add(utf8.encode(raw));
      await socket.flush();
      socket.destroy();
    }

    Future<void> destroyMidResponse(HttpRequest request) =>
        writeRawAndDestroy(
          request,
          'HTTP/1.1 200 OK\r\n'
          'Content-Type: application/json\r\n'
          'Content-Length: 100\r\n'
          '\r\n'
          '{"releases":',
        );

    test('成功读取元数据，不携带任何密钥/凭据头', () async {
      HttpHeaders? captured;
      final server = await startServer((request) async {
        captured = request.headers;
        request.response.headers.contentType = ContentType.json;
        request.response.write('{"releases":{}}');
        await request.response.close();
      });
      final text = await loopbackTransport().fetch(
        Uri.parse('http://127.0.0.1:${server.port}/pypi/x/json'),
      );
      expect(text, '{"releases":{}}');
      final headers = captured!;
      expect(headers.value(HttpHeaders.authorizationHeader), isNull);
      expect(headers.value(HttpHeaders.cookieHeader), isNull);
      expect(headers.value('x-api-key'), isNull);
      expect(
        headers.value(HttpHeaders.userAgentHeader),
        'legado-cross-runtime-release-catalog',
      );
      expect(headers.value(HttpHeaders.acceptHeader), 'application/json');
      final headerNames = <String>[];
      headers.forEach((name, values) => headerNames.add(name.toLowerCase()));
      for (final lower in headerNames) {
        expect(lower, isNot(contains('auth')));
        expect(lower, isNot(contains('token')));
        expect(lower, isNot(contains('key')));
      }
    });

    test('跟随同一允许源的重定向，限制跳数', () async {
      final paths = <String>[];
      final server = await startServer((request) async {
        paths.add(request.uri.path);
        if (request.uri.path == '/start') {
          request.response.statusCode = HttpStatus.found;
          request.response.headers.set(HttpHeaders.locationHeader, '/final');
        } else {
          request.response.write('ok');
        }
        await request.response.close();
      });
      final text = await loopbackTransport().fetch(
        Uri.parse('http://127.0.0.1:${server.port}/start'),
      );
      expect(text, 'ok');
      expect(paths, <String>['/start', '/final']);

      paths.clear();
      final loopServer = await startServer((request) async {
        paths.add(request.uri.path);
        request.response.statusCode = HttpStatus.found;
        request.response.headers.set(HttpHeaders.locationHeader, '/loop');
        await request.response.close();
      });
      await expectLater(
        loopbackTransport(maxRedirects: 2).fetch(
          Uri.parse('http://127.0.0.1:${loopServer.port}/loop'),
        ),
        _throwsCatalogError,
      );
      expect(paths.length, 3);
    });

    test('拒绝不可信/恶意重定向目标与缺失 Location', () async {
      final targets = <String?>[
        'http://evil.example/packages/x',
        'https://127.0.0.1/packages/x', // https 不在允许 scheme 内
        'ftp://127.0.0.1/packages/x',
        'http://user:pass@127.0.0.1/packages/x?token=1',
        'http://127.0.0.1/packages/x?token=1',
        'http://127.0.0.1/packages/x#frag',
        'file:///etc/passwd',
        null,
      ];
      for (final location in targets) {
        var hits = 0;
        final server = await startServer((request) async {
          hits++;
          request.response.statusCode = HttpStatus.found;
          if (location != null) {
            request.response.headers.set(HttpHeaders.locationHeader, location);
          }
          await request.response.close();
        });
        await expectLater(
          loopbackTransport().fetch(
            Uri.parse('http://127.0.0.1:${server.port}/start'),
          ),
          _throwsCatalogError,
          reason: '$location',
        );
        expect(hits, 1, reason: '$location');
      }
    });

    test('非 200 状态与非法 UTF-8 抛源异常', () async {
      final notFound = await startServer((request) async {
        request.response.statusCode = HttpStatus.notFound;
        request.response.write('missing');
        await request.response.close();
      });
      await expectLater(
        loopbackTransport().fetch(
          Uri.parse('http://127.0.0.1:${notFound.port}/x'),
        ),
        _throwsCatalogError,
      );

      final badUtf8 = await startServer((request) async {
        request.response.add(<int>[0xff, 0xfe, 0xfd]);
        await request.response.close();
      });
      await expectLater(
        loopbackTransport().fetch(
          Uri.parse('http://127.0.0.1:${badUtf8.port}/x'),
        ),
        _throwsCatalogError,
      );
    });

    test('响应超限中止且连接关闭，后续请求不受影响', () async {
      final server = await startServer((request) async {
        if (request.uri.path == '/big') {
          request.response.add(List<int>.filled(256, 0x61));
        } else if (request.uri.path == '/declared') {
          request.response.contentLength = 256;
          request.response.add(List<int>.filled(256, 0x61));
        } else {
          request.response.write('ok');
        }
        await request.response.close();
      });
      final transport = loopbackTransport(maxBytes: 32);
      await expectLater(
        transport.fetch(Uri.parse('http://127.0.0.1:${server.port}/big')),
        _throwsCatalogError,
      );
      await expectLater(
        transport.fetch(Uri.parse('http://127.0.0.1:${server.port}/declared')),
        _throwsCatalogError,
      );
      final text = await transport.fetch(
        Uri.parse('http://127.0.0.1:${server.port}/ok'),
      );
      expect(text, 'ok');
    });

    test('请求超时抛源异常且及时返回，不遗留重试或后台请求', () async {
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
          Uri.parse('http://127.0.0.1:${server.port}/slow'),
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

    test('瞬时断连后重试成功，按 150ms 退避', () async {
      var hits = 0;
      final server = await startServer((request) async {
        hits++;
        if (hits == 1) {
          await destroyMidResponse(request);
          return;
        }
        request.response.headers.contentType = ContentType.json;
        request.response.write('{"releases":{}}');
        await request.response.close();
      });
      final stopwatch = Stopwatch()..start();
      final text = await loopbackTransport().fetch(
        Uri.parse('http://127.0.0.1:${server.port}/flaky'),
      );
      stopwatch.stop();
      expect(text, '{"releases":{}}');
      expect(hits, 2);
      expect(stopwatch.elapsedMilliseconds, greaterThanOrEqualTo(120));
      expect(stopwatch.elapsedMilliseconds, lessThan(3000));
    });

    test('连续瞬时断连最多重试两次后失败', () async {
      var hits = 0;
      final server = await startServer((request) async {
        hits++;
        await destroyMidResponse(request);
      });
      final stopwatch = Stopwatch()..start();
      final error = await _captureError(
        loopbackTransport(
          timeout: const Duration(seconds: 5),
        ).fetch(Uri.parse('http://127.0.0.1:${server.port}/down')),
      );
      stopwatch.stop();
      expect(error, isA<RuntimeReleaseCatalogException>());
      final catalogError = error as RuntimeReleaseCatalogException;
      expect(catalogError.code, AgentHostErrorCode.runtimeDownloadFailed);
      expect(
        catalogError.cause,
        anyOf(isA<HttpException>(), isA<SocketException>()),
      );
      expect(hits, 3);
      expect(stopwatch.elapsedMilliseconds, greaterThanOrEqualTo(450));
      expect(stopwatch.elapsedMilliseconds, lessThan(4000));
    });

    test('maxRetries: 0 关闭重试', () async {
      var hits = 0;
      final server = await startServer((request) async {
        hits++;
        await destroyMidResponse(request);
      });
      await expectLater(
        loopbackTransport(maxRetries: 0).fetch(
          Uri.parse('http://127.0.0.1:${server.port}/down'),
        ),
        _throwsCatalogError,
      );
      expect(hits, 1);
    });

    test('总 timeout 不被重试延长，超时后无遗留重试或后台请求', () async {
      var hits = 0;
      final server = await startServer((request) async {
        hits++;
        await destroyMidResponse(request);
      });
      final stopwatch = Stopwatch()..start();
      final error = await _captureError(
        loopbackTransport(
          timeout: const Duration(milliseconds: 300),
        ).fetch(Uri.parse('http://127.0.0.1:${server.port}/down')),
      );
      stopwatch.stop();
      expect(error, isA<RuntimeReleaseCatalogException>());
      expect(stopwatch.elapsedMilliseconds, greaterThanOrEqualTo(230));
      expect(stopwatch.elapsedMilliseconds, lessThan(1500));
      final hitsAtTimeout = hits;
      // 300ms 截止前最多完成首次 + 150ms 后的一次重试；第 400ms 退避
      // 必须被截止定时器取消，不得再发出第三次请求。
      expect(hitsAtTimeout, lessThanOrEqualTo(2));
      await Future<void>.delayed(const Duration(milliseconds: 700));
      expect(hits, hitsAtTimeout);
    });

    test('非瞬时错误不重试：非200、非法重定向、超限、协议/内容错误', () async {
      var hits = 0;
      final statusServer = await startServer((request) async {
        hits++;
        request.response.statusCode = HttpStatus.serviceUnavailable;
        await request.response.close();
      });
      await expectLater(
        loopbackTransport().fetch(
          Uri.parse('http://127.0.0.1:${statusServer.port}/status'),
        ),
        _throwsCatalogError,
      );
      expect(hits, 1);

      hits = 0;
      final redirectServer = await startServer((request) async {
        hits++;
        request.response.statusCode = HttpStatus.found;
        request.response.headers.set(
          HttpHeaders.locationHeader,
          'http://evil.example/x',
        );
        await request.response.close();
      });
      await expectLater(
        loopbackTransport().fetch(
          Uri.parse('http://127.0.0.1:${redirectServer.port}/redirect'),
        ),
        _throwsCatalogError,
      );
      expect(hits, 1);

      hits = 0;
      final oversizedServer = await startServer((request) async {
        hits++;
        request.response.write('x' * 100);
        await request.response.close();
      });
      await expectLater(
        loopbackTransport(maxBytes: 32).fetch(
          Uri.parse('http://127.0.0.1:${oversizedServer.port}/big'),
        ),
        _throwsCatalogError,
      );
      expect(hits, 1);

      hits = 0;
      final malformedServer = await startServer((request) async {
        hits++;
        await writeRawAndDestroy(request, 'THIS IS NOT HTTP\r\n\r\n');
      });
      final malformedError = await _captureError(
        loopbackTransport().fetch(
          Uri.parse('http://127.0.0.1:${malformedServer.port}/broken'),
        ),
      );
      expect(malformedError, isA<RuntimeReleaseCatalogException>());
      // 同样是 HttpException，但属于协议/内容错误，不应被误判为断连重试。
      expect(
        (malformedError as RuntimeReleaseCatalogException).cause,
        isA<HttpException>(),
      );
      expect(hits, 1);
    });

    test('默认配置拒绝非官方主机/scheme/userInfo/端口/query/fragment', () async {
      final transport = HttpRuntimeReleaseMetadataTransport();
      final badUris = <String>[
        'http://127.0.0.1:1/pypi/x/json',
        'http://pypi.org/pypi/x/json',
        'https://evil.example/pypi/x/json',
        'https://user:pass@pypi.org/pypi/x/json',
        'https://pypi.org:8443/pypi/x/json',
        'https://pypi.org/pypi/x/json?token=1',
        'https://pypi.org/pypi/x/json#frag',
        'file:///etc/passwd',
      ];
      for (final raw in badUris) {
        await expectLater(
          transport.fetch(Uri.parse(raw)),
          _throwsCatalogError,
          reason: raw,
        );
      }
    });

    test('构造参数非法时抛 ArgumentError', () {
      expect(
        () => HttpRuntimeReleaseMetadataTransport(timeout: Duration.zero),
        throwsArgumentError,
      );
      expect(
        () => HttpRuntimeReleaseMetadataTransport(maxBytes: 0),
        throwsArgumentError,
      );
      expect(
        () => HttpRuntimeReleaseMetadataTransport(maxRedirects: -1),
        throwsArgumentError,
      );
      expect(
        () => HttpRuntimeReleaseMetadataTransport(
          allowedHosts: const <String>{},
        ),
        throwsArgumentError,
      );
      expect(
        () => HttpRuntimeReleaseMetadataTransport(
          allowedSchemes: const <String>{'ftp'},
        ),
        throwsArgumentError,
      );
      expect(
        () => HttpRuntimeReleaseMetadataTransport(maxRetries: -1),
        throwsArgumentError,
      );
      expect(
        () => HttpRuntimeReleaseMetadataTransport(maxRetries: 3),
        throwsArgumentError,
      );
    });
  });

  group('RuntimeRelease.androidNpm', () {
    String sha512Integrity([int seed = 7]) => 'sha512-${base64Encode(
          List<int>.generate(64, (i) => (i + seed) & 0xff),
        )}';

    String npmUrl(String version) =>
        'https://registry.npmjs.org/@deepseek-ai/dsh/-/dsh-$version.tgz';

    RuntimeRelease npmRelease({
      String version = '0.4.0-rc.1',
      String? integrity,
      int unpackedBytes = 0,
      Uri? uri,
      String? sha256,
      int? sizeBytes,
      String? platform,
      String? arch,
      String? npmIntegrity,
    }) =>
        RuntimeRelease(
          runtimeVersion: version,
          distributionVersion: version,
          platform: platform ?? 'android',
          arch: arch ?? 'js',
          uri: uri ?? Uri.parse(npmUrl(version)),
          sizeBytes: sizeBytes ?? 0,
          sha256: sha256 ?? '',
          unpackedBytes: unpackedBytes,
          npmIntegrity: npmIntegrity ?? integrity ?? sha512Integrity(),
        );

    test('具名构造生成字段、fileName 与精确 URI，并可通过校验', () {
      final release = RuntimeRelease.androidNpm(
        version: '0.4.0-rc.1',
        integrity: sha512Integrity(),
      );
      expect(release.platform, 'android');
      expect(release.arch, 'js');
      expect(release.isAndroidNpm, isTrue);
      expect(release.runtimeVersion, '0.4.0-rc.1');
      expect(release.distributionVersion, '0.4.0-rc.1');
      expect(release.fileName, 'dsh-0.4.0-rc.1.tgz');
      expect(release.uri.toString(), npmUrl('0.4.0-rc.1'));
      expect(release.sha256, '');
      expect(release.sizeBytes, 0);
      expect(release.unpackedBytes, 0);
      expect(release.npmIntegrity, sha512Integrity());
      release.validate();

      final stable = RuntimeRelease.androidNpm(
        version: '1.2.3',
        integrity: sha512Integrity(9),
        unpackedBytes: RuntimeRelease.maxUnpackedBytes,
      )..validate();
      expect(stable.runtimeVersion, '1.2.3');
      expect(stable.distributionVersion, '1.2.3');
      expect(stable.fileName, 'dsh-1.2.3.tgz');
      expect(stable.unpackedBytes, RuntimeRelease.maxUnpackedBytes);
    });

    test('toJson/fromJson 往返并覆盖 npm 字段，== 与 hashCode 敏感', () {
      final release = RuntimeRelease.androidNpm(
        version: '0.4.0-rc.1',
        integrity: sha512Integrity(),
        unpackedBytes: 4096,
      )..validate();
      final json = release.toJson();
      expect(json['npmIntegrity'], sha512Integrity());
      expect(json['unpackedBytes'], 4096);
      final parsed = RuntimeRelease.fromJson(json);
      expect(parsed, release);
      expect(parsed.hashCode, release.hashCode);
      expect(parsed.isAndroidNpm, isTrue);
      expect(parsed.npmIntegrity, release.npmIntegrity);
      expect(parsed.unpackedBytes, 4096);
      expect(parsed.fileName, 'dsh-0.4.0-rc.1.tgz');
      expect(
        RuntimeRelease.fromJson(
          jsonDecode(jsonEncode(json)) as Map<String, dynamic>,
        ),
        release,
      );

      final otherIntegrity = RuntimeRelease.androidNpm(
        version: '0.4.0-rc.1',
        integrity: sha512Integrity(8),
        unpackedBytes: 4096,
      );
      expect(otherIntegrity, isNot(release));
      expect(otherIntegrity.hashCode, isNot(release.hashCode));
      final otherSize = RuntimeRelease.androidNpm(
        version: '0.4.0-rc.1',
        integrity: sha512Integrity(),
        unpackedBytes: 4097,
      );
      expect(otherSize, isNot(release));
      expect(otherSize.hashCode, isNot(release.hashCode));
    });

    test('拒绝非法或非规范版本', () {
      for (final bad in <String>[
        '',
        'v0.4.0',
        '0.4',
        '0.4.0rc1',
        '0.4.0-rc',
        '0.4.0-rc.01',
        '01.4.0',
        '0.4.0+local',
        '0.4.0-rc.1-extra',
      ]) {
        expect(
          () => RuntimeRelease.androidNpm(
            version: bad,
            integrity: sha512Integrity(),
          ).validate(),
          throwsFormatException,
          reason: bad,
        );
      }
      expect(
        () => npmRelease(version: '0.4.0rc1').validate(),
        throwsFormatException,
      );
      // distributionVersion 与 runtimeVersion 不一致（非 rc 形式）。
      expect(
        () => RuntimeRelease(
          runtimeVersion: '0.4.0',
          distributionVersion: '0.4.0rc1',
          platform: 'android',
          arch: 'js',
          uri: Uri.parse(npmUrl('0.4.0')),
          sizeBytes: 0,
          sha256: '',
          npmIntegrity: sha512Integrity(),
        ).validate(),
        throwsFormatException,
      );
    });

    test('拒绝非法 integrity / sha256 / 大小字段', () {
      final good = sha512Integrity();
      final nonCanonical = () {
        final canonical = base64Encode(List<int>.filled(64, 0));
        const alphabet =
            'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
        final index = canonical.length - 3;
        final current = alphabet.indexOf(canonical[index]);
        final mutated = alphabet[current ^ 1];
        return 'sha512-${canonical.substring(0, index)}$mutated'
            '${canonical.substring(index + 1)}';
      }();
      final badIntegrities = <String?>[
        null,
        '',
        good.substring(7),
        'sha256-${base64Encode(List<int>.filled(32, 0))}',
        'SHA512-${base64Encode(List<int>.filled(64, 0))}',
        'sha512-${base64Encode(List<int>.filled(63, 0))}',
        'sha512-${base64Encode(List<int>.filled(65, 0))}',
        nonCanonical,
        '$good\n',
        '$good ',
        good.replaceFirst('=', ''),
        'sha512-',
      ];
      for (final bad in badIntegrities) {
        expect(
          () => RuntimeRelease(
            runtimeVersion: '0.4.0',
            distributionVersion: '0.4.0',
            platform: 'android',
            arch: 'js',
            uri: Uri.parse(npmUrl('0.4.0')),
            sizeBytes: 0,
            sha256: '',
            npmIntegrity: bad,
          ).validate(),
          throwsFormatException,
          reason: '$bad',
        );
      }
      expect(
        () => npmRelease(version: '0.4.0', integrity: good).validate(),
        returnsNormally,
      );

      expect(
        () => npmRelease(version: '0.4.0', sha256: _sha(1)).validate(),
        throwsFormatException,
      );
      expect(
        () => npmRelease(version: '0.4.0', sha256: 'not-empty').validate(),
        throwsFormatException,
      );
      for (final badSize in <int>[-1, 1, 1024]) {
        expect(
          () => npmRelease(version: '0.4.0', sizeBytes: badSize).validate(),
          throwsFormatException,
          reason: '$badSize',
        );
      }
      for (final badUnpacked in <int>[
        -1,
        RuntimeRelease.maxUnpackedBytes + 1,
      ]) {
        expect(
          () => npmRelease(version: '0.4.0', unpackedBytes: badUnpacked)
              .validate(),
          throwsFormatException,
          reason: '$badUnpacked',
        );
      }
      expect(
        () => npmRelease(version: '0.4.0', unpackedBytes: 0).validate(),
        returnsNormally,
      );
      expect(
        () => npmRelease(
          version: '0.4.0',
          unpackedBytes: RuntimeRelease.maxUnpackedBytes,
        ).validate(),
        returnsNormally,
      );
    });

    test('拒绝非精确 npm URL', () {
      const version = '0.4.0';
      final badUrls = <String>[
        'http://registry.npmjs.org/@deepseek-ai/dsh/-/dsh-$version.tgz',
        'https://evil.example/@deepseek-ai/dsh/-/dsh-$version.tgz',
        'https://registry.npmjs.org.evil.example/@deepseek-ai/dsh/-/dsh-$version.tgz',
        'https://user:pass@registry.npmjs.org/@deepseek-ai/dsh/-/dsh-$version.tgz',
        'https://user@registry.npmjs.org/@deepseek-ai/dsh/-/dsh-$version.tgz',
        'https://registry.npmjs.org:8443/@deepseek-ai/dsh/-/dsh-$version.tgz',
        'https://registry.npmjs.org/@deepseek-ai/dsh/-/dsh-$version.tgz?token=1',
        'https://registry.npmjs.org/@deepseek-ai/dsh/-/dsh-$version.tgz#frag',
        'https://registry.npmjs.org/@deepseek-ai/dsh/-/dsh-0.4.1.tgz',
        'https://registry.npmjs.org/@deepseek-ai/dsh/-/dsh-$version.tgz.sig',
        'https://registry.npmjs.org/@deepseek-ai/other/-/dsh-$version.tgz',
        'https://registry.npmjs.org/@deepseek-ai/dsh/-/../dsh-$version.tgz',
        'https://registry.npmjs.org/@deepseek-ai/dsh/-/dsh-$version.tgz/',
        'https://registry.npmjs.org/@deepseek-ai/dsh/-/dsh-$version%2Ftgz',
        'https://registry.npmjs.org/@deepseek-ai//dsh/-/dsh-$version.tgz',
        'https://registry.npmjs.org/@deepseek-ai/dsh/-/dsh-$version.tgz\\',
        '/@deepseek-ai/dsh/-/dsh-$version.tgz',
        '',
      ];
      for (final bad in badUrls) {
        expect(
          () => npmRelease(version: version, uri: Uri.parse(bad)).validate(),
          throwsFormatException,
          reason: bad,
        );
      }
      expect(
        () => npmRelease(
          version: version,
          uri: Uri.parse(npmUrl(version)),
        ).validate(),
        returnsNormally,
      );
    });

    test('拒绝混合平台/元数据：android 非 js、非 android 带 npm 字段', () {
      for (final pair in <List<String>>[
        <String>['android', 'arm64'],
        <String>['android', 'x64'],
        <String>['win', 'js'],
        <String>['linux', 'js'],
        <String>['', 'js'],
        <String>['android', ''],
      ]) {
        final release = npmRelease(
          version: '0.4.0',
          platform: pair[0],
          arch: pair[1],
        );
        expect(release.isAndroidNpm, isFalse, reason: pair.join('/'));
        expect(release.validate, throwsFormatException, reason: pair.join('/'));
        expect(() => release.fileName, throwsFormatException, reason: pair.join('/'));
      }

      final winWithIntegrity = RuntimeRelease(
        runtimeVersion: '0.4.0',
        distributionVersion: '0.4.0',
        platform: 'win',
        arch: 'x64',
        uri: Uri.parse(_artifactUrl(_fileName('0.4.0', 'win_amd64'))),
        sizeBytes: 1024,
        sha256: _sha(1),
        npmIntegrity: sha512Integrity(),
      );
      expect(winWithIntegrity.isAndroidNpm, isFalse);
      expect(winWithIntegrity.validate, throwsFormatException);

      final winWithUnpacked = RuntimeRelease(
        runtimeVersion: '0.4.0',
        distributionVersion: '0.4.0',
        platform: 'win',
        arch: 'x64',
        uri: Uri.parse(_artifactUrl(_fileName('0.4.0', 'win_amd64'))),
        sizeBytes: 1024,
        sha256: _sha(1),
        unpackedBytes: 0,
      );
      expect(winWithUnpacked.validate, throwsFormatException);

      // 现有 wheel 构造行为不变：无 npm 字段时正常通过。
      final plainWin = _winRelease(
        runtimeVersion: '0.4.0',
        distributionVersion: '0.4.0',
      );
      expect(plainWin.validate, returnsNormally);
    });

    test('fromJson 覆盖 npm 字段的缺失/类型错误并拒绝 wheel 携带 npm 字段', () {
      final good = RuntimeRelease.androidNpm(
        version: '0.4.0-rc.1',
        integrity: sha512Integrity(),
        unpackedBytes: 1024,
      ).toJson();
      expect(RuntimeRelease.fromJson(good).isAndroidNpm, isTrue);

      for (final key in <String>['npmIntegrity', 'unpackedBytes']) {
        final missing = Map<String, dynamic>.from(good)..remove(key);
        expect(
          () => RuntimeRelease.fromJson(missing),
          throwsFormatException,
          reason: 'missing $key',
        );
        final wrongType = Map<String, dynamic>.from(good)
          ..[key] = key == 'unpackedBytes' ? '1024' : 123;
        expect(
          () => RuntimeRelease.fromJson(wrongType),
          throwsFormatException,
          reason: 'wrong type $key',
        );
      }
      expect(
        () => RuntimeRelease.fromJson(
          Map<String, dynamic>.from(good)..['npmIntegrity'] = 'sha512-bad',
        ),
        throwsFormatException,
      );
      expect(
        () => RuntimeRelease.fromJson(
          Map<String, dynamic>.from(good)..['unpackedBytes'] = -1,
        ),
        throwsFormatException,
      );
      expect(
        () => RuntimeRelease.fromJson(
          Map<String, dynamic>.from(good)..['unpackedBytes'] = 1.5,
        ),
        throwsFormatException,
      );
      expect(
        () => RuntimeRelease.fromJson(
          Map<String, dynamic>.from(good)..['sha256'] = _sha(1),
        ),
        throwsFormatException,
      );
      expect(
        () => RuntimeRelease.fromJson(
          Map<String, dynamic>.from(good)..['sizeBytes'] = 10,
        ),
        throwsFormatException,
      );

      final wheelJson = _winRelease(
        runtimeVersion: '0.4.0',
        distributionVersion: '0.4.0',
      ).toJson();
      expect(wheelJson.containsKey('npmIntegrity'), isFalse);
      expect(wheelJson.containsKey('unpackedBytes'), isFalse);
      expect(
        () => RuntimeRelease.fromJson(
          Map<String, dynamic>.from(wheelJson)..['npmIntegrity'] =
              sha512Integrity(),
        ),
        throwsFormatException,
      );
      expect(
        () => RuntimeRelease.fromJson(
          Map<String, dynamic>.from(wheelJson)..['unpackedBytes'] = 0,
        ),
        throwsFormatException,
      );
    });
  });
}

Future<Object?> _captureError(Future<Object?> future) async {
  try {
    await future;
  } catch (error) {
    return error;
  }
  fail('expected an error');
}
