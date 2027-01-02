/// GitHub Releases 发行发现与校验（静态清单主源 + API + preview.json 回退）。
///
/// 仅接受官方仓库 `Mr-cjf/legado-cross` 的公开 release 元数据；所有相对
/// 当前版本更高的发行版都必须具备本平台资产与可验证的 SHA-256。
library;

import 'dart:convert';

import 'app_update_models.dart';
import 'app_update_transport.dart';

// 版本标记必须独占一行（仅允许行首/行尾空白），避免正文中偶然出现的
// 标记片段被误当作版本声明。
final RegExp _markerPattern = RegExp(
  r'^[ \t]*<!--[ \t]*legado-cross-version:[ \t]*([0-9]{1,9})\.([0-9]{1,9})\.([0-9]{1,9})(?:\+([0-9]{1,9}))?[ \t]*-->[ \t\r]*$',
  multiLine: true,
);
final RegExp _markerPrefixPattern = RegExp(r'<!--\s*legado-cross-version\s*:');
final RegExp _tagVersionPattern = RegExp(
  r'^v?([0-9]{1,9})\.([0-9]{1,9})\.([0-9]{1,9})(?:\+([0-9]{1,9}))?$',
);
final RegExp _titleVersionPattern = RegExp(
  r'^\s*(?:legado-cross\s+v?|v)([0-9]{1,9})\.([0-9]{1,9})\.([0-9]{1,9})(?:\+([0-9]{1,9}))?(?![\d.])',
  caseSensitive: false,
);
final RegExp _triplePattern = RegExp(
  r'^([0-9]{1,9})\.([0-9]{1,9})\.([0-9]{1,9})$',
);
final RegExp _digestPattern = RegExp(r'^sha256:([0-9a-fA-F]{64})$');
final RegExp _sumsLinePattern = RegExp(r'^([0-9a-fA-F]{64})\s+\*?(.+)$');

/// 旧版预览发行（无版本标记、无版本号标签）的固定映射版本。
const String _legacyPreviewTag = 'preview-2594e5c';
const _Triple _legacyPreviewTriple = _Triple(1, 0, 0);
const int _legacyPreviewBuild = 1;

final class _Triple implements Comparable<_Triple> {
  const _Triple(this.major, this.minor, this.patch);

  final int major;
  final int minor;
  final int patch;

  static _Triple? tryParse(String text) {
    final match = _triplePattern.firstMatch(text);
    if (match == null) return null;
    final major = int.tryParse(match.group(1)!);
    final minor = int.tryParse(match.group(2)!);
    final patch = int.tryParse(match.group(3)!);
    if (major == null || minor == null || patch == null) return null;
    return _Triple(major, minor, patch);
  }

  @override
  int compareTo(_Triple other) {
    if (major != other.major) return major.compareTo(other.major);
    if (minor != other.minor) return minor.compareTo(other.minor);
    return patch.compareTo(other.patch);
  }

  @override
  String toString() => '$major.$minor.$patch';
}

final class _ReleaseVersion {
  const _ReleaseVersion(this.triple, this.build);

  final _Triple triple;
  final int? build;

  String get canonical => triple.toString();

  int compareTo(_ReleaseVersion other) {
    final cmp = triple.compareTo(other.triple);
    if (cmp != 0) return cmp;
    if (build != null && other.build != null) {
      return build!.compareTo(other.build!);
    }
    return 0;
  }
}

final class _GithubAsset {
  const _GithubAsset({
    required this.name,
    required this.state,
    required this.size,
    required this.digest,
    required this.browserDownloadUrl,
  });

  final String name;
  final Object? state;
  final Object? size;
  final Object? digest;
  final Object? browserDownloadUrl;
}

final class _GithubRelease {
  const _GithubRelease({
    required this.tag,
    required this.name,
    required this.body,
    required this.draft,
    required this.assets,
  });

  final String tag;
  final String name;
  final String body;
  final bool draft;
  final List<_GithubAsset> assets;

  factory _GithubRelease.fromJson(Map<Object?, Object?> json) {
    const formatError = AppUpdateException('更新信息格式错误');
    final tag = json['tag_name'];
    if (tag is! String || tag.isEmpty) throw formatError;
    final nameRaw = json['name'];
    if (nameRaw != null && nameRaw is! String) throw formatError;
    final bodyRaw = json['body'];
    if (bodyRaw != null && bodyRaw is! String) throw formatError;
    final draftRaw = json['draft'];
    if (draftRaw != null && draftRaw is! bool) throw formatError;
    final assetsRaw = json['assets'];
    if (assetsRaw != null && assetsRaw is! List) throw formatError;
    final assets = <_GithubAsset>[];
    for (final entry in (assetsRaw as List?) ?? const <Object?>[]) {
      if (entry is! Map) throw formatError;
      final assetName = entry['name'];
      if (assetName is! String) throw formatError;
      assets.add(
        _GithubAsset(
          name: assetName,
          state: entry['state'],
          size: entry['size'],
          digest: entry['digest'],
          browserDownloadUrl: entry['browser_download_url'],
        ),
      );
    }
    return _GithubRelease(
      tag: tag,
      name: nameRaw is String ? nameRaw : '',
      body: bodyRaw is String ? bodyRaw : '',
      draft: draftRaw == true,
      assets: assets,
    );
  }
}

final class _ReleaseCandidate {
  const _ReleaseCandidate(this.release, this.version);

  final _GithubRelease release;
  final _ReleaseVersion version;
}

/// 元数据源失败原因；用于在所有源都不可用时给出准确提示。
enum _SourceFailureKind {
  /// 403/429 限流或配额受限。
  limited,

  /// 网络不可达。
  network,

  /// 请求超时。
  timeout,

  /// 其他非 200 状态码（404/5xx 等）。
  unavailable,
}

/// 一次元数据获取的结果：响应体与是否来自最后回退源（preview.json）。
final class _ReleasesBody {
  const _ReleasesBody(this.body, {required this.lastResort});

  final String body;

  /// 是否来自最后回退源（`updates/preview.json`，内容可能陈旧）。
  final bool lastResort;
}

_ReleaseVersion? _versionFromMatch(RegExpMatch match) {
  final major = int.tryParse(match.group(1)!);
  final minor = int.tryParse(match.group(2)!);
  final patch = int.tryParse(match.group(3)!);
  if (major == null || minor == null || patch == null) return null;
  final buildText = match.group(4);
  int? build;
  if (buildText != null) {
    build = int.tryParse(buildText);
    if (build == null || build <= 0) return null;
  }
  return _ReleaseVersion(_Triple(major, minor, patch), build);
}

_ReleaseVersion? _resolveVersion(_GithubRelease release) {
  final body = release.body;
  if (_markerPrefixPattern.hasMatch(body)) {
    final match = _markerPattern.firstMatch(body);
    final version = match == null ? null : _versionFromMatch(match);
    if (version == null) {
      throw const AppUpdateException('更新信息格式错误');
    }
    return version;
  }
  final tagMatch = _tagVersionPattern.firstMatch(release.tag);
  if (tagMatch != null) {
    final version = _versionFromMatch(tagMatch);
    if (version != null) return version;
  }
  if (release.tag == _legacyPreviewTag) {
    return const _ReleaseVersion(_legacyPreviewTriple, _legacyPreviewBuild);
  }
  final titleMatch = _titleVersionPattern.firstMatch(release.name);
  if (titleMatch != null) {
    final version = _versionFromMatch(titleMatch);
    if (version != null) return version;
  }
  return null;
}

/// 发行发现与校验。每次 [check] 按顺序读取元数据源：仓库静态清单
/// `updates/releases.json`（主源，不消耗 GitHub API 额度）→ GitHub Releases
/// API → `updates/preview.json` 只读回退。
final class AppUpdateCatalog {
  AppUpdateCatalog({required this.platform, required this.transport});

  final AppUpdatePlatform platform;
  final AppUpdateTransport transport;

  /// 检查是否有高于 [current] 的官方发行版。
  ///
  /// - 无更新（或元数据为空）返回 `null`；
  /// - 解析/验证错误抛 [AppUpdateException]（不被回退吞掉）；
  /// - 全部元数据源都不可用（403/429、超时、网络失败等）时抛
  ///   [AppUpdateException]（`code` 为 [appUpdateServiceLimitedCode] 表示更新
  ///   服务暂时受限），不返回 `null`，避免误报「已是最新」；
  /// - 仅最后回退源（`updates/preview.json`，内容可能陈旧）可用且判定无更新时
  ///   同样抛受限错误：回退源只用于发现新版本，不用于确认已是最新。
  Future<AppRelease?> check(AppVersion current) async {
    final currentTriple = _parseCurrent(current);
    if (currentTriple == null) {
      throw const AppUpdateException('当前版本信息无效');
    }
    final fetched = await _fetchReleasesBody();
    final release = await _selectRelease(fetched.body, current);
    if (release == null && fetched.lastResort) {
      throw const AppUpdateException(
        '更新服务暂时受限，请稍后重试',
        code: appUpdateServiceLimitedCode,
      );
    }
    return release;
  }

  _Triple? _parseCurrent(AppVersion current) {
    final build = current.build;
    if (build != null && build < 0) return null;
    return _Triple.tryParse(current.version);
  }

  Future<_ReleasesBody> _fetchReleasesBody() async {
    final failures = <_SourceFailureKind>[];
    // 1) 仓库静态清单：发布流程自动维护，raw.githubusercontent.com 不消耗
    //    GitHub API 匿名额度，是主源。
    final manifest = await _fetchSource(
      appUpdateReleasesManifestUri,
      failures,
      skipEmptyList: true,
    );
    if (manifest != null) return _ReleasesBody(manifest, lastResort: false);
    // 2) GitHub Releases API：静态清单不可用时保留为第二源。
    final api = await _fetchSource(appUpdateReleasesUri, failures);
    if (api != null) return _ReleasesBody(api, lastResort: false);
    // 3) preview.json 只读回退：仅用于发现新版本，不用于确认已是最新。
    final preview = await _fetchSource(
      appUpdatePreviewFallbackUri,
      failures,
    );
    if (preview != null) return _ReleasesBody(preview, lastResort: true);
    throw _sourceUnavailable(failures);
  }

  /// 读取单个元数据源：成功（200 且有可用内容）返回响应体，否则记录失败原因
  /// 并返回 `null`，由调用方继续尝试下一个源。
  ///
  /// 重定向/协议/超限属于数据或协议问题，不回退也不吞掉。
  Future<String?> _fetchSource(
    Uri uri,
    List<_SourceFailureKind> failures, {
    bool skipEmptyList = false,
  }) async {
    final AppUpdateMetadataResult result;
    try {
      result = await transport.fetchMetadata(uri);
    } on AppUpdateTransportException catch (error) {
      if (error.kind == AppUpdateTransportErrorKind.network) {
        failures.add(_SourceFailureKind.network);
        return null;
      }
      if (error.kind == AppUpdateTransportErrorKind.timeout) {
        failures.add(_SourceFailureKind.timeout);
        return null;
      }
      // 重定向/协议/超限属于数据或协议问题，不回退也不吞掉。
      throw const AppUpdateException('检查更新失败，请稍后重试');
    } on AppUpdateException {
      rethrow;
    } catch (_) {
      failures.add(_SourceFailureKind.network);
      return null;
    }
    if (result.statusCode == 200) {
      if (skipEmptyList && _isEmptyReleaseList(result.body)) {
        // 空清单（发布流程尚未写入）不算有效数据，继续尝试下一个源。
        failures.add(_SourceFailureKind.unavailable);
        return null;
      }
      return result.body;
    }
    if (result.statusCode == 403 || result.statusCode == 429) {
      failures.add(_SourceFailureKind.limited);
      return null;
    }
    failures.add(_SourceFailureKind.unavailable);
    return null;
  }

  /// 响应体是否为合法 JSON 空数组（`[]`）；格式错误按非空处理（交给解析报错）。
  bool _isEmptyReleaseList(String body) {
    try {
      final decoded = jsonDecode(body);
      return decoded is List && decoded.isEmpty;
    } on FormatException {
      return false;
    }
  }

  /// 全部元数据源都不可用时的中文错误：只要出现过 403/429 即视为「更新服务
  /// 暂时受限」，其余按最后一次失败原因给出网络/超时/不可用提示。
  AppUpdateException _sourceUnavailable(List<_SourceFailureKind> failures) {
    if (failures.contains(_SourceFailureKind.limited)) {
      return const AppUpdateException(
        '更新服务暂时受限，请稍后重试',
        code: appUpdateServiceLimitedCode,
      );
    }
    final last = failures.isEmpty
        ? _SourceFailureKind.unavailable
        : failures.last;
    switch (last) {
      case _SourceFailureKind.network:
        return const AppUpdateException('检查更新失败，请检查网络后重试');
      case _SourceFailureKind.timeout:
        return const AppUpdateException('检查更新超时，请稍后重试');
      case _SourceFailureKind.limited:
        return const AppUpdateException(
          '更新服务暂时受限，请稍后重试',
          code: appUpdateServiceLimitedCode,
        );
      case _SourceFailureKind.unavailable:
        return const AppUpdateException('检查更新失败，更新服务暂时不可用，请稍后重试');
    }
  }

  Future<AppRelease?> _selectRelease(
    String body,
    AppVersion current,
  ) async {
    final Object? decoded;
    try {
      decoded = jsonDecode(body);
    } on FormatException {
      throw const AppUpdateException('更新信息格式错误');
    }
    if (decoded is! List) {
      throw const AppUpdateException('更新信息格式错误');
    }
    if (decoded.isEmpty) return null;
    final candidates = <_ReleaseCandidate>[];
    for (final item in decoded) {
      if (item is! Map) {
        throw const AppUpdateException('更新信息格式错误');
      }
      final release = _GithubRelease.fromJson(item.cast<Object?, Object?>());
      if (release.draft) continue;
      final version = _resolveVersion(release);
      if (version == null) continue;
      candidates.add(_ReleaseCandidate(release, version));
    }
    if (candidates.isEmpty) {
      throw const AppUpdateException('无法识别发布版本信息');
    }
    var best = candidates.first;
    for (final candidate in candidates.skip(1)) {
      if (candidate.version.compareTo(best.version) > 0) {
        best = candidate;
      }
    }
    if (!_isNewerThanCurrent(best.version, current)) {
      return null;
    }
    return _buildRelease(best);
  }

  bool _isNewerThanCurrent(_ReleaseVersion candidate, AppVersion current) {
    // 复用公共版本比较契约：Android 维持 build 递增，其余平台 semver+build。
    return isAppUpdateNewer(
      platform: platform,
      candidate: AppVersion(candidate.canonical, candidate.build),
      current: current,
    );
  }

  Future<AppRelease> _buildRelease(_ReleaseCandidate candidate) async {
    final release = candidate.release;
    final version = candidate.version;
    final tag = release.tag;
    final notes = AppReleaseNotes.tryParseBody(release.body);
    if (!isValidAppReleaseTag(tag)) {
      throw const AppUpdateException('新版本标签信息无效');
    }
    final assetName = platform.assetName;
    if (assetName == null) {
      return _buildExternalRelease(candidate, notes);
    }
    final label = platform.assetLabel!;
    final matches = release.assets
        .where((asset) => asset.name == assetName)
        .toList();
    if (matches.isEmpty) {
      throw AppUpdateException('新版本缺少 $label');
    }
    if (matches.length != 1) {
      throw const AppUpdateException('新版本资产信息无效');
    }
    final asset = matches.single;
    final size = _validatedAssetSize(
      asset,
      tag,
      assetName,
      appUpdateMaxAssetSizeBytes,
    );
    final digest = asset.digest;
    final String sha256;
    if (digest == null || (digest is String && digest.isEmpty)) {
      sha256 = await _sha256FromSums(release, tag, assetName);
    } else if (digest is String) {
      final match = _digestPattern.firstMatch(digest);
      if (match == null) {
        throw const AppUpdateException('新版本资产校验信息无效');
      }
      sha256 = match.group(1)!.toLowerCase();
    } else {
      throw const AppUpdateException('新版本资产校验信息无效');
    }
    return AppRelease(
      version: AppVersion(version.canonical, version.build),
      tag: tag,
      url: Uri.parse(appUpdateAssetUrl(tag, assetName)),
      sizeBytes: size,
      sha256: sha256,
      notes: notes,
    );
  }

  /// iOS：发布页外链发行，仅要求发布体版本标记 + 官方预览 tag
  /// （`preview-<7 位小写十六进制>`），不要求任何应用内资产。
  AppRelease _buildExternalRelease(
    _ReleaseCandidate candidate,
    AppReleaseNotes? notes,
  ) {
    final release = candidate.release;
    final tag = release.tag;
    if (!isValidAppPreviewTag(tag)) {
      throw const AppUpdateException('新版本标签信息无效');
    }
    if (!_markerPattern.hasMatch(release.body)) {
      throw const AppUpdateException('新版本缺少版本标记');
    }
    return AppRelease.externalReleasePage(
      version: AppVersion(candidate.version.canonical, candidate.version.build),
      tag: tag,
      notes: notes,
    );
  }

  int _validatedAssetSize(
    _GithubAsset asset,
    String tag,
    String assetName,
    int maxBytes,
  ) {
    final state = asset.state;
    if (state is! String || state != 'uploaded') {
      throw const AppUpdateException('新版本资产尚未上传完成');
    }
    final size = asset.size;
    if (size is! int || size <= 0 || size > maxBytes) {
      throw const AppUpdateException('新版本资产信息无效');
    }
    final url = asset.browserDownloadUrl;
    if (url is! String) {
      throw const AppUpdateException('新版本资产下载地址无效');
    }
    final uri = Uri.tryParse(url);
    if (uri == null || !isOfficialAppUpdateAssetUri(uri, tag, assetName)) {
      throw const AppUpdateException('新版本资产下载地址无效');
    }
    return size;
  }

  Future<String> _sha256FromSums(
    _GithubRelease release,
    String tag,
    String assetName,
  ) async {
    final matches = release.assets
        .where((asset) => asset.name == appUpdateSumsAssetName)
        .toList();
    if (matches.isEmpty) {
      throw const AppUpdateException('新版本缺少安装包校验信息');
    }
    if (matches.length != 1) {
      throw const AppUpdateException('新版本资产校验信息无效');
    }
    final sumsAsset = matches.single;
    _validatedAssetSize(
      sumsAsset,
      tag,
      appUpdateSumsAssetName,
      appUpdateMaxSumsSizeBytes,
    );
    final sumsUri = Uri.parse(appUpdateAssetUrl(tag, appUpdateSumsAssetName));

    AppUpdateMetadataResult result;
    try {
      result = await transport.fetchMetadata(sumsUri);
    } on AppUpdateTransportException {
      throw const AppUpdateException('无法获取新版本安装包校验信息');
    } on AppUpdateException {
      rethrow;
    } catch (_) {
      throw const AppUpdateException('无法获取新版本安装包校验信息');
    }
    if (result.statusCode != 200) {
      throw const AppUpdateException('无法获取新版本安装包校验信息');
    }
    final text = result.body;
    if (text.length > appUpdateMaxSumsSizeBytes) {
      throw const AppUpdateException('新版本资产校验信息无效');
    }
    String? found;
    for (final rawLine in text.split('\n')) {
      final line = rawLine.endsWith('\r')
          ? rawLine.substring(0, rawLine.length - 1)
          : rawLine;
      if (line.trim().isEmpty) continue;
      final match = _sumsLinePattern.firstMatch(line);
      if (match == null) continue;
      if (match.group(2) != assetName) continue;
      if (found != null) {
        throw const AppUpdateException('新版本资产校验信息无效');
      }
      found = match.group(1)!.toLowerCase();
    }
    if (found == null) {
      throw const AppUpdateException('新版本缺少安装包校验信息');
    }
    return found;
  }
}
