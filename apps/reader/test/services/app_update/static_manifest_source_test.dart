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

String jsonOf(List<Object?> releases) => jsonEncode(releases);

void main() {
  final payload = utf8Bytes('static-manifest-android-apk-bytes');
  final sha = sha256Hex(payload);
  final previewPayload = utf8Bytes('static-manifest-preview-bytes');
  final previewSha = sha256Hex(previewPayload);

  AppUpdateCatalog androidCatalog(ScriptedTransport transport) =>
      AppUpdateCatalog(
        platform: AppUpdatePlatform.android,
        transport: transport,
      );

  AppUpdateCatalog iosCatalog(ScriptedTransport transport) =>
      AppUpdateCatalog(platform: AppUpdatePlatform.ios, transport: transport);

  /// 静态清单（`updates/releases.json`）：与 GitHub Releases API 数组同构的
  /// 裁剪版，含最新正式版条目。
  String manifestJson({
    String tag = 'v1.0.2+3',
    String body = '<!-- legado-cross-version: 1.0.2+3 -->\n\n# 映想 1.0.2',
    List<Object?>? assets,
    List<Object?> extra = const <Object?>[],
  }) => jsonOf(<Object?>[
    ...extra,
    releaseJson(
      tag: tag,
      name: '映想 1.0.2',
      body: body,
      draft: false,
      prerelease: false,
      assets:
          assets ??
          <Object?>[
            androidAssetJson(
              tag: tag,
              size: payload.length,
              sha256: sha,
            ),
            sumsAssetJson(tag: tag),
          ],
    ),
  ]);

  String previewJson({String tag = 'preview-xxxxxxx', String version = '1.0.1'}) =>
      jsonOf(<Object?>[
        releaseJson(
          tag: tag,
          name: 'legado-cross $version 试用版',
          body: '<!-- legado-cross-version: $version+2 -->',
          draft: false,
          prerelease: true,
          assets: <Object?>[
            androidAssetJson(
              tag: tag,
              size: previewPayload.length,
              sha256: previewSha,
            ),
            sumsAssetJson(tag: tag),
          ],
        ),
      ]);

  group('静态清单主源', () {
    test('清单命中即返回，不请求 GitHub API 与 preview.json', () async {
      final transport = ScriptedTransport();
      transport.setMetadataJson(appUpdateReleasesManifestUri, manifestJson());

      final result = await androidCatalog(
        transport,
      ).check(const AppVersion('1.0.1', 2));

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
      expect(transport.metadataCalls, <Uri>[appUpdateReleasesManifestUri]);
    });

    test('清单中 draft 跳过、无关条目忽略、取最高版本', () async {
      final transport = ScriptedTransport();
      transport.setMetadataJson(
        appUpdateReleasesManifestUri,
        manifestJson(
          extra: <Object?>[
            releaseJson(
              tag: 'v9.9.9+9',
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
            releaseJson(tag: 'nightly-20260101', name: 'Nightly build'),
          ],
        ),
      );

      final result = await androidCatalog(
        transport,
      ).check(const AppVersion('1.0.1', 2));
      expect(result!.version, const AppVersion('1.0.2', 3));
      expect(transport.metadataCalls, <Uri>[appUpdateReleasesManifestUri]);
    });

    test('清单已是最新版本时返回无更新', () async {
      final transport = ScriptedTransport();
      transport.setMetadataJson(appUpdateReleasesManifestUri, manifestJson());

      final result = await androidCatalog(
        transport,
      ).check(const AppVersion('1.0.2', 3));
      expect(result, isNull);
      expect(transport.metadataCalls, <Uri>[appUpdateReleasesManifestUri]);
    });

    test('清单为空数组（发布流程尚未写入）时回退 GitHub API', () async {
      final transport = ScriptedTransport();
      transport.setMetadataJson(appUpdateReleasesManifestUri, '[]');
      transport.setMetadataJson(appUpdateReleasesUri, manifestJson());

      final result = await androidCatalog(
        transport,
      ).check(const AppVersion('1.0.1', 2));
      expect(result, isNotNull);
      expect(result!.version, const AppVersion('1.0.2', 3));
      expect(transport.metadataCalls, <Uri>[
        appUpdateReleasesManifestUri,
        appUpdateReleasesUri,
      ]);
    });

    test('清单内容格式错误时直接报错，不回退也不误报无更新', () async {
      final transport = ScriptedTransport();
      transport.setMetadataJson(appUpdateReleasesManifestUri, 'not json');
      transport.setMetadataJson(appUpdateReleasesUri, manifestJson());

      await expectLater(
        androidCatalog(transport).check(const AppVersion('1.0.1', 2)),
        throwsUpdate('更新信息格式错误'),
      );
      expect(transport.metadataCalls, <Uri>[appUpdateReleasesManifestUri]);
    });

    test('清单新版本缺少本平台资产时报错，不回退 API', () async {
      final transport = ScriptedTransport();
      transport.setMetadataJson(
        appUpdateReleasesManifestUri,
        manifestJson(assets: <Object?>[sumsAssetJson(tag: 'v1.0.2+3')]),
      );
      transport.setMetadataJson(appUpdateReleasesUri, manifestJson());

      await expectLater(
        androidCatalog(transport).check(const AppVersion('1.0.1', 2)),
        throwsUpdate('新版本缺少 Android 安装包'),
      );
      expect(transport.metadataCalls, <Uri>[appUpdateReleasesManifestUri]);
    });

    test('iOS 静态清单命中：版本标记 + preview tag 外链', () async {
      final transport = ScriptedTransport();
      transport.setMetadataJson(
        appUpdateReleasesManifestUri,
        jsonOf(<Object?>[
          releaseJson(
            tag: 'preview-abc1234',
            name: 'legado-cross 1.0.14',
            body: '<!-- legado-cross-version: 1.0.14+15 -->',
            draft: false,
            prerelease: true,
            assets: const <Object?>[],
          ),
        ]),
      );

      final result = await iosCatalog(
        transport,
      ).check(const AppVersion('1.0.13', 14));
      expect(result, isNotNull);
      expect(result!.version, const AppVersion('1.0.14', 15));
      expect(result.url, Uri.parse(appUpdateReleasePageUrl('preview-abc1234')));
      expect(transport.metadataCalls, <Uri>[appUpdateReleasesManifestUri]);
    });
  });

  group('静态清单失败时回退', () {
    test('清单 403 时回退 GitHub API 并命中', () async {
      final transport = ScriptedTransport();
      transport.setMetadataJson(
        appUpdateReleasesManifestUri,
        '{"message":"rate limit"}',
        statusCode: 403,
      );
      transport.setMetadataJson(appUpdateReleasesUri, manifestJson());

      final result = await androidCatalog(
        transport,
      ).check(const AppVersion('1.0.1', 2));
      expect(result!.version, const AppVersion('1.0.2', 3));
      expect(transport.metadataCalls, <Uri>[
        appUpdateReleasesManifestUri,
        appUpdateReleasesUri,
      ]);
    });

    test('清单 404 时回退 GitHub API 并命中', () async {
      final transport = ScriptedTransport();
      transport.setMetadataJson(
        appUpdateReleasesManifestUri,
        '',
        statusCode: 404,
      );
      transport.setMetadataJson(appUpdateReleasesUri, manifestJson());

      final result = await androidCatalog(
        transport,
      ).check(const AppVersion('1.0.1', 2));
      expect(result!.version, const AppVersion('1.0.2', 3));
      expect(transport.metadataCalls, <Uri>[
        appUpdateReleasesManifestUri,
        appUpdateReleasesUri,
      ]);
    });

    test('清单与 API 均 403 时回退 preview.json 并命中新版本', () async {
      final transport = ScriptedTransport();
      transport.setMetadataJson(
        appUpdateReleasesManifestUri,
        '{"message":"rate limit"}',
        statusCode: 403,
      );
      transport.setMetadataJson(
        appUpdateReleasesUri,
        '{"message":"API rate limit exceeded"}',
        statusCode: 403,
      );
      transport.setMetadataJson(appUpdatePreviewFallbackUri, previewJson());

      final result = await androidCatalog(
        transport,
      ).check(const AppVersion('1.0.0', 1));
      expect(result, isNotNull);
      expect(result!.version, const AppVersion('1.0.1', 2));
      expect(result.tag, 'preview-xxxxxxx');
      expect(result.sha256, previewSha);
      expect(transport.metadataCalls, <Uri>[
        appUpdateReleasesManifestUri,
        appUpdateReleasesUri,
        appUpdatePreviewFallbackUri,
      ]);
    });

    test('清单与 API 均失败、preview 命中但判定无更新：抛受限错误，不误报已是最新', () async {
      final transport = ScriptedTransport();
      transport.setMetadataJson(
        appUpdateReleasesManifestUri,
        '',
        statusCode: 403,
      );
      transport.setMetadataJson(
        appUpdateReleasesUri,
        '',
        statusCode: 403,
      );
      transport.setMetadataJson(appUpdatePreviewFallbackUri, previewJson());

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

    test('三个源都 403/404 时抛受限错误（不静默报已是最新）', () async {
      final transport = ScriptedTransport();
      transport.setMetadataJson(
        appUpdateReleasesManifestUri,
        '',
        statusCode: 403,
      );
      transport.setMetadataJson(
        appUpdateReleasesUri,
        '',
        statusCode: 429,
      );
      transport.setMetadataJson(
        appUpdatePreviewFallbackUri,
        '',
        statusCode: 404,
      );

      await expectLater(
        androidCatalog(transport).check(const AppVersion('1.0.0', 1)),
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

    test('三个源均非限流失败（404/500）时抛通用不可用错误', () async {
      final transport = ScriptedTransport();
      transport.setMetadataJson(
        appUpdateReleasesManifestUri,
        '',
        statusCode: 404,
      );
      transport.setMetadataJson(
        appUpdateReleasesUri,
        '',
        statusCode: 500,
      );
      transport.setMetadataJson(
        appUpdatePreviewFallbackUri,
        '',
        statusCode: 404,
      );

      await expectLater(
        androidCatalog(transport).check(const AppVersion('1.0.0', 1)),
        throwsUpdate('检查更新失败，更新服务暂时不可用，请稍后重试'),
      );
    });

    test('三个源均网络异常时给出网络提示', () async {
      final transport = ScriptedTransport();
      const network = AppUpdateTransportException(
        AppUpdateTransportErrorKind.network,
      );
      transport.setMetadataError(appUpdateReleasesManifestUri, network);
      transport.setMetadataError(appUpdateReleasesUri, network);
      transport.setMetadataError(appUpdatePreviewFallbackUri, network);

      await expectLater(
        androidCatalog(transport).check(const AppVersion('1.0.0', 1)),
        throwsUpdate('检查更新失败，请检查网络后重试'),
      );
    });

    test('清单网络失败、API 超时、preview 超时时给出超时提示', () async {
      final transport = ScriptedTransport();
      transport.setMetadataError(
        appUpdateReleasesManifestUri,
        const AppUpdateTransportException(AppUpdateTransportErrorKind.network),
      );
      transport.setMetadataError(
        appUpdateReleasesUri,
        const AppUpdateTransportException(AppUpdateTransportErrorKind.timeout),
      );
      transport.setMetadataError(
        appUpdatePreviewFallbackUri,
        const AppUpdateTransportException(AppUpdateTransportErrorKind.timeout),
      );

      await expectLater(
        androidCatalog(transport).check(const AppVersion('1.0.0', 1)),
        throwsUpdate('检查更新超时，请稍后重试'),
      );
    });

    test('清单协议错误不回退 API', () async {
      final transport = ScriptedTransport();
      transport.setMetadataError(
        appUpdateReleasesManifestUri,
        const AppUpdateTransportException(
          AppUpdateTransportErrorKind.invalidRedirect,
        ),
      );
      transport.setMetadataJson(appUpdateReleasesUri, manifestJson());

      await expectLater(
        androidCatalog(transport).check(const AppVersion('1.0.0', 1)),
        throwsUpdate('检查更新失败，请稍后重试'),
      );
      expect(transport.metadataCalls, <Uri>[appUpdateReleasesManifestUri]);
    });
  });
}
