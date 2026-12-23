import 'dart:convert';

import '../json_reader.dart';
import '../models/book_source.dart';

/// 书源文本格式非法（非法 JSON、顶层结构不是对象/数组、数组元素不是对象等）。
class BookSourceFormatException implements FormatException {
  BookSourceFormatException(this.message, {this.source, this.offset});

  @override
  final String message;

  @override
  final Object? source;

  @override
  final int? offset;

  @override
  String toString() => 'BookSourceFormatException: $message';
}

/// 书源 JSON 编解码：单对象 / 数组文本 <-> BookSource。
class BookSourceCodec {
  const BookSourceCodec._();

  /// 从已解析的 JSON 对象构建书源模型。
  static BookSource decode(Map<String, dynamic> json) =>
      BookSource.fromJson(json);

  /// 书源模型 -> 可 JSON 编码的 Map。
  static Map<String, dynamic> encode(BookSource source) => source.toJson();

  /// 解析 JSON 文本并返回原始条目列表。
  ///
  /// - 顶层对象 -> 单元素列表；
  /// - 顶层数组 -> 原样返回（元素类型由调用方逐项校验）；
  /// - 其他结构或非法 JSON -> 抛出 [BookSourceFormatException]。
  static List<Object?> decodeRawList(String jsonText) {
    final Object? decoded;
    try {
      decoded = jsonDecode(jsonText);
    } on FormatException catch (error) {
      throw BookSourceFormatException(
        'JSON 解析失败：${error.message}',
        source: jsonText,
        offset: error.offset,
      );
    }
    if (decoded is Map<String, dynamic>) return <Object?>[decoded];
    if (decoded is List) return decoded;
    throw BookSourceFormatException(
      '顶层结构必须是书源对象（{...}）或书源数组（[{...}]），实际为 ${describeJsonType(decoded)}',
      source: jsonText,
    );
  }

  /// 解析单个原始条目为书源模型；非 JSON 对象时抛出 [BookSourceFormatException]。
  static BookSource decodeItem(Object? rawItem) {
    if (rawItem is! Map) {
      throw BookSourceFormatException(
        '书源必须是 JSON 对象，实际为 ${describeJsonType(rawItem)}',
      );
    }
    return BookSource.fromJson(Map<String, dynamic>.from(rawItem));
  }

  /// 解析 JSON 文本（单对象或数组）为书源列表；任一条目非法即抛出 [BookSourceFormatException]。
  static List<BookSource> decodeMany(String jsonText) {
    final rawItems = decodeRawList(jsonText);
    return <BookSource>[
      for (var i = 0; i < rawItems.length; i++)
        _decodeItemWithIndex(rawItems[i], i),
    ];
  }

  static BookSource _decodeItemWithIndex(Object? rawItem, int index) {
    if (rawItem is! Map) {
      throw BookSourceFormatException(
        '第 ${index + 1} 项必须是 JSON 对象，实际为 ${describeJsonType(rawItem)}',
      );
    }
    return BookSource.fromJson(Map<String, dynamic>.from(rawItem));
  }

  /// 导出书源数组 JSON 文本。
  static String encodeMany(Iterable<BookSource> sources, {bool pretty = true}) {
    final list = <Map<String, dynamic>>[
      for (final source in sources) source.toJson(),
    ];
    if (pretty) return const JsonEncoder.withIndent('  ').convert(list);
    return jsonEncode(list);
  }
}
