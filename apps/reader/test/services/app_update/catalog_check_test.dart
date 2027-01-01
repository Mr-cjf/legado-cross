import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/app_update/app_update_service.dart';

import 'app_update_test_support.dart';

Matcher throwsUpdate(String message) => throwsA(
  isA<AppUpdateException>().having(
    (error) => error.message,
    'message',
    message,
  ),
);

Matcher throwsUpdateCode(String message, String code) => throwsA(
  isA<AppUpdateException>()
      .having((error) => error.message, 'message', message)
      .having((error) => error.code, 'code', code),
);

String otherSha = List<String>.filled(64, '0').join();

String jsonOf(List<Object?> releases) => jsonEncode(releases);

/// 默认让静态清单源不可用（404）：API / preview 回退路径的用例聚焦原有行为；
/// 静态清单主源相关用例显式设置清单响应。
ScriptedTransport testTransport({Map<String, Object>? metadata}) {
  final transport = ScriptedTransport(metadata: metadata);
  transport.setMetadataJson(appUpdateReleasesManifestUri, '', statusCode: 404);
  return transport;
}

void main() {
  final payload = utf8Bytes('legado-cross-android-apk-payload');
  final sha = sha256Hex(payload);

  AppUpdateCatalog androidCatalog(ScriptedTransport transport) =>
      AppUpdateCatalog(
        platform: AppUpdatePlatform.android,
        transport: transport,
      );

  AppUpdateCatalog windowsCatalog(ScriptedTransport transport) =>
      AppUpdateCatalog(
        platform: AppUpdatePlatform.windows,
        transport: transport,
      );

  /// 构造一个只含单个 Android 新版本（1.0.1+2）的脚本化传输。
  ScriptedTransport singleReleaseTransport({
    String tag = 'v1.0.1+2',
    String name = 'legado-cross 1.0.1 试用版',
    String body = '<!-- legado-cross-version: 1.0.1+2 -->',
    List<Object?>? assets,
    Map<String, Object>? extraMetadata,
  }) {
    final transport = testTransport(metadata: extraMetadata);
    transport.setMetadataJson(
      appUpdateReleasesUri,
      jsonOf(<Object?>[
        releaseJson(
          tag: tag,
          name: name,
          body: body,
          assets:
              assets ??
              <Object?>[androidAssetJson(size: payload.length, sha256: sha)],
        ),
      ]),
    );
    return transport;
  }

  ScriptedTransport apiTransport(Object apiOutcome) {
    final transport = testTransport();
    if (apiOutcome is String) {
      transport.setMetadataJson(appUpdateReleasesUri, apiOutcome);
    } else if (apiOutcome is AppUpdateMetadataResult) {
      transport.metadata[appUpdateReleasesUri.toString()] = apiOutcome;
    } else {
      transport.setMetadataError(appUpdateReleasesUri, apiOutcome);
    }
    return transport;
  }

  group('版本识别', () {
    test('跳过 draft 与无关 Release，选择最高三段版本（含 prerelease）', () async {
      final transport = testTransport();
      transport.setMetadataJson(
        appUpdateReleasesUri,
        jsonOf(<Object?>[
          releaseJson(
            tag: 'preview-abc1234',
            name: 'legado-cross 1.0.1 试用版',
            assets: <Object?>[
              androidAssetJson(
                tag: 'preview-abc1234',
                size: payload.length,
                sha256: sha,
              ),
            ],
          ),
          releaseJson(
            tag: 'v9.9.9+9',
            name: 'legado-cross 9.9.9',
            body: '<!-- legado-cross-version: 9.9.9+9 -->',
            draft: true,
            assets: <Object?>[
              androidAssetJson(
                tag: 'v9.9.9+9',
                size: payload.length,
                sha256: sha,
              ),
            ],
          ),
          releaseJson(
            tag: 'v1.0.1+2',
            name: 'legado-cross 1.0.1 试用版',
            body: '<!-- legado-cross-version: 1.0.1+2 -->',
            prerelease: true,
            assets: <Object?>[
              androidAssetJson(size: payload.length, sha256: sha),
            ],
          ),
          releaseJson(tag: 'nightly-20260101', name: 'Nightly build'),
          releaseJson(
            tag: 'v1.0.2+3',
            name: 'legado-cross 1.0.2 试用版',
            body: '说明文字\n<!-- legado-cross-version: 1.0.2+3 -->\n更多说明',
            prerelease: true,
            assets: <Object?>[
              androidAssetJson(
                tag: 'v1.0.2+3',
                size: payload.length,
                sha256: sha,
              ),
            ],
          ),
          releaseJson(
            tag: 'v1.0.0+1',
            name: 'legado-cross 1.0.0',
            body: '<!-- legado-cross-version: 1.0.0+1 -->',
          ),
        ]),
      );

      final result = await androidCatalog(transport)
          .check(const AppVersion('1.0.0', 1));

      expect(
        result,
        AppRelease(
          version: const AppVersion('1.0.2', 3),
          tag: 'v1.0.2+3',
          url: Uri.parse(appUpdateAssetUrl('v1.0.2+3', androidAsset)),
          sizeBytes: payload.length,
          sha256: sha,
        ),
      );
      expect(transport.metadataCalls, <Uri>[
        appUpdateReleasesManifestUri,
        appUpdateReleasesUri,
      ]);
    });

    test('发布体标记优先于 tag 与标题', () async {
      final transport = singleReleaseTransport(
        tag: 'preview-abc1234',
        name: 'legado-cross 1.0.9 试用版',
        body: '<!-- legado-cross-version: 1.0.1+2 -->',
        assets: <Object?>[
          androidAssetJson(
            tag: 'preview-abc1234',
            size: payload.length,
            sha256: sha,
          ),
        ],
      );

      final result = await androidCatalog(transport)
          .check(const AppVersion('1.0.0', 1));

      expect(result, isNotNull);
      expect(result!.version, const AppVersion('1.0.1', 2));
      expect(result.tag, 'preview-abc1234');
      expect(
        result.url,
        Uri.parse(appUpdateAssetUrl('preview-abc1234', androidAsset)),
      );
    });

    test('兼容 tag 格式 vX.Y.Z(+B)', () async {
      final transport = singleReleaseTransport(
        tag: 'v1.2.3',
        name: 'Release notes',
        body: '没有版本标记',
        assets: <Object?>[
          androidAssetJson(tag: 'v1.2.3', size: payload.length, sha256: sha),
        ],
      );

      final result = await androidCatalog(transport)
          .check(const AppVersion('1.0.1', 2));

      expect(result, isNotNull);
      expect(result!.version, const AppVersion('1.2.3', null));
      expect(result.tag, 'v1.2.3');
    });

    test('兼容带 build 的 tag 格式 vX.Y.Z+B', () async {
      final transport = singleReleaseTransport(
        tag: 'v1.2.3+7',
        name: 'Release notes',
        body: '',
        assets: <Object?>[
          androidAssetJson(tag: 'v1.2.3+7', size: payload.length, sha256: sha),
        ],
      );

      final result = await androidCatalog(transport)
          .check(const AppVersion('1.0.1', 2));

      expect(result, isNotNull);
      expect(result!.version, const AppVersion('1.2.3', 7));
    });

    test('兼容标题格式 legado-cross X.Y.Z 试用版', () async {
      final transport = singleReleaseTransport(
        tag: 'preview-1234567',
        name: 'legado-cross 1.0.1 试用版',
        body: '',
        assets: <Object?>[
          androidAssetJson(
            tag: 'preview-1234567',
            size: payload.length,
            sha256: sha,
          ),
        ],
      );

      final result = await androidCatalog(transport)
          .check(const AppVersion('1.0.0', 1));

      expect(result, isNotNull);
      expect(result!.version, const AppVersion('1.0.1', null));
      expect(result.tag, 'preview-1234567');
    });

    test('旧 preview-2594e5c 固定识别为 1.0.0+1', () async {
      ScriptedTransport legacyTransport() {
        final transport = testTransport();
        transport.setMetadataJson(
          appUpdateReleasesUri,
          jsonOf(<Object?>[
            releaseJson(
              tag: 'preview-2594e5c',
              name: 'legado-cross 预览版',
              assets: <Object?>[
                androidAssetJson(
                  tag: 'preview-2594e5c',
                  size: payload.length,
                  sha256: sha,
                ),
              ],
            ),
          ]),
        );
        return transport;
      }

      final same = await androidCatalog(legacyTransport())
          .check(const AppVersion('1.0.0', 1));
      expect(same, isNull);

      final older = await androidCatalog(legacyTransport())
          .check(const AppVersion('0.9.9', 0));
      expect(older, isNotNull);
      expect(older!.version, const AppVersion('1.0.0', 1));
      expect(older.tag, 'preview-2594e5c');

      // 已安装 1.0.1+2 时，旧的 preview-2594e5c（1.0.0+1）不构成更新。
      final installed = await androidCatalog(legacyTransport())
          .check(const AppVersion('1.0.1', 2));
      expect(installed, isNull);
    });

    test('发布体出现版本标记但格式非法时报错，即使 tag 合法', () async {
      final transport = singleReleaseTransport(
        tag: 'v1.0.1',
        name: 'legado-cross 1.0.1',
        body: '<!-- legado-cross-version: 1.0.1+abc -->',
        assets: <Object?>[
          androidAssetJson(tag: 'v1.0.1', size: payload.length, sha256: sha),
        ],
      );

      await expectLater(
        androidCatalog(transport).check(const AppVersion('1.0.0', 1)),
        throwsUpdate('更新信息格式错误'),
      );
    });

    test('无 build 的版本标记可识别', () async {
      final transport = singleReleaseTransport(
        tag: 'preview-abc1234',
        name: 'legado-cross 1.0.1 试用版',
        body: '<!-- legado-cross-version: 1.0.1 -->',
        assets: <Object?>[
          androidAssetJson(
            tag: 'preview-abc1234',
            size: payload.length,
            sha256: sha,
          ),
        ],
      );

      final result = await androidCatalog(transport)
          .check(const AppVersion('1.0.0', 1));
      expect(result, isNotNull);
      expect(result!.version, const AppVersion('1.0.1', null));
    });

    test('版本标记独占一行时可带行首尾空白与 CRLF', () async {
      final transport = singleReleaseTransport(
        tag: 'preview-abc1234',
        name: 'legado-cross 1.0.2 试用版',
        body: '说明文字\r\n  <!-- legado-cross-version: 1.0.2+3 -->  \r\n结尾说明',
        assets: <Object?>[
          androidAssetJson(
            tag: 'preview-abc1234',
            size: payload.length,
            sha256: sha,
          ),
        ],
      );

      final result = await androidCatalog(transport)
          .check(const AppVersion('1.0.0', 1));
      expect(result, isNotNull);
      expect(result!.version, const AppVersion('1.0.2', 3));
      expect(result.tag, 'preview-abc1234');
    });

    test('版本标记未独占一行时按格式错误拒绝，即使 tag 合法', () async {
      for (final body in <String>[
        '说明文字 <!-- legado-cross-version: 1.0.1+2 -->',
        '<!-- legado-cross-version: 1.0.1+2 --> 尾注',
        '<!-- legado-cross-version:\n1.0.1+2 -->',
      ]) {
        final transport = singleReleaseTransport(
          tag: 'v1.0.1+2',
          name: 'legado-cross 1.0.1',
          body: body,
          assets: <Object?>[
            androidAssetJson(size: payload.length, sha256: sha),
          ],
        );

        await expectLater(
          androidCatalog(transport).check(const AppVersion('1.0.0', 1)),
          throwsUpdate('更新信息格式错误'),
          reason: 'body=$body',
        );
      }
    });

    test('无发布标记时非法 tag 不匹配任何版本格式', () async {
      final transport = singleReleaseTransport(
        tag: 'preview-abc1234',
        name: 'Other release',
        body: '',
        assets: <Object?>[
          androidAssetJson(
            tag: 'preview-abc1234',
            size: payload.length,
            sha256: sha,
          ),
        ],
      );

      await expectLater(
        androidCatalog(transport).check(const AppVersion('1.0.0', 1)),
        throwsUpdate('无法识别发布版本信息'),
      );
    });
  });

  group('版本比较', () {
    test('三段按数值比较：1.0.10 > 1.0.9', () async {
      final transport = singleReleaseTransport(
        tag: 'v1.0.10+10',
        name: 'legado-cross 1.0.10',
        body: '<!-- legado-cross-version: 1.0.10+10 -->',
        assets: <Object?>[
          androidAssetJson(
            tag: 'v1.0.10+10',
            size: payload.length,
            sha256: sha,
          ),
        ],
      );

      final result = await androidCatalog(transport)
          .check(const AppVersion('1.0.9', 9));
      expect(result, isNotNull);
      expect(result!.version, const AppVersion('1.0.10', 10));
    });

    test('当前版本等于或高于候选版本时无更新', () async {
      final equal = await androidCatalog(singleReleaseTransport())
          .check(const AppVersion('1.0.1', 2));
      expect(equal, isNull);

      final higher = await androidCatalog(singleReleaseTransport())
          .check(const AppVersion('1.1.0', 3));
      expect(higher, isNull);

      final higherTripleLowerBuild = await androidCatalog(
        singleReleaseTransport(),
      ).check(const AppVersion('2.0.0', 1));
      expect(higherTripleLowerBuild, isNull);
    });

    test('相同三段版本且双方 build 非空时比较 build（Android）', () async {
      final upgraded = await androidCatalog(singleReleaseTransport())
          .check(const AppVersion('1.0.1', 1));
      expect(upgraded, isNotNull);
      expect(upgraded!.version, const AppVersion('1.0.1', 2));

      final sameBuild = await androidCatalog(singleReleaseTransport())
          .check(const AppVersion('1.0.1', 2));
      expect(sameBuild, isNull);

      final lowerBuild = await androidCatalog(singleReleaseTransport())
          .check(const AppVersion('1.0.1', 3));
      expect(lowerBuild, isNull);
    });

    test('相同三段版本任一方 build 缺失时不算更新', () async {
      final transportNoBuild = singleReleaseTransport(
        tag: 'preview-abc1234',
        body: '',
        assets: <Object?>[
          androidAssetJson(
            tag: 'preview-abc1234',
            size: payload.length,
            sha256: sha,
          ),
        ],
      );
      expect(
        await androidCatalog(transportNoBuild)
            .check(const AppVersion('1.0.1', 2)),
        isNull,
      );

      expect(
        await androidCatalog(singleReleaseTransport())
            .check(const AppVersion('1.0.1', null)),
        isNull,
      );
    });

    test('Android build 不得倒退：三段更高但 build 未递增时报错', () async {
      final lower = singleReleaseTransport(
        tag: 'v1.0.2+2',
        name: 'legado-cross 1.0.2',
        body: '<!-- legado-cross-version: 1.0.2+2 -->',
        assets: <Object?>[
          androidAssetJson(tag: 'v1.0.2+2', size: payload.length, sha256: sha),
        ],
      );
      await expectLater(
        androidCatalog(lower).check(const AppVersion('1.0.1', 2)),
        throwsUpdate('新版本构建号未递增，无法安装更新'),
      );

      final regressed = singleReleaseTransport(
        tag: 'v1.0.2+1',
        name: 'legado-cross 1.0.2',
        body: '<!-- legado-cross-version: 1.0.2+1 -->',
        assets: <Object?>[
          androidAssetJson(tag: 'v1.0.2+1', size: payload.length, sha256: sha),
        ],
      );
      await expectLater(
        androidCatalog(regressed).check(const AppVersion('1.0.1', 2)),
        throwsUpdate('新版本构建号未递增，无法安装更新'),
      );

      final advanced = singleReleaseTransport(
        tag: 'v1.0.2+3',
        name: 'legado-cross 1.0.2',
        body: '<!-- legado-cross-version: 1.0.2+3 -->',
        assets: <Object?>[
          androidAssetJson(tag: 'v1.0.2+3', size: payload.length, sha256: sha),
        ],
      );
      final result = await androidCatalog(advanced)
          .check(const AppVersion('1.0.1', 2));
      expect(result, isNotNull);
      expect(result!.version, const AppVersion('1.0.2', 3));
    });

    test('Windows 使用 ZIP 资产且相同三段版本比较 build', () async {
      final zipPayload = utf8Bytes('legado-cross-windows-zip');
      final zipSha = sha256Hex(zipPayload);
      final transport = testTransport();
      transport.setMetadataJson(
        appUpdateReleasesUri,
        jsonOf(<Object?>[
          releaseJson(
            tag: 'v1.0.1+3',
            name: 'legado-cross 1.0.1',
            body: '<!-- legado-cross-version: 1.0.1+3 -->',
            assets: <Object?>[
              windowsAssetJson(
                tag: 'v1.0.1+3',
                size: zipPayload.length,
                sha256: zipSha,
              ),
            ],
          ),
        ]),
      );

      final result = await windowsCatalog(transport)
          .check(const AppVersion('1.0.1', 2));
      expect(result, isNotNull);
      expect(result!.version, const AppVersion('1.0.1', 3));
      expect(
        result.url,
        Uri.parse(appUpdateAssetUrl('v1.0.1+3', windowsAsset)),
      );
      expect(result.sha256, zipSha);

      expect(
        await windowsCatalog(transport).check(const AppVersion('1.0.1', 3)),
        isNull,
      );
    });

    test('Windows 三段更高时允许 build 不前进', () async {
      final zipPayload = utf8Bytes('legado-cross-windows-zip');
      final zipSha = sha256Hex(zipPayload);
      final transport = testTransport();
      transport.setMetadataJson(
        appUpdateReleasesUri,
        jsonOf(<Object?>[
          releaseJson(
            tag: 'v2.0.0+2',
            name: 'legado-cross 2.0.0',
            body: '<!-- legado-cross-version: 2.0.0+2 -->',
            assets: <Object?>[
              windowsAssetJson(
                tag: 'v2.0.0+2',
                size: zipPayload.length,
                sha256: zipSha,
              ),
            ],
          ),
        ]),
      );

      final result = await windowsCatalog(transport)
          .check(const AppVersion('1.0.1', 5));
      expect(result, isNotNull);
      expect(result!.version, const AppVersion('2.0.0', 2));
    });

    test('当前版本信息无效时报错且不请求网络', () async {
      final transport = testTransport();
      await expectLater(
        androidCatalog(transport).check(const AppVersion('1.0', 1)),
        throwsUpdate('当前版本信息无效'),
      );
      await expectLater(
        androidCatalog(transport).check(const AppVersion('1.0.0', -1)),
        throwsUpdate('当前版本信息无效'),
      );
      expect(transport.metadataCalls, isEmpty);
    });
  });

  group('元数据格式', () {
    test('非法 JSON、非数组、条目类型错误均为更新信息格式错误', () async {
      final invalidBodies = <String>[
        'not json',
        '{"message":"rate limited"}',
        '[1]',
        jsonOf(<Object?>[
          <String, Object?>{'tag_name': 123},
        ]),
        jsonOf(<Object?>[releaseJson(tag: 'v1.0.1', draft: 'no')]),
        jsonOf(<Object?>[
          releaseJson(tag: 'v1.0.1', assets: <Object?>[123]),
        ]),
        jsonOf(<Object?>[
          <String, Object?>{
            'tag_name': 'v1.0.1',
            'assets': <Object?>[
              <String, Object?>{'name': 5},
            ],
          },
        ]),
      ];

      for (final body in invalidBodies) {
        await expectLater(
          androidCatalog(apiTransport(body))
              .check(const AppVersion('1.0.0', 1)),
          throwsUpdate('更新信息格式错误'),
          reason: body,
        );
      }
    });

    test('非空但没有可识别版本时报错，不误报无更新', () async {
      final transport = apiTransport(
        jsonOf(<Object?>[
          releaseJson(tag: 'nightly-1', name: 'Nightly'),
          releaseJson(tag: 'docs', name: 'Documentation'),
        ]),
      );

      await expectLater(
        androidCatalog(transport).check(const AppVersion('1.0.0', 1)),
        throwsUpdate('无法识别发布版本信息'),
      );
    });

    test('空数组视为无更新', () async {
      final transport = apiTransport('[]');
      expect(
        await androidCatalog(transport).check(const AppVersion('1.0.0', 1)),
        isNull,
      );
    });
  });

  group('资产与校验', () {
    test('正常返回官方 APK 信息，SHA-256 规范为小写', () async {
      final transport = singleReleaseTransport(
        assets: <Object?>[
          androidAssetJson(
            size: payload.length,
            digest: 'sha256:${sha.toUpperCase()}',
          ),
        ],
      );

      final result = await androidCatalog(transport)
          .check(const AppVersion('1.0.0', 1));
      expect(result, isNotNull);
      expect(result!.sha256, sha);
      expect(result.sizeBytes, payload.length);
      expect(
        result.url,
        Uri.parse(
          'https://github.com/Mr-cjf/legado-cross/releases/download/v1.0.1+2/legado-cross-android.apk',
        ),
      );
    });

    test('缺少 digest 时回退读取同一版 SHA256SUMS.txt 并精确匹配', () async {
      final transport = singleReleaseTransport(
        assets: <Object?>[
          androidAssetJson(size: payload.length),
          sumsAssetJson(),
        ],
      );
      final sumsUri = Uri.parse(appUpdateAssetUrl('v1.0.1+2', sumsAsset));
      transport.setMetadataJson(
        sumsUri,
        '$otherSha  $windowsAsset\n$sha  $androidAsset\n',
      );

      final result = await androidCatalog(transport)
          .check(const AppVersion('1.0.0', 1));
      expect(result, isNotNull);
      expect(result!.sha256, sha);
      expect(transport.metadataCalls, <Uri>[
          appUpdateReleasesManifestUri,
          appUpdateReleasesUri,
          sumsUri,
        ]);
    });

    test('digest 为空字符串时同样回退 SHA256SUMS.txt', () async {
      final transport = singleReleaseTransport(
        assets: <Object?>[
          androidAssetJson(size: payload.length, digest: ''),
          sumsAssetJson(),
        ],
      );
      final sumsUri = Uri.parse(appUpdateAssetUrl('v1.0.1+2', sumsAsset));
      transport.setMetadataJson(sumsUri, '$sha *$androidAsset\r\n');

      final result = await androidCatalog(transport)
          .check(const AppVersion('1.0.0', 1));
      expect(result, isNotNull);
      expect(result!.sha256, sha);
    });

    test('缺少 digest 且没有 SHA256SUMS.txt 时明确报错', () async {
      final transport = singleReleaseTransport(
        assets: <Object?>[androidAssetJson(size: payload.length)],
      );

      await expectLater(
        androidCatalog(transport).check(const AppVersion('1.0.0', 1)),
        throwsUpdate('新版本缺少安装包校验信息'),
      );
      expect(transport.metadataCalls, <Uri>[
        appUpdateReleasesManifestUri,
        appUpdateReleasesUri,
      ]);
    });

    test('SHA256SUMS.txt 不含本资产或存在重复条目时报错', () async {
      final sumsUri = Uri.parse(appUpdateAssetUrl('v1.0.1+2', sumsAsset));

      final missing = singleReleaseTransport(
        assets: <Object?>[
          androidAssetJson(size: payload.length),
          sumsAssetJson(),
        ],
      );
      missing.setMetadataJson(sumsUri, '$otherSha  $windowsAsset\n');
      await expectLater(
        androidCatalog(missing).check(const AppVersion('1.0.0', 1)),
        throwsUpdate('新版本缺少安装包校验信息'),
      );

      final duplicated = singleReleaseTransport(
        assets: <Object?>[
          androidAssetJson(size: payload.length),
          sumsAssetJson(),
        ],
      );
      duplicated.setMetadataJson(
        sumsUri,
        '$sha  $androidAsset\n$otherSha  $androidAsset\n',
      );
      await expectLater(
        androidCatalog(duplicated).check(const AppVersion('1.0.0', 1)),
        throwsUpdate('新版本资产校验信息无效'),
      );
    });

    test('SHA256SUMS.txt 请求失败时明确报错', () async {
      final sumsUri = Uri.parse(appUpdateAssetUrl('v1.0.1+2', sumsAsset));

      final notFound = singleReleaseTransport(
        assets: <Object?>[
          androidAssetJson(size: payload.length),
          sumsAssetJson(),
        ],
      );
      notFound.setMetadataJson(sumsUri, '', statusCode: 404);
      await expectLater(
        androidCatalog(notFound).check(const AppVersion('1.0.0', 1)),
        throwsUpdate('无法获取新版本安装包校验信息'),
      );

      final network = singleReleaseTransport(
        assets: <Object?>[
          androidAssetJson(size: payload.length),
          sumsAssetJson(),
        ],
      );
      network.setMetadataError(
        sumsUri,
        const AppUpdateTransportException(AppUpdateTransportErrorKind.network),
      );
      await expectLater(
        androidCatalog(network).check(const AppVersion('1.0.0', 1)),
        throwsUpdate('无法获取新版本安装包校验信息'),
      );
    });

    test('SHA256SUMS.txt 资产本身未上传完成时报错', () async {
      final transport = singleReleaseTransport(
        assets: <Object?>[
          androidAssetJson(size: payload.length),
          assetJson(
            name: sumsAsset,
            tag: 'v1.0.1+2',
            state: 'starter',
            size: 128,
          ),
        ],
      );

      await expectLater(
        androidCatalog(transport).check(const AppVersion('1.0.0', 1)),
        throwsUpdate('新版本资产尚未上传完成'),
      );
    });

    test('digest 格式非法时报错', () async {
      for (final digest in <Object>[
        'sha256:abc',
        'md5:$otherSha',
        'sha256:${sha}0',
        123,
      ]) {
        final transport = singleReleaseTransport(
          assets: <Object?>[
            androidAssetJson(size: payload.length, digest: digest),
          ],
        );
        await expectLater(
          androidCatalog(transport).check(const AppVersion('1.0.0', 1)),
          throwsUpdate('新版本资产校验信息无效'),
          reason: '$digest',
        );
      }
    });

    test('资产 state 必须为 uploaded', () async {
      for (final state in <Object?>['starter', 'processing', null, 1]) {
        final transport = singleReleaseTransport(
          assets: <Object?>[
            assetJson(
              name: androidAsset,
              tag: 'v1.0.1+2',
              state: state,
              size: payload.length,
              digest: 'sha256:$sha',
            ),
          ],
        );
        await expectLater(
          androidCatalog(transport).check(const AppVersion('1.0.0', 1)),
          throwsUpdate('新版本资产尚未上传完成'),
          reason: '$state',
        );
      }
    });

    test('资产大小必须为正数且在合理上限内', () async {
      for (final size in <Object?>[
        0,
        -1,
        '12',
        null,
        appUpdateMaxAssetSizeBytes + 1,
      ]) {
        final transport = singleReleaseTransport(
          assets: <Object?>[
            assetJson(
              name: androidAsset,
              tag: 'v1.0.1+2',
              size: size,
              digest: 'sha256:$sha',
            ),
          ],
        );
        await expectLater(
          androidCatalog(transport).check(const AppVersion('1.0.0', 1)),
          throwsUpdate('新版本资产信息无效'),
          reason: '$size',
        );
      }
    });

    test('资产下载地址必须精确匹配官方 GitHub release 地址', () async {
      const tag = 'v1.0.1+2';
      final badUrls = <String>[
        'https://github.com/other/legado-cross/releases/download/$tag/$androidAsset',
        'http://github.com/Mr-cjf/legado-cross/releases/download/$tag/$androidAsset',
        'https://github.com/Mr-cjf/legado-cross/releases/download/$tag/$androidAsset?download=1',
        'https://github.com/Mr-cjf/legado-cross/releases/download/$tag/$androidAsset#frag',
        'https://github.com/Mr-cjf/legado-cross/releases/download/v1.0.1/$androidAsset',
        'https://github.com/Mr-cjf/legado-cross/releases/download/$tag/$windowsAsset',
        'https://github.com/Mr-cjf/legado-cross/releases/download/$tag/$androidAsset/',
        'https://github.com:8443/Mr-cjf/legado-cross/releases/download/$tag/$androidAsset',
        'https://user@github.com/Mr-cjf/legado-cross/releases/download/$tag/$androidAsset',
        'https://evil.example/$androidAsset',
        'https://github.com/Mr-cjf/legado-cross/releases/download/$tag/',
      ];

      for (final url in badUrls) {
        final transport = singleReleaseTransport(
          assets: <Object?>[
            assetJson(
              name: androidAsset,
              tag: tag,
              size: payload.length,
              digest: 'sha256:$sha',
              browserDownloadUrl: url,
            ),
          ],
        );
        await expectLater(
          androidCatalog(transport).check(const AppVersion('1.0.0', 1)),
          throwsUpdate('新版本资产下载地址无效'),
          reason: url,
        );
      }
    });

    test('非法 release tag 报错', () async {
      final transport = singleReleaseTransport(
        tag: 'bad..tag',
        body: '<!-- legado-cross-version: 1.0.1+2 -->',
        assets: <Object?>[
          assetJson(
            name: androidAsset,
            tag: 'bad..tag',
            size: payload.length,
            digest: 'sha256:$sha',
          ),
        ],
      );

      await expectLater(
        androidCatalog(transport).check(const AppVersion('1.0.0', 1)),
        throwsUpdate('新版本标签信息无效'),
      );
    });

    test('重复同名资产报错', () async {
      final transport = singleReleaseTransport(
        assets: <Object?>[
          androidAssetJson(size: payload.length, sha256: sha),
          androidAssetJson(size: payload.length, sha256: otherSha),
        ],
      );

      await expectLater(
        androidCatalog(transport).check(const AppVersion('1.0.0', 1)),
        throwsUpdate('新版本资产信息无效'),
      );
    });

    test('Android 新版缺 APK、Windows 新版缺 ZIP 时分别报错', () async {
      final androidTransport = testTransport();
      androidTransport.setMetadataJson(
        appUpdateReleasesUri,
        jsonOf(<Object?>[
          releaseJson(
            tag: 'v1.0.1+2',
            name: 'legado-cross 1.0.1',
            body: '<!-- legado-cross-version: 1.0.1+2 -->',
            assets: <Object?>[
              windowsAssetJson(size: payload.length, sha256: sha),
              sumsAssetJson(),
            ],
          ),
        ]),
      );
      await expectLater(
        androidCatalog(androidTransport).check(const AppVersion('1.0.0', 1)),
        throwsUpdate('新版本缺少 Android 安装包'),
      );

      final windowsTransport = testTransport();
      windowsTransport.setMetadataJson(
        appUpdateReleasesUri,
        jsonOf(<Object?>[
          releaseJson(
            tag: 'v1.0.1+2',
            name: 'legado-cross 1.0.1',
            body: '<!-- legado-cross-version: 1.0.1+2 -->',
            assets: <Object?>[
              androidAssetJson(size: payload.length, sha256: sha),
              sumsAssetJson(),
            ],
          ),
        ]),
      );
      await expectLater(
        windowsCatalog(windowsTransport).check(const AppVersion('1.0.0', 1)),
        throwsUpdate('新版本缺少 Windows 压缩包'),
      );
    });

    test('最高版本缺资产时报错，不会退回旧版本', () async {
      final transport = testTransport();
      transport.setMetadataJson(
        appUpdateReleasesUri,
        jsonOf(<Object?>[
          releaseJson(
            tag: 'v1.0.1+2',
            name: 'legado-cross 1.0.1',
            body: '<!-- legado-cross-version: 1.0.1+2 -->',
            assets: <Object?>[
              androidAssetJson(size: payload.length, sha256: sha),
            ],
          ),
          releaseJson(
            tag: 'v1.0.2+3',
            name: 'legado-cross 1.0.2',
            body: '<!-- legado-cross-version: 1.0.2+3 -->',
          ),
        ]),
      );

      await expectLater(
        androidCatalog(transport).check(const AppVersion('1.0.0', 1)),
        throwsUpdate('新版本缺少 Android 安装包'),
      );
    });
  });

  group('preview.json 只读回退', () {
    final previewPayload = utf8Bytes('preview-apk-bytes');
    final previewSha = sha256Hex(previewPayload);
    final zipPayload = utf8Bytes('preview-zip');
    final previewJson = jsonOf(<Object?>[
      releaseJson(
        tag: 'preview-xxxxxxx',
        name: 'legado-cross 1.0.1 试用版',
        body: '<!-- legado-cross-version: 1.0.1+2 -->',
        draft: false,
        prerelease: true,
        assets: <Object?>[
          androidAssetJson(
            tag: 'preview-xxxxxxx',
            size: previewPayload.length,
            sha256: previewSha,
          ),
          windowsAssetJson(
            tag: 'preview-xxxxxxx',
            size: zipPayload.length,
            sha256: sha256Hex(zipPayload),
          ),
          sumsAssetJson(tag: 'preview-xxxxxxx'),
        ],
      ),
    ]);

    Future<AppRelease?> checkWithFallback({
      AppUpdateMetadataResult? apiResult,
      Object? apiError,
      required Object? previewOutcome,
    }) async {
      final transport = testTransport();
      if (apiError != null) {
        transport.setMetadataError(appUpdateReleasesUri, apiError);
      } else if (apiResult != null) {
        transport.metadata[appUpdateReleasesUri.toString()] = apiResult;
      }
      if (previewOutcome is String) {
        transport.setMetadataJson(appUpdatePreviewFallbackUri, previewOutcome);
      } else if (previewOutcome is AppUpdateMetadataResult) {
        transport.metadata[appUpdatePreviewFallbackUri.toString()] =
            previewOutcome;
      } else if (previewOutcome != null) {
        transport.setMetadataError(appUpdatePreviewFallbackUri, previewOutcome);
      }
      return androidCatalog(transport).check(const AppVersion('1.0.0', 1));
    }

    test('API 403 限流时回退 preview.json 并返回新版', () async {
      final transport = testTransport();
      transport.setMetadataJson(
        appUpdateReleasesUri,
        '{"message":"API rate limit exceeded"}',
        statusCode: 403,
      );
      transport.setMetadataJson(appUpdatePreviewFallbackUri, previewJson);

      final result = await androidCatalog(transport)
          .check(const AppVersion('1.0.0', 1));
      expect(result, isNotNull);
      expect(result!.version, const AppVersion('1.0.1', 2));
      expect(result.tag, 'preview-xxxxxxx');
      expect(
        result.url,
        Uri.parse(appUpdateAssetUrl('preview-xxxxxxx', androidAsset)),
      );
      expect(result.sizeBytes, previewPayload.length);
      expect(result.sha256, previewSha);
      expect(transport.metadataCalls, <Uri>[
        appUpdateReleasesManifestUri,
        appUpdateReleasesUri,
        appUpdatePreviewFallbackUri,
      ]);
    });

    test('API 429 时回退 preview.json', () async {
      final result = await checkWithFallback(
        apiResult: const AppUpdateMetadataResult(statusCode: 429, body: ''),
        previewOutcome: previewJson,
      );
      expect(result, isNotNull);
      expect(result!.version, const AppVersion('1.0.1', 2));
    });

    test('API 超时或连接失败时回退 preview.json', () async {
      final timeout = await checkWithFallback(
        apiError: const AppUpdateTransportException(
          AppUpdateTransportErrorKind.timeout,
        ),
        previewOutcome: previewJson,
      );
      expect(timeout, isNotNull);
      expect(timeout!.version, const AppVersion('1.0.1', 2));

      final network = await checkWithFallback(
        apiError: const AppUpdateTransportException(
          AppUpdateTransportErrorKind.network,
        ),
        previewOutcome: previewJson,
      );
      expect(network, isNotNull);
      expect(network!.version, const AppVersion('1.0.1', 2));
    });

    test('API 403 且 preview 返回 403/404 时报错，不误报无更新', () async {
      await expectLater(
        checkWithFallback(
          apiResult: const AppUpdateMetadataResult(statusCode: 403, body: ''),
          previewOutcome: const AppUpdateMetadataResult(
            statusCode: 403,
            body: '',
          ),
        ),
        throwsUpdateCode(
          '更新服务暂时受限，请稍后重试',
          appUpdateServiceLimitedCode,
        ),
      );
      await expectLater(
        checkWithFallback(
          apiResult: const AppUpdateMetadataResult(statusCode: 403, body: ''),
          previewOutcome: const AppUpdateMetadataResult(
            statusCode: 404,
            body: '',
          ),
        ),
        throwsUpdateCode(
          '更新服务暂时受限，请稍后重试',
          appUpdateServiceLimitedCode,
        ),
      );
    });

    test('API 与 preview 均网络异常时明确报错', () async {
      await expectLater(
        checkWithFallback(
          apiError: const AppUpdateTransportException(
            AppUpdateTransportErrorKind.network,
          ),
          previewOutcome: const AppUpdateTransportException(
            AppUpdateTransportErrorKind.network,
          ),
        ),
        throwsUpdate('检查更新失败，请检查网络后重试'),
      );
      await expectLater(
        checkWithFallback(
          apiError: const AppUpdateTransportException(
            AppUpdateTransportErrorKind.network,
          ),
          previewOutcome: const AppUpdateTransportException(
            AppUpdateTransportErrorKind.timeout,
          ),
        ),
        throwsUpdate('检查更新超时，请稍后重试'),
      );
    });

    test('preview 内容解析/校验错误不会被吞掉', () async {
      await expectLater(
        checkWithFallback(
          apiResult: const AppUpdateMetadataResult(statusCode: 403, body: ''),
          previewOutcome: 'not json',
        ),
        throwsUpdate('更新信息格式错误'),
      );
      await expectLater(
        checkWithFallback(
          apiResult: const AppUpdateMetadataResult(statusCode: 403, body: ''),
          previewOutcome: jsonOf(<Object?>[
            releaseJson(tag: 'nightly-1', name: 'Nightly'),
          ]),
        ),
        throwsUpdate('无法识别发布版本信息'),
      );
      await expectLater(
        checkWithFallback(
          apiResult: const AppUpdateMetadataResult(statusCode: 403, body: ''),
          previewOutcome: jsonOf(<Object?>[
            releaseJson(
              tag: 'preview-xxxxxxx',
              name: 'legado-cross 1.0.1 试用版',
              body: '<!-- legado-cross-version: 1.0.1+2 -->',
              assets: <Object?>[sumsAssetJson(tag: 'preview-xxxxxxx')],
            ),
          ]),
        ),
        throwsUpdate('新版本缺少 Android 安装包'),
      );
    });

    test('preview 回退后判定无更新时抛受限错误，不误报已是最新', () async {
      final transport = testTransport();
      transport.setMetadataJson(
        appUpdateReleasesUri,
        '{"message":"API rate limit exceeded"}',
        statusCode: 403,
      );
      transport.setMetadataJson(appUpdatePreviewFallbackUri, previewJson);

      await expectLater(
        androidCatalog(transport).check(const AppVersion('1.0.1', 2)),
        throwsUpdateCode(
          '更新服务暂时受限，请稍后重试',
          appUpdateServiceLimitedCode,
        ),
      );
      expect(transport.metadataCalls, <Uri>[
        appUpdateReleasesManifestUri,
        appUpdateReleasesUri,
        appUpdatePreviewFallbackUri,
      ]);
    });

    test('API 成功但数据有问题时不回退 preview', () async {
      final transport = apiTransport('{"message":"broken"}');
      transport.setMetadataJson(appUpdatePreviewFallbackUri, previewJson);

      await expectLater(
        androidCatalog(transport).check(const AppVersion('1.0.0', 1)),
        throwsUpdate('更新信息格式错误'),
      );
      expect(transport.metadataCalls, <Uri>[
        appUpdateReleasesManifestUri,
        appUpdateReleasesUri,
      ]);
    });

    test('API 成功但新版缺资产时不回退 preview', () async {
      final transport = singleReleaseTransport(assets: <Object?>[]);
      transport.setMetadataJson(appUpdatePreviewFallbackUri, previewJson);

      await expectLater(
        androidCatalog(transport).check(const AppVersion('1.0.0', 1)),
        throwsUpdate('新版本缺少 Android 安装包'),
      );
      expect(transport.metadataCalls, <Uri>[
        appUpdateReleasesManifestUri,
        appUpdateReleasesUri,
      ]);
    });

    test('API 其他非 200 仍回退 preview，协议错误不回退', () async {
      final serverError = apiTransport(
        const AppUpdateMetadataResult(statusCode: 500, body: ''),
      );
      serverError.setMetadataJson(appUpdatePreviewFallbackUri, previewJson);
      final result = await androidCatalog(
        serverError,
      ).check(const AppVersion('1.0.0', 1));
      expect(result, isNotNull);
      expect(result!.version, const AppVersion('1.0.1', 2));
      expect(serverError.metadataCalls, <Uri>[
        appUpdateReleasesManifestUri,
        appUpdateReleasesUri,
        appUpdatePreviewFallbackUri,
      ]);

      final serverErrorNoPreview = apiTransport(
        const AppUpdateMetadataResult(statusCode: 500, body: ''),
      );
      serverErrorNoPreview.setMetadataJson(
        appUpdatePreviewFallbackUri,
        '',
        statusCode: 404,
      );
      await expectLater(
        androidCatalog(
          serverErrorNoPreview,
        ).check(const AppVersion('1.0.0', 1)),
        throwsUpdate('检查更新失败，更新服务暂时不可用，请稍后重试'),
      );
      expect(serverErrorNoPreview.metadataCalls, <Uri>[
        appUpdateReleasesManifestUri,
        appUpdateReleasesUri,
        appUpdatePreviewFallbackUri,
      ]);

      final protocol = apiTransport(
        const AppUpdateTransportException(
          AppUpdateTransportErrorKind.invalidRedirect,
        ),
      );
      protocol.setMetadataJson(appUpdatePreviewFallbackUri, previewJson);
      await expectLater(
        androidCatalog(protocol).check(const AppVersion('1.0.0', 1)),
        throwsUpdate('检查更新失败，请稍后重试'),
      );
      expect(protocol.metadataCalls, <Uri>[
        appUpdateReleasesManifestUri,
        appUpdateReleasesUri,
      ]);
    });
  });

  group('五端资产与版本比较', () {
    AppUpdateCatalog catalogOf(
      AppUpdatePlatform platform,
      ScriptedTransport transport,
    ) => AppUpdateCatalog(platform: platform, transport: transport);

    test('macOS/Linux 按平台能力取资产名，SHA256SUMS 多行多资产精确匹配', () async {
      final macPayload = utf8Bytes('legado-cross-macos-universal-zip');
      final macSha = sha256Hex(macPayload);
      final linuxPayload = utf8Bytes('legado-cross-linux-x64-tar-gz');
      final linuxSha = sha256Hex(linuxPayload);
      final sums =
          '$otherSha  $androidAsset\r\n'
          '$macSha  $macosAsset\n'
          '$linuxSha *$linuxAsset\n'
          '$otherSha  $windowsAsset\n';
      final sumsUri = Uri.parse(appUpdateAssetUrl('v1.0.14+15', sumsAsset));

      for (final platform in <AppUpdatePlatform>[
        AppUpdatePlatform.macos,
        AppUpdatePlatform.linux,
      ]) {
        final payload = platform == AppUpdatePlatform.macos
            ? macPayload
            : linuxPayload;
        final sha = platform == AppUpdatePlatform.macos ? macSha : linuxSha;
        final assetName = platform.assetName!;
        final transport = testTransport();
        transport.setMetadataJson(
          appUpdateReleasesUri,
          jsonOf(<Object?>[
            releaseJson(
              tag: 'v1.0.14+15',
              name: 'legado-cross 1.0.14',
              body: '<!-- legado-cross-version: 1.0.14+15 -->',
              assets: <Object?>[
                macosAssetJson(tag: 'v1.0.14+15', size: macPayload.length),
                linuxAssetJson(tag: 'v1.0.14+15', size: linuxPayload.length),
                sumsAssetJson(tag: 'v1.0.14+15'),
              ],
            ),
          ]),
        );
        transport.setMetadataJson(sumsUri, sums);

        final result = await catalogOf(
          platform,
          transport,
        ).check(const AppVersion('1.0.13', 14));
        expect(result, isNotNull, reason: platform.name);
        expect(result!.version, const AppVersion('1.0.14', 15));
        expect(
          result.url,
          Uri.parse(appUpdateAssetUrl('v1.0.14+15', assetName)),
          reason: platform.name,
        );
        expect(result.sizeBytes, payload.length);
        expect(result.sha256, sha, reason: platform.name);
        expect(result.hasDownloadAsset, isTrue);
        expect(transport.metadataCalls, <Uri>[
          appUpdateReleasesManifestUri,
          appUpdateReleasesUri,
          sumsUri,
        ]);
      }
    });

    test('桌面平台三段更高时 build 不递增也更新；相同三段按 build 比较', () async {
      for (final platform in <AppUpdatePlatform>[
        AppUpdatePlatform.windows,
        AppUpdatePlatform.macos,
        AppUpdatePlatform.linux,
      ]) {
        final payload = utf8Bytes('desktop-${platform.name}');
        final sha = sha256Hex(payload);
        final assetName = platform.assetName!;
        ScriptedTransport transportFor({
          required String version,
          required int build,
        }) {
          final transport = testTransport();
          transport.setMetadataJson(
            appUpdateReleasesUri,
            jsonOf(<Object?>[
              releaseJson(
                tag: 'v$version+$build',
                name: 'legado-cross $version',
                body: '<!-- legado-cross-version: $version+$build -->',
                assets: <Object?>[
                  assetJson(
                    name: assetName,
                    tag: 'v$version+$build',
                    size: payload.length,
                    digest: 'sha256:$sha',
                  ),
                ],
              ),
            ]),
          );
          return transport;
        }

        // 三段更高但 build 倒退：非 Android 仍算更新。
        final higher = await catalogOf(
          platform,
          transportFor(version: '2.0.0', build: 2),
        ).check(const AppVersion('1.0.1', 9));
        expect(higher, isNotNull, reason: platform.name);
        expect(higher!.version, const AppVersion('2.0.0', 2));

        // 三段相同：build 更大才算更新。
        final buildBump = await catalogOf(
          platform,
          transportFor(version: '1.0.1', build: 2),
        ).check(const AppVersion('1.0.1', 1));
        expect(buildBump, isNotNull, reason: platform.name);
        expect(
          await catalogOf(
            platform,
            transportFor(version: '1.0.1', build: 2),
          ).check(const AppVersion('1.0.1', 2)),
          isNull,
          reason: platform.name,
        );
        expect(
          await catalogOf(
            platform,
            transportFor(version: '1.0.1', build: 2),
          ).check(const AppVersion('1.0.1', 3)),
          isNull,
          reason: platform.name,
        );

        // 相同三段且任一方 build 缺失：不算更新。
        expect(
          await catalogOf(
            platform,
            transportFor(version: '1.0.1', build: 2),
          ).check(const AppVersion('1.0.1', null)),
          isNull,
          reason: platform.name,
        );

        // 当前 build 缺失但三段更高：算更新。
        final noBuildCurrent = await catalogOf(
          platform,
          transportFor(version: '1.0.2', build: 1),
        ).check(const AppVersion('1.0.1', null));
        expect(noBuildCurrent, isNotNull, reason: platform.name);
        expect(noBuildCurrent!.version, const AppVersion('1.0.2', 1));
      }
    });

    test('当前版本为空串或不可解析时报错且不请求网络（五端）', () async {
      for (final platform in AppUpdatePlatform.values) {
        for (final current in <AppVersion>[
          const AppVersion('', null),
          const AppVersion('1.0', 1),
          const AppVersion('v1.0.1', null),
          const AppVersion('1.0.1.x', 1),
          const AppVersion('1.0.1', -1),
        ]) {
          final transport = testTransport();
          await expectLater(
            catalogOf(platform, transport).check(current),
            throwsUpdate('当前版本信息无效'),
            reason: '${platform.name} $current',
          );
          expect(transport.metadataCalls, isEmpty, reason: platform.name);
        }
      }
    });

    test('各平台缺本平台资产时报对应文案', () async {
      for (final platform in <AppUpdatePlatform>[
        AppUpdatePlatform.android,
        AppUpdatePlatform.windows,
        AppUpdatePlatform.macos,
        AppUpdatePlatform.linux,
      ]) {
        final transport = testTransport();
        transport.setMetadataJson(
          appUpdateReleasesUri,
          jsonOf(<Object?>[
            releaseJson(
              tag: 'v1.0.1+2',
              name: 'legado-cross 1.0.1',
              body: '<!-- legado-cross-version: 1.0.1+2 -->',
              assets: <Object?>[sumsAssetJson()],
            ),
          ]),
        );
        await expectLater(
          catalogOf(platform, transport).check(const AppVersion('1.0.0', 1)),
          throwsUpdate('新版本缺少 ${platform.assetLabel}'),
          reason: platform.name,
        );
      }
    });
  });

  group('iOS 发布页外链', () {
    AppUpdateCatalog iosCatalog(ScriptedTransport transport) =>
        AppUpdateCatalog(platform: AppUpdatePlatform.ios, transport: transport);

    ScriptedTransport iosTransport({
      String tag = 'preview-abc1234',
      String name = '',
      String body = '<!-- legado-cross-version: 1.0.14+15 -->',
      List<Object?> assets = const <Object?>[],
    }) {
      final transport = testTransport();
      transport.setMetadataJson(
        appUpdateReleasesUri,
        jsonOf(<Object?>[
          releaseJson(tag: tag, name: name, body: body, assets: assets),
        ]),
      );
      return transport;
    }

    test('版本标记 + preview-<7位小写hex> tag 即可，不要求任何资产', () async {
      final transport = iosTransport();

      final result = await iosCatalog(
        transport,
      ).check(const AppVersion('1.0.13', 14));

      expect(result, isNotNull);
      expect(result!.version, const AppVersion('1.0.14', 15));
      expect(result.tag, 'preview-abc1234');
      expect(result.url, Uri.parse(appUpdateReleasePageUrl('preview-abc1234')));
      expect(isAllowedAppUpdateReleasePageUri(result.url), isTrue);
      expect(result.hasDownloadAsset, isFalse);
      expect(result.sizeBytes, 0);
      expect(result.sha256, '');
      expect(transport.metadataCalls, <Uri>[
        appUpdateReleasesManifestUri,
        appUpdateReleasesUri,
      ]);
    });

    test('iOS 按 semver+build 比较：三段更高即可，相同三段比较 build', () async {
      final higher = await iosCatalog(
        iosTransport(
          tag: 'preview-abc1234',
          body: '<!-- legado-cross-version: 1.0.15+1 -->',
        ),
      ).check(const AppVersion('1.0.14', 99));
      expect(higher, isNotNull);
      expect(higher!.version, const AppVersion('1.0.15', 1));

      expect(
        await iosCatalog(
          iosTransport(),
        ).check(const AppVersion('1.0.14', 15)),
        isNull,
      );

      final buildBump = await iosCatalog(
        iosTransport(),
      ).check(const AppVersion('1.0.14', 14));
      expect(buildBump, isNotNull);
    });

    test('iOS tag 非 preview-<7位小写hex> 时报标签无效', () async {
      for (final tag in <String>[
        'v1.0.14+15',
        'preview-ABC1234',
        'preview-abc123',
        'preview-abc12345',
        'preview-xyz1234',
        'nightly-abc1234',
      ]) {
        await expectLater(
          iosCatalog(
            iosTransport(tag: tag),
          ).check(const AppVersion('1.0.13', 14)),
          throwsUpdate('新版本标签信息无效'),
          reason: tag,
        );
      }
    });

    test('iOS 缺少版本标记时报错', () async {
      // preview tag 且标题能解析版本，但发布体没有版本标记。
      await expectLater(
        iosCatalog(
          iosTransport(
            tag: 'preview-abc1234',
            name: 'legado-cross 1.0.14 试用版',
            body: '',
          ),
        ).check(const AppVersion('1.0.13', 14)),
        throwsUpdate('新版本缺少版本标记'),
      );

      // preview tag 且标题也无法解析版本：无法识别发布版本。
      await expectLater(
        iosCatalog(
          iosTransport(tag: 'preview-abc1234', body: ''),
        ).check(const AppVersion('1.0.13', 14)),
        throwsUpdate('无法识别发布版本信息'),
      );

      // 旧 preview-2594e5c 同样要求版本标记。
      await expectLater(
        iosCatalog(
          iosTransport(tag: 'preview-2594e5c', body: ''),
        ).check(const AppVersion('0.9.9', 0)),
        throwsUpdate('新版本缺少版本标记'),
      );
    });

    test('iOS 忽略资产列表，缺少 APK/ZIP 也不影响外链结果', () async {
      final transport = iosTransport(
        assets: <Object?>[sumsAssetJson(tag: 'preview-abc1234')],
      );
      final result = await iosCatalog(
        transport,
      ).check(const AppVersion('1.0.13', 14));
      expect(result, isNotNull);
      expect(result!.hasDownloadAsset, isFalse);
      expect(transport.metadataCalls, <Uri>[
        appUpdateReleasesManifestUri,
        appUpdateReleasesUri,
      ]);
    });

    test('iOS 支持 preview.json 回退', () async {
      final transport = testTransport();
      transport.setMetadataJson(
        appUpdateReleasesUri,
        '{"message":"API rate limit exceeded"}',
        statusCode: 403,
      );
      transport.setMetadataJson(
        appUpdatePreviewFallbackUri,
        jsonOf(<Object?>[
          releaseJson(
            tag: 'preview-c6af740',
            name: 'legado-cross 1.0.14',
            body: '<!-- legado-cross-version: 1.0.14+15 -->',
          ),
        ]),
      );

      final result = await iosCatalog(
        transport,
      ).check(const AppVersion('1.0.13', 14));
      expect(result, isNotNull);
      expect(result!.tag, 'preview-c6af740');
      expect(
        result.url,
        Uri.parse(appUpdateReleasePageUrl('preview-c6af740')),
      );
      expect(transport.metadataCalls, <Uri>[
        appUpdateReleasesManifestUri,
        appUpdateReleasesUri,
        appUpdatePreviewFallbackUri,
      ]);
    });
  });
}
