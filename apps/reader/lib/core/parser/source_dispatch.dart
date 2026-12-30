/// 书源类型（`bookSourceType`）到阅读形态与实际内容类型的分派规则。
///
/// 书源声明类型编码（Legado 规范 0–4）：
/// 0 文本 / 1 音频 / 2 图片 / 3 文件 / 4 视频。
/// 当前仅文本（0）与图片（2）已接入阅读路径（文字排版与图文流）；音频（1）、
/// 文件（3）、视频（4）尚未接入，必须明确标记为未支持，不得回退为文字阅读，
/// 也不得把链接直接视为可阅读/可播放内容。
///
/// 实际内容类型由 [probeMediaContent] 依据响应证据判定（不按书源类型或 URL
/// 扩展名猜测），再经 [dispatchSourceResponse] / [dispatchSourceTypeWithProbe]
/// 与书源声明类型合并成分派结果。
library;

import '../models/book_source.dart';
import 'media_content_kind.dart';

export 'media_content_kind.dart';

/// `bookSourceType` 中「文本」类型的取值。
const int bookSourceTypeText = 0;

/// `bookSourceType` 中「音频」类型的取值（尚未接入）。
const int bookSourceTypeAudio = 1;

/// `bookSourceType` 中「图片」类型的取值（Legado 规范 0–4）。
const int bookSourceTypeImage = 2;

/// `bookSourceType` 中「文件」类型的取值（尚未接入）。
const int bookSourceTypeFile = 3;

/// `bookSourceType` 中「视频」类型的取值（尚未接入）。
const int bookSourceTypeVideo = 4;

/// 合法的 `bookSourceType` 下界。
const int bookSourceTypeMin = bookSourceTypeText;

/// 合法的 `bookSourceType` 上界（与 [BookSource.maxBookSourceType] 一致）。
const int bookSourceTypeMax = bookSourceTypeVideo;

/// 阅读内容形态（兼容既有阅读器选择）。
enum SourceReadingKind {
  /// 文字排版（历史兼容口径：`bookSourceType` 非 2，以及未知/越界值）。
  ///
  /// 音频/文件/视频书源当前未支持，不应仅凭此枚举进入文字阅读；
  /// 新调用方请先检查 [SourceDispatchDecision.isReadable]。
  text,

  /// 图库漫画图文流（`bookSourceType == 2`）。
  image,
}

/// 按 `bookSourceType` 数值分派阅读形态（保留既有行为，仅区分文字/图文）。
SourceReadingKind readingKindForType(int bookSourceType) =>
    bookSourceType == bookSourceTypeImage
    ? SourceReadingKind.image
    : SourceReadingKind.text;

/// 按书源的 `bookSourceType` 字段分派阅读形态（保留既有行为）。
SourceReadingKind readingKindOf(BookSource source) =>
    readingKindForType(source.bookSourceType);

/// 书源声明类型（由 `bookSourceType` 编码解析）。
enum SourceDeclaredKind {
  text,
  audio,
  image,
  file,
  video,

  /// 越界或未知取值；不猜测。
  unknown,
}

/// 按 `bookSourceType` 编码解析书源声明类型；越界值归为 unknown。
SourceDeclaredKind declaredKindForType(int bookSourceType) =>
    switch (bookSourceType) {
      bookSourceTypeText => SourceDeclaredKind.text,
      bookSourceTypeAudio => SourceDeclaredKind.audio,
      bookSourceTypeImage => SourceDeclaredKind.image,
      bookSourceTypeFile => SourceDeclaredKind.file,
      bookSourceTypeVideo => SourceDeclaredKind.video,
      _ => SourceDeclaredKind.unknown,
    };

/// 按书源的 `bookSourceType` 字段解析声明类型。
SourceDeclaredKind declaredKindOf(BookSource source) =>
    declaredKindForType(source.bookSourceType);

/// 无实际内容证据时，声明类型对应的内容类型。
MediaContentKind mediaKindForDeclaredKind(SourceDeclaredKind kind) =>
    switch (kind) {
      SourceDeclaredKind.text => MediaContentKind.text,
      SourceDeclaredKind.image => MediaContentKind.image,
      SourceDeclaredKind.audio => MediaContentKind.audio,
      SourceDeclaredKind.file => MediaContentKind.file,
      SourceDeclaredKind.video => MediaContentKind.video,
      SourceDeclaredKind.unknown => MediaContentKind.unknown,
    };

/// 声明类型的支持状态：仅文本与图片已接入。
MediaSupportState supportForDeclaredKind(SourceDeclaredKind kind) =>
    switch (kind) {
      SourceDeclaredKind.text ||
      SourceDeclaredKind.image => MediaSupportState.supported,
      SourceDeclaredKind.audio ||
      SourceDeclaredKind.file ||
      SourceDeclaredKind.video => MediaSupportState.unsupported,
      SourceDeclaredKind.unknown => MediaSupportState.unknown,
    };

/// 书源类型与内容类型的分派结果。
class SourceDispatchDecision {
  const SourceDispatchDecision({
    required this.declaredKind,
    required this.effectiveKind,
    required this.support,
    required this.readingKind,
    this.probe,
  });

  /// 书源 `bookSourceType` 声明的类型。
  final SourceDeclaredKind declaredKind;

  /// 最终分派的有效内容类型（有实际证据时以实际内容为准）。
  final MediaContentKind effectiveKind;

  /// 对有效内容类型的支持状态。
  final MediaSupportState support;

  /// 兼容既有阅读器选择的形态；仅在 [isReadable] 为 true 时可用于阅读。
  final SourceReadingKind readingKind;

  /// 实际响应证据探测结果；书源级分派（无证据）时为 null。
  final MediaContentProbe? probe;

  /// 是否可进入已支持的阅读路径（文本排版或图文流）。
  bool get isReadable =>
      support == MediaSupportState.supported &&
      (effectiveKind == MediaContentKind.text ||
          effectiveKind == MediaContentKind.image);

  /// 当前未接入任何播放能力：音频/视频即使被识别也不声称可播放。
  bool get isPlayable => false;

  /// 是否走图文流。
  bool get isImageGallery =>
      isReadable && effectiveKind == MediaContentKind.image;

  /// 是否仅有链接、未取得实际内容。
  bool get isLinkOnly => effectiveKind == MediaContentKind.link;

  /// 未支持/未知时的中文原因说明；已支持时为空串。
  String get reason {
    if (support == MediaSupportState.supported) return '';
    return switch (effectiveKind) {
      MediaContentKind.link => '仅有链接，未取得实际内容，不能当作可阅读或可播放内容',
      MediaContentKind.audio => '音频内容暂未接入播放',
      MediaContentKind.video => '视频内容暂未接入播放',
      MediaContentKind.file => '文件内容暂未接入下载或阅读',
      MediaContentKind.unknown =>
        declaredKind == SourceDeclaredKind.unknown
            ? '书源类型越界或未知，未做类型猜测'
            : '内容类型证据不足，未做类型猜测',
      MediaContentKind.text || MediaContentKind.image => switch (declaredKind) {
        SourceDeclaredKind.audio => '音频书源暂未接入',
        SourceDeclaredKind.file => '文件书源暂未接入',
        SourceDeclaredKind.video => '视频书源暂未接入',
        SourceDeclaredKind.unknown => '书源类型越界或未知，未做类型猜测',
        _ => '当前内容类型未支持',
      },
    };
  }
}

/// 无实际内容证据时的书源级分派（保留既有文本/图文行为）。
///
/// 文本（0）与图片（2）可读；音频（1）、文件（3）、视频（4）明确未支持；
/// 越界值归为 unknown，不做猜测。
SourceDispatchDecision dispatchSourceType(int bookSourceType) {
  final declared = declaredKindForType(bookSourceType);
  final effective = mediaKindForDeclaredKind(declared);
  final support = supportForDeclaredKind(declared);
  return SourceDispatchDecision(
    declaredKind: declared,
    effectiveKind: effective,
    support: support,
    readingKind:
        support == MediaSupportState.supported &&
            effective == MediaContentKind.image
        ? SourceReadingKind.image
        : SourceReadingKind.text,
  );
}

/// 按书源的 `bookSourceType` 字段做书源级分派。
SourceDispatchDecision dispatchSource(BookSource source) =>
    dispatchSourceType(source.bookSourceType);

/// 结合实际内容探测结果分派。
///
/// 规则：
/// - 探测到音频/文件/视频/仅链接/未知时，一律不可阅读、不可播放；
/// - 声明为文本或图片且实际内容为文本/图片时，保留既有文字排版/图文流
///   （图库漫画书源常返回 HTML 页面容器，仍保留 image 图文流；实际响应类型
///   记录在 [SourceDispatchDecision.probe]）；
/// - 声明为音频/文件/视频的书源即使响应是文本/图片页面也不自动放行；
/// - 声明类型越界/未知时不因内容证据自动放行，避免猜测。
SourceDispatchDecision dispatchSourceTypeWithProbe(
  int bookSourceType,
  MediaContentProbe probe,
) {
  final declared = declaredKindForType(bookSourceType);
  final content = probe.kind;

  if (content == MediaContentKind.audio ||
      content == MediaContentKind.file ||
      content == MediaContentKind.video ||
      content == MediaContentKind.link ||
      content == MediaContentKind.unknown) {
    return SourceDispatchDecision(
      declaredKind: declared,
      effectiveKind: content,
      support: content == MediaContentKind.unknown
          ? MediaSupportState.unknown
          : MediaSupportState.unsupported,
      readingKind: SourceReadingKind.text,
      probe: probe,
    );
  }

  if (declared == SourceDeclaredKind.unknown) {
    return SourceDispatchDecision(
      declaredKind: declared,
      effectiveKind: content,
      support: MediaSupportState.unknown,
      readingKind: SourceReadingKind.text,
      probe: probe,
    );
  }

  if (declared == SourceDeclaredKind.audio ||
      declared == SourceDeclaredKind.file ||
      declared == SourceDeclaredKind.video) {
    return SourceDispatchDecision(
      declaredKind: declared,
      effectiveKind: content,
      support: MediaSupportState.unsupported,
      readingKind: SourceReadingKind.text,
      probe: probe,
    );
  }

  if (declared == SourceDeclaredKind.image) {
    return SourceDispatchDecision(
      declaredKind: declared,
      effectiveKind: MediaContentKind.image,
      support: MediaSupportState.supported,
      readingKind: SourceReadingKind.image,
      probe: probe,
    );
  }

  final effective = content == MediaContentKind.image
      ? MediaContentKind.image
      : MediaContentKind.text;
  return SourceDispatchDecision(
    declaredKind: declared,
    effectiveKind: effective,
    support: MediaSupportState.supported,
    readingKind: effective == MediaContentKind.image
        ? SourceReadingKind.image
        : SourceReadingKind.text,
    probe: probe,
  );
}

/// 拿到实际响应后按实际内容类型分派。
///
/// 仅传 [url] 而没有 [contentType] / [bytes] / [body] 时，探测结果为「仅链接」，
/// 不会被当作可阅读或可播放内容；不传任何证据时为 unknown。
SourceDispatchDecision dispatchSourceResponse(
  BookSource source, {
  String? url,
  String? contentType,
  List<int>? bytes,
  String? body,
}) {
  final probe = probeMediaContent(
    url: url,
    contentType: contentType,
    bytes: bytes,
    body: body,
  );
  return dispatchSourceTypeWithProbe(source.bookSourceType, probe);
}
