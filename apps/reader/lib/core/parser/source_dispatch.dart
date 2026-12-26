/// 书源类型（`bookSourceType`）到阅读形态的分派规则（交接稿口径）。
///
/// 0 文本 / 1 音频 / 2 图片 / 3 文件 / 4 视频：仅 `2`（图片，图库漫画）走
/// 图文流 `ImageReaderPage`，其余全部走文字排版。
library;

import '../models/book_source.dart';

/// `bookSourceType` 中「图片」类型的取值（Legado 规范 0–4）。
const int bookSourceTypeImage = 2;

/// 阅读内容形态。
enum SourceReadingKind {
  /// 文字排版（`bookSourceType` 非 2，以及未知/越界值）。
  text,

  /// 图库漫画图文流（`bookSourceType == 2`）。
  image,
}

/// 按 `bookSourceType` 数值分派阅读形态。
SourceReadingKind readingKindForType(int bookSourceType) =>
    bookSourceType == bookSourceTypeImage
    ? SourceReadingKind.image
    : SourceReadingKind.text;

/// 按书源的 `bookSourceType` 字段分派阅读形态。
SourceReadingKind readingKindOf(BookSource source) =>
    readingKindForType(source.bookSourceType);
