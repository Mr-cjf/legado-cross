/// 实际内容类型探测：依据响应证据区分文本 / 图片 / 音频 / 文件 / 视频，
/// 并明确「仅链接」与「证据不足」。
///
/// 口径：
/// - 不按书源类型或 URL 扩展名猜测类型；只依据字节签名、Content-Type 与
///   正文形态等实际证据判定；
/// - 只有链接（仅有 URL、未取得实际内容）时判定为 [MediaContentKind.link]，
///   不得当作可阅读或可播放内容；
/// - 证据不足时判定为 [MediaContentKind.unknown]，不写死类型；
/// - 当前已接入阅读的只有文本（文字排版）与图片（图文流）；音频、文件、视频
///   明确标记为未支持，不自动降级为文字阅读，也不声称可播放。
library;

import 'dart:convert';

/// 实际内容类型。
enum MediaContentKind {
  /// 可阅读文本（HTML / 纯文本 / JSON 文本等）。
  text,

  /// 图片内容。
  image,

  /// 音频内容。
  audio,

  /// 文件内容（PDF / EPUB / 压缩包等下载文件）。
  file,

  /// 视频内容。
  video,

  /// 仅有链接，未取得实际内容；不是可阅读/可播放内容。
  link,

  /// 证据不足，无法判定；不猜测。
  unknown,
}

/// 当前实现对该内容类型的支持状态。
enum MediaSupportState {
  /// 已接入阅读路径（文本 / 图片）。
  supported,

  /// 明确未接入（音频 / 文件 / 视频 / 仅链接）。
  unsupported,

  /// 类型未知或证据不足，未做猜测。
  unknown,
}

/// 判定依据来源。
enum MediaEvidenceSource {
  /// 字节签名（魔数）。
  bytes,

  /// 响应 Content-Type。
  contentType,

  /// 响应正文形态。
  body,

  /// `data:` URI 内嵌 MIME。
  dataUri,

  /// 仅有 URL，没有实际内容证据。
  urlOnly,

  /// 没有任何证据。
  none,
}

/// 实际内容类型判定结果。
class MediaContentProbe {
  const MediaContentProbe({
    required this.kind,
    required this.evidenceSource,
    this.mimeType,
  });

  final MediaContentKind kind;
  final MediaEvidenceSource evidenceSource;

  /// 规范化后的 MIME（若有），例如 `image/png`。
  final String? mimeType;

  MediaSupportState get support => mediaSupportForKind(kind);

  bool get isReadable =>
      support == MediaSupportState.supported &&
      (kind == MediaContentKind.text || kind == MediaContentKind.image);

  /// 当前未接入任何播放能力：音频/视频即使被识别也不声称可播放。
  bool get isPlayable => false;

  bool get isLinkOnly => kind == MediaContentKind.link;
}

/// 按内容类型给出支持状态。
MediaSupportState mediaSupportForKind(MediaContentKind kind) => switch (kind) {
  MediaContentKind.text ||
  MediaContentKind.image => MediaSupportState.supported,
  MediaContentKind.audio ||
  MediaContentKind.file ||
  MediaContentKind.video ||
  MediaContentKind.link => MediaSupportState.unsupported,
  MediaContentKind.unknown => MediaSupportState.unknown,
};

/// 根据实际响应证据探测内容类型。
///
/// [url] 只在没有任何响应证据时作为「仅链接」依据（`data:` URI 除外），
/// 不按 URL 扩展名猜测类型；[bytes] 优先用于字节签名判定；[contentType]
/// 使用 MIME 判定；[body] 为响应文本，仅包含单个链接或链接结构时判为
/// [MediaContentKind.link]，不当作可读文本。
MediaContentProbe probeMediaContent({
  String? url,
  String? contentType,
  List<int>? bytes,
  String? body,
}) {
  final mime = _normalizeMime(contentType);
  final trimmedUrl = url?.trim() ?? '';
  var text = body;

  if (trimmedUrl.isNotEmpty) {
    final urlData = _probeDataUri(trimmedUrl);
    if (urlData != null) return urlData;
  }
  final bodyTrimmed = text?.trim() ?? '';
  if (bodyTrimmed.isNotEmpty) {
    final bodyData = _probeDataUri(bodyTrimmed);
    if (bodyData != null) return bodyData;
  }

  if (bytes != null && bytes.isNotEmpty) {
    final magicKind = _probeBytes(bytes);
    if (magicKind != null) {
      return MediaContentProbe(
        kind: magicKind,
        evidenceSource: MediaEvidenceSource.bytes,
        mimeType: mime,
      );
    }
    final decoded = _decodeTextBytes(bytes);
    if (decoded == null) {
      final mimeKind = mime == null ? null : _kindFromMime(mime);
      if (mimeKind != null) {
        return MediaContentProbe(
          kind: mimeKind,
          evidenceSource: MediaEvidenceSource.contentType,
          mimeType: mime,
        );
      }
      return const MediaContentProbe(
        kind: MediaContentKind.unknown,
        evidenceSource: MediaEvidenceSource.bytes,
      );
    }
    if (text == null || text.trim().isEmpty) text = decoded;
  }

  final trimmedText = text?.trim() ?? '';
  if (trimmedText.isNotEmpty) {
    if (_isSingleLink(trimmedText) || _jsonIsLinkStructure(trimmedText)) {
      return MediaContentProbe(
        kind: MediaContentKind.link,
        evidenceSource: MediaEvidenceSource.body,
        mimeType: mime,
      );
    }
  }

  if (mime != null) {
    final mimeKind = _kindFromMime(mime);
    if (mimeKind != null) {
      return MediaContentProbe(
        kind: mimeKind,
        evidenceSource: MediaEvidenceSource.contentType,
        mimeType: mime,
      );
    }
  }

  if (trimmedText.isNotEmpty) {
    if (_looksLikeText(trimmedText)) {
      return MediaContentProbe(
        kind: MediaContentKind.text,
        evidenceSource: MediaEvidenceSource.body,
        mimeType: mime,
      );
    }
    return MediaContentProbe(
      kind: MediaContentKind.unknown,
      evidenceSource: MediaEvidenceSource.body,
      mimeType: mime,
    );
  }

  if (trimmedUrl.isNotEmpty) {
    return MediaContentProbe(
      kind: MediaContentKind.link,
      evidenceSource: MediaEvidenceSource.urlOnly,
      mimeType: mime,
    );
  }

  return const MediaContentProbe(
    kind: MediaContentKind.unknown,
    evidenceSource: MediaEvidenceSource.none,
  );
}

String? _normalizeMime(String? raw) {
  final value = raw?.trim() ?? '';
  if (value.isEmpty) return null;
  final semicolon = value.indexOf(';');
  final mime = (semicolon >= 0 ? value.substring(0, semicolon) : value)
      .trim()
      .toLowerCase();
  return mime.isEmpty ? null : mime;
}

MediaContentKind? _kindFromMime(String mime) {
  if (mime.startsWith('image/')) return MediaContentKind.image;
  if (mime.startsWith('audio/')) return MediaContentKind.audio;
  if (mime.startsWith('video/')) return MediaContentKind.video;
  if (mime.startsWith('text/')) return MediaContentKind.text;
  switch (mime) {
    case 'application/xhtml+xml':
    case 'application/json':
    case 'application/ld+json':
    case 'application/xml':
    case 'application/rss+xml':
    case 'application/atom+xml':
    case 'application/x-ndjson':
      return MediaContentKind.text;
    case 'application/pdf':
    case 'application/epub+zip':
    case 'application/zip':
    case 'application/x-zip-compressed':
    case 'application/x-rar-compressed':
    case 'application/vnd.rar':
    case 'application/x-7z-compressed':
    case 'application/gzip':
    case 'application/x-gzip':
    case 'application/x-tar':
    case 'application/msword':
    case 'application/vnd.ms-excel':
    case 'application/vnd.ms-powerpoint':
    case 'application/vnd.android.package-archive':
    case 'application/java-archive':
      return MediaContentKind.file;
  }
  if (mime.startsWith('application/vnd.openxmlformats-officedocument.')) {
    return MediaContentKind.file;
  }
  // 未知 MIME（含 application/octet-stream）不猜测。
  return null;
}

MediaContentProbe? _probeDataUri(String value) {
  if (!value.toLowerCase().startsWith('data:')) return null;
  final comma = value.indexOf(',');
  if (comma < 0) return null;
  final header = value.substring(5, comma);
  final headerMime = header.split(';').first.trim().toLowerCase();
  final effectiveMime = headerMime.isEmpty ? 'text/plain' : headerMime;
  final kind = _kindFromMime(effectiveMime);
  return MediaContentProbe(
    kind: kind ?? MediaContentKind.unknown,
    evidenceSource: MediaEvidenceSource.dataUri,
    mimeType: effectiveMime,
  );
}

MediaContentKind? _probeBytes(List<int> bytes) {
  // 图片。
  if (_startsWithBytes(bytes, const <int>[
    0x89,
    0x50,
    0x4E,
    0x47,
    0x0D,
    0x0A,
    0x1A,
    0x0A,
  ])) {
    return MediaContentKind.image;
  }
  if (_startsWithBytes(bytes, const <int>[0xFF, 0xD8, 0xFF])) {
    return MediaContentKind.image;
  }
  if (_startsWithAscii(bytes, 'GIF87a') || _startsWithAscii(bytes, 'GIF89a')) {
    return MediaContentKind.image;
  }
  if (bytes.length >= 12 &&
      _startsWithAscii(bytes, 'RIFF') &&
      _matchesAscii(bytes, 8, 'WEBP')) {
    return MediaContentKind.image;
  }
  if (bytes.length >= 14 && _startsWithAscii(bytes, 'BM')) {
    return MediaContentKind.image;
  }

  // 音频。
  if (_startsWithAscii(bytes, 'ID3')) return MediaContentKind.audio;
  if (bytes.length >= 2 &&
      bytes[0] == 0xFF &&
      (bytes[1] & 0xE0) == 0xE0 &&
      (bytes[1] & 0x06) != 0) {
    return MediaContentKind.audio;
  }
  if (bytes.length >= 2 &&
      bytes[0] == 0xFF &&
      (bytes[1] & 0xF0) == 0xF0 &&
      (bytes[1] & 0x06) == 0) {
    return MediaContentKind.audio;
  }
  if (bytes.length >= 12 &&
      _startsWithAscii(bytes, 'RIFF') &&
      _matchesAscii(bytes, 8, 'WAVE')) {
    return MediaContentKind.audio;
  }
  if (_startsWithAscii(bytes, 'OggS')) return MediaContentKind.audio;
  if (_startsWithAscii(bytes, 'fLaC')) return MediaContentKind.audio;

  // 视频。
  if (bytes.length >= 12 &&
      _startsWithAscii(bytes, 'RIFF') &&
      _matchesAscii(bytes, 8, 'AVI ')) {
    return MediaContentKind.video;
  }
  if (_startsWithAscii(bytes, 'FLV')) return MediaContentKind.video;
  if (_startsWithBytes(bytes, const <int>[0x1A, 0x45, 0xDF, 0xA3])) {
    return MediaContentKind.video;
  }
  if (bytes.length >= 12 && _matchesAscii(bytes, 4, 'ftyp')) {
    final brand = String.fromCharCodes(bytes.sublist(8, 12));
    if (const <String>{'M4A ', 'M4B ', 'F4A ', 'F4B '}.contains(brand)) {
      return MediaContentKind.audio;
    }
    if (const <String>{
      'isom',
      'iso2',
      'iso3',
      'iso4',
      'iso5',
      'iso6',
      'mp41',
      'mp42',
      'avc1',
      'M4V ',
      'qt  ',
      '3gp4',
      '3gp5',
      '3g2a',
    }.contains(brand)) {
      return MediaContentKind.video;
    }
    // 未识别的 ISO BMFF 品牌不猜测。
    return null;
  }

  // 文件。
  if (_startsWithAscii(bytes, '%PDF')) return MediaContentKind.file;
  if (_startsWithBytes(bytes, const <int>[0x50, 0x4B, 0x03, 0x04]) ||
      _startsWithBytes(bytes, const <int>[0x50, 0x4B, 0x05, 0x06]) ||
      _startsWithBytes(bytes, const <int>[0x50, 0x4B, 0x07, 0x08])) {
    return MediaContentKind.file;
  }
  if (_startsWithAscii(bytes, 'Rar!')) return MediaContentKind.file;
  if (_startsWithBytes(bytes, const <int>[
    0x37,
    0x7A,
    0xBC,
    0xAF,
    0x27,
    0x1C,
  ])) {
    return MediaContentKind.file;
  }
  if (_startsWithBytes(bytes, const <int>[0x1F, 0x8B])) {
    return MediaContentKind.file;
  }
  return null;
}

bool _startsWithBytes(List<int> bytes, List<int> prefix) {
  if (bytes.length < prefix.length) return false;
  for (var i = 0; i < prefix.length; i++) {
    if (bytes[i] != prefix[i]) return false;
  }
  return true;
}

bool _startsWithAscii(List<int> bytes, String text) =>
    _matchesAscii(bytes, 0, text);

bool _matchesAscii(List<int> bytes, int offset, String text) {
  if (offset < 0 || bytes.length < offset + text.length) return false;
  for (var i = 0; i < text.length; i++) {
    if (bytes[offset + i] != text.codeUnitAt(i)) return false;
  }
  return true;
}

String? _decodeTextBytes(List<int> bytes) {
  try {
    final decoded = utf8.decode(bytes, allowMalformed: false);
    return _looksLikeText(decoded) ? decoded : null;
  } on FormatException {
    return null;
  }
}

bool _looksLikeText(String text) {
  if (text.isEmpty) return false;
  for (final unit in text.codeUnits) {
    if (unit == 0x7F) return false;
    if (unit < 0x20 && unit != 0x09 && unit != 0x0A && unit != 0x0D) {
      return false;
    }
  }
  return true;
}

const Set<String> _linkSchemes = <String>{
  'http',
  'https',
  'ftp',
  'ftps',
  'magnet',
  'thunder',
  'ed2k',
  'file',
};

final RegExp _singleLinkPattern = RegExp(r'^([a-zA-Z][a-zA-Z0-9+.-]*):\S+$');

bool _isSingleLink(String value) {
  final trimmed = value.trim();
  final match = _singleLinkPattern.firstMatch(trimmed);
  if (match == null) return false;
  final scheme = match.group(1)!.toLowerCase();
  if (!_linkSchemes.contains(scheme)) return false;
  if (scheme == 'http' ||
      scheme == 'https' ||
      scheme == 'ftp' ||
      scheme == 'ftps') {
    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.host.isEmpty) return false;
  }
  return true;
}

bool _jsonIsLinkStructure(String value) {
  final first = value[0];
  if (first != '{' && first != '[' && first != '"') return false;
  if (value.length > 65536) return false;
  final Object? decoded;
  try {
    decoded = jsonDecode(value);
  } on FormatException {
    return false;
  }
  return _isLinkJsonValue(decoded);
}

bool _isLinkJsonValue(Object? value) {
  if (value is String) return _isSingleLink(value);
  if (value is List) {
    return value.isNotEmpty && value.every(_isLinkJsonValue);
  }
  if (value is Map) {
    if (value.isEmpty) return false;
    for (final item in value.values) {
      if (!_isLinkJsonValue(item)) return false;
    }
    return true;
  }
  return false;
}
