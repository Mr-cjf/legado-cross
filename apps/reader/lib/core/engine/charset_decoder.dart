import 'dart:convert';
import 'dart:typed_data';

import 'package:charset/charset.dart';

/// 响应体字符集检测与解码（纯 Dart，支持 UTF-8 / GBK / GB2312 / Big5 等）。
class CharsetDecoder {
  CharsetDecoder._();

  static final RegExp _charsetParam = RegExp(
    r'''charset\s*=\s*["']?\s*([a-zA-Z0-9_\-]+)''',
    caseSensitive: false,
  );

  /// 按以下优先级决定字符集：
  /// 显式 [explicitCharset] > 响应头 Content-Type 的 charset >
  /// BOM > HTML `<meta charset>` > 默认 UTF-8。
  static CharsetDecodeResult decode(
    Uint8List bytes, {
    String? explicitCharset,
    String? contentType,
  }) {
    final name =
        _normalize(explicitCharset) ??
        _normalize(_fromContentType(contentType)) ??
        _fromBom(bytes) ??
        _fromMeta(bytes) ??
        'utf-8';
    final text = _decodeWith(bytes, name);
    if (text != null) {
      return CharsetDecodeResult(text: text, charset: name);
    }
    // 未知或解码失败的字符集：回退 UTF-8（允许非法字节）
    return CharsetDecodeResult(
      text: utf8.decode(bytes, allowMalformed: true),
      charset: 'utf-8',
    );
  }

  static String? _normalize(String? name) {
    if (name == null) return null;
    final trimmed = name.trim().toLowerCase();
    return trimmed.isEmpty ? null : trimmed;
  }

  static String? _fromContentType(String? contentType) {
    if (contentType == null) return null;
    final m = _charsetParam.firstMatch(contentType);
    return m?.group(1);
  }

  static String? _fromBom(List<int> bytes) {
    if (bytes.length >= 3 &&
        bytes[0] == 0xEF &&
        bytes[1] == 0xBB &&
        bytes[2] == 0xBF) {
      return 'utf-8';
    }
    if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
      return 'utf-16le';
    }
    if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
      return 'utf-16be';
    }
    return null;
  }

  static String? _fromMeta(List<int> bytes) {
    final headLength = bytes.length < 4096 ? bytes.length : 4096;
    final head = latin1.decode(
      bytes.sublist(0, headLength),
      allowInvalid: true,
    );
    final meta = RegExp(
      r'''<meta[^>]+charset\s*=\s*["']?\s*([a-zA-Z0-9_\-]+)''',
      caseSensitive: false,
    ).firstMatch(head);
    return meta?.group(1);
  }

  static String? _decodeWith(Uint8List bytes, String name) {
    var data = bytes;
    if (name == 'utf-8' && bytes.length >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF) {
      data = Uint8List.sublistView(bytes, 3);
    }
    try {
      if (name == 'utf-8' || name == 'utf8') {
        return utf8.decode(data, allowMalformed: true);
      }
      if (name == 'ascii' || name == 'us-ascii') {
        return ascii.decode(data, allowInvalid: true);
      }
      if (name == 'latin1' || name == 'iso-8859-1' || name == 'iso8859-1') {
        return latin1.decode(data, allowInvalid: true);
      }
      final encoding = Charset.getByName(name);
      if (encoding == null) return null;
      return encoding.decode(data);
    } catch (_) {
      return null;
    }
  }
}

/// 字符集解码结果。
class CharsetDecodeResult {
  const CharsetDecodeResult({required this.text, required this.charset});

  final String text;
  final String charset;
}
