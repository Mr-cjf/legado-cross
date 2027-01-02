import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/app_update/app_update_catalog.dart';
import 'package:legado_cross/services/app_update/app_update_models.dart';
import 'package:legado_cross/services/app_update/app_update_transport.dart';

final String _sha = List<String>.filled(64, 'a').join();

class _FakeTransport implements AppUpdateTransport {
  _FakeTransport(this.manifest);

  final String manifest;
  final List<Uri> fetched = <Uri>[];

  @override
  Future<AppUpdateMetadataResult> fetchMetadata(Uri uri) async {
    fetched.add(uri);
    return AppUpdateMetadataResult(statusCode: 200, body: manifest);
  }

  @override
  Future<AppUpdateDownloadResponse> openDownload(Uri uri) =>
      throw UnimplementedError();

  @override
  Future<AppUpdateRangeResponse> openDownloadRange(
    Uri uri, {
    int start = 0,
    String? ifRange,
  }) => throw UnimplementedError();
}

Map<String, Object?> _androidAsset(String tag) => <String, Object?>{
  'name': 'legado-cross-android.apk',
  'state': 'uploaded',
  'size': 4096,
  'digest': 'sha256:$_sha',
  'browser_download_url':
      'https://github.com/Mr-cjf/legado-cross/releases/download/$tag/legado-cross-android.apk',
};

String _manifest({
  required String tag,
  String? body,
  bool includeAssets = true,
}) {
  final entry = <String, Object?>{
    'tag_name': tag,
    'name': tag,
    'draft': false,
    'assets': includeAssets ? <Object?>[_androidAsset(tag)] : const <Object?>[],
  };
  if (body != null) entry['body'] = body;
  return jsonEncode(<Object?>[entry]);
}

Future<AppRelease?> _check(
  String manifest, {
  AppUpdatePlatform platform = AppUpdatePlatform.android,
  AppVersion current = const AppVersion('1.0.0', 1),
}) {
  final catalog = AppUpdateCatalog(
    platform: platform,
    transport: _FakeTransport(manifest),
  );
  return catalog.check(current);
}

void main() {
  group('AppUpdateCatalog 传递更新说明', () {
    test('新格式 Release body：解析三级小节到 AppRelease.notes', () async {
      const body = '''
<!-- legado-cross-version: 1.1.0+46 -->

# 映想 1.1.0

## 本版更新

### 亮点

- 更新页一眼看清本版变化
- 下载更稳

### 更新内容

- feat: 新增更新说明解析
- feat: 更新说明持久化

### 修复

- 修复更新页空白
- 修复恢复后说明丢失

## 下载资产

- 不收录
''';
      final release = await _check(_manifest(tag: 'v1.1.0', body: body));
      expect(release, isNotNull);
      expect(release!.version, const AppVersion('1.1.0', 46));
      expect(release.tag, 'v1.1.0');
      expect(release.notes, isNotNull);
      expect(release.highlights, ['更新页一眼看清本版变化', '下载更稳']);
      expect(release.notes!.updates, ['feat: 新增更新说明解析', 'feat: 更新说明持久化']);
      expect(release.notes!.fixes, ['修复更新页空白', '修复恢复后说明丢失']);
      expect(release.changes, [
        'feat: 新增更新说明解析',
        'feat: 更新说明持久化',
        '修复更新页空白',
        '修复恢复后说明丢失',
      ]);
    });

    test('旧清单（旧格式 body）回退：条目归入更新内容', () async {
      const body = '''
<!-- legado-cross-version: 1.1.0+46 -->

# 映想 1.1.0

## 本版更新

- docs: 同步发布信息
* feat: 新增诊断日志

## 验证说明

- 不收录
''';
      final release = await _check(_manifest(tag: 'v1.1.0', body: body));
      expect(release, isNotNull);
      expect(release!.notes, isNotNull);
      expect(release.highlights, isEmpty);
      expect(release.notes!.updates, ['docs: 同步发布信息', 'feat: 新增诊断日志']);
      expect(release.notes!.fixes, isEmpty);
      expect(release.changes, ['docs: 同步发布信息', 'feat: 新增诊断日志']);
    });

    test('清单无 body 时 notes 为 null 且说明字段为空', () async {
      final release = await _check(_manifest(tag: 'v1.1.0'));
      expect(release, isNotNull);
      expect(release!.notes, isNull);
      expect(release.highlights, isEmpty);
      expect(release.changes, isEmpty);
    });

    test('body 无本版更新小节时 notes 为 null', () async {
      const body = '# 映想 1.1.0\n\n## 下载资产\n\n- 不收录\n';
      final release = await _check(_manifest(tag: 'v1.1.0', body: body));
      expect(release, isNotNull);
      expect(release!.notes, isNull);
      expect(release.highlights, isEmpty);
      expect(release.changes, isEmpty);
    });

    test('版本标记解析不变（标记优先于 tag）且 notes 正常解析', () async {
      const body = '''
<!-- legado-cross-version: 2.3.4+56 -->

## 本版更新

- 条目一
''';
      final release = await _check(_manifest(tag: 'v9.9.9', body: body));
      expect(release, isNotNull);
      expect(release!.version, const AppVersion('2.3.4', 56));
      expect(release.tag, 'v9.9.9');
      expect(release.changes, ['条目一']);
    });

    test('iOS 外链型发行同样携带 notes', () async {
      const body = '''
<!-- legado-cross-version: 1.1.0+2 -->

## 本版更新

### 亮点

- 外链发行也能看到亮点

### 更新内容

- 外链发行说明
''';
      final release = await _check(
        _manifest(tag: 'preview-abcdef0', body: body, includeAssets: false),
        platform: AppUpdatePlatform.ios,
      );
      expect(release, isNotNull);
      expect(release!.hasDownloadAsset, isFalse);
      expect(
        release.url.toString(),
        appUpdateReleasePageUrl('preview-abcdef0'),
      );
      expect(release.notes, isNotNull);
      expect(release.highlights, ['外链发行也能看到亮点']);
      expect(release.changes, ['外链发行说明']);
    });

    test('iOS 外链型发行无 body 时 notes 为 null', () async {
      final release = await _check(
        _manifest(
          tag: 'preview-abcdef0',
          body: '<!-- legado-cross-version: 1.1.0+2 -->\n\n# 映想 1.1.0\n',
          includeAssets: false,
        ),
        platform: AppUpdatePlatform.ios,
      );
      expect(release, isNotNull);
      expect(release!.notes, isNull);
      expect(release.highlights, isEmpty);
      expect(release.changes, isEmpty);
    });

    test('无新版本时返回 null（说明字段不影响版本判定）', () async {
      const body =
          '<!-- legado-cross-version: 1.0.0+1 -->\n\n## 本版更新\n\n- 同版本\n';
      final release = await _check(_manifest(tag: 'v1.0.0', body: body));
      expect(release, isNull);
    });

    test('主源为静态清单（notes 解析不改变取值源顺序）', () async {
      final transport = _FakeTransport(
        _manifest(tag: 'v1.1.0', body: '## 本版更新\n\n- 条目一\n'),
      );
      final catalog = AppUpdateCatalog(
        platform: AppUpdatePlatform.android,
        transport: transport,
      );
      await catalog.check(const AppVersion('1.0.0', 1));
      expect(transport.fetched, hasLength(1));
      expect(transport.fetched.single, appUpdateReleasesManifestUri);
    });
  });
}
