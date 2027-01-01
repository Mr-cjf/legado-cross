/// 图文图片地址与离线固定层作用域的纯函数。
///
/// 缓存键规范：图片块 `src` 按章节 URL 解析为绝对 http(s) 地址，
/// 与阅读页既有 `_cacheableImageUri` 语义一致（data:/base64/非 http 返回 null）。
library;

import 'package:crypto/crypto.dart';
import 'dart:convert';

import '../../../core/parser/content_blocks.dart';

/// 解析出可走磁盘缓存的 http(s) 图片地址；其它形式返回 null。
///
/// 语义与阅读页 `image_reader_page.dart` 的 `_cacheableImageUri` 保持一致：
/// - 刻意不可用的图片块（[ContentBlock.intendedError]）返回 null；
/// - `src` 去除首尾空白后为空返回 null；
/// - `data:` 地址返回 null（内联数据，不落盘缓存）；
/// - `encoding == base64` 且无 scheme 的相对地址返回 null；
/// - 无 scheme 的相对地址按 [chapterUrl] 解析为绝对地址；
/// - 仅接受 http/https 且带 authority（host）的地址。
Uri? cacheableImageUri(ContentBlock block, String chapterUrl) {
  if (block.intendedError) return null;
  final src = block.src.trim();
  if (src.isEmpty) return null;
  final uri = Uri.tryParse(src);
  if (uri == null || uri.scheme.toLowerCase() == 'data') return null;
  if (block.encoding.trim().toLowerCase() == 'base64' && !uri.hasScheme) {
    return null;
  }
  final trimmedChapter = chapterUrl.trim();
  final base = trimmedChapter.isEmpty ? null : Uri.tryParse(trimmedChapter);
  final address = !uri.hasScheme && base != null ? base.resolveUri(uri) : uri;
  final scheme = address.scheme.toLowerCase();
  // 与阅读页一致，并额外要求 host 非空：`https://` 这类无主机地址不可缓存。
  if ((scheme == 'http' || scheme == 'https') &&
      address.hasAuthority &&
      address.host.isNotEmpty) {
    return address;
  }
  return null;
}

/// 书籍离线固定层作用域标识：`bookId` 的 SHA-256 十六进制串前 16 位。
///
/// 稳定（同一 bookId 始终同一结果）、不可逆（不暴露 bookId 原文），
/// 不同 bookId 之间相互隔离。空字符串也按原样参与哈希，不抛异常。
String bookHashOf(String bookId) {
  final digest = sha256.convert(utf8.encode(bookId)).toString();
  return digest.substring(0, 16);
}
