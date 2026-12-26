import 'dart:collection';
import 'dart:convert';

import 'package:flutter/gestures.dart' show PointerDeviceKind, PointerEvent;
import 'package:material_ui/material_ui.dart';

import '../../../core/parser/content_blocks.dart';
import '../../../core/parser/source_dispatch.dart';
import '../data/reader_controller.dart';
import '../data/reader_models.dart';
import '../data/reader_settings.dart';
import 'offline_comic_illustration.dart';
import 'reader_page.dart' show ReaderPage;
import 'reader_theme.dart';
import 'region_status.dart';

/// Receives the original block, including its source, Referer and encoding.
typedef ReaderImageLoader = ImageProvider<Object> Function(ContentBlock block);

/// Entry point for books whose effective source has `bookSourceType == 2`.
class ImageReaderPage extends StatelessWidget {
  const ImageReaderPage({
    super.key,
    required this.book,
    required this.controller,
    this.onBack,
    this.initialChapterIndex,
    this.chapterRequestId = 0,
    this.onOpenDetails,
    this.onSwitchSource,
    this.onDownload,
    this.paperPreferences,
    this.onPaperPreferencesChanged,
    this.imageLoader,
    this.allowTrialAdd = true,
  });

  final BookshelfBook book;
  final ReaderController controller;
  final VoidCallback? onBack;
  final int? initialChapterIndex;
  final int chapterRequestId;
  final ValueChanged<BookshelfBook>? onOpenDetails;
  final ValueChanged<BookshelfBook>? onSwitchSource;
  final ValueChanged<BookshelfBook>? onDownload;
  final ReaderPaperPreferences? paperPreferences;
  final ValueChanged<ReaderPaperPreferences>? onPaperPreferencesChanged;
  final ReaderImageLoader? imageLoader;

  /// Set to false for offline previews that cannot be added to the shelf.
  final bool allowTrialAdd;

  @override
  Widget build(BuildContext context) => ReaderPage(
    book: book,
    controller: controller,
    readingKind: SourceReadingKind.image,
    onBack: onBack,
    initialChapterIndex: initialChapterIndex,
    chapterRequestId: chapterRequestId,
    onOpenDetails: onOpenDetails,
    onSwitchSource: onSwitchSource,
    onDownload: onDownload,
    paperPreferences: paperPreferences,
    onPaperPreferencesChanged: onPaperPreferencesChanged,
    imageLoader: imageLoader,
    allowTrialAdd: allowTrialAdd,
  );
}

/// The current image and scroll position in the active chapter.
typedef ReaderImagePosition = ({
  int page,
  int total,
  double fraction,
  bool waiting,
});

/// Ordered content shared by the image reader and text chapters with blocks.
/// A new chapter is mounted with a new key so its image queue has one lifetime.
class ReaderImageFlow extends StatefulWidget {
  const ReaderImageFlow({
    super.key,
    required this.chapter,
    required this.settings,
    required this.paper,
    required this.controller,
    required this.initialFraction,
    required this.zoom,
    required this.brightness,
    required this.onPositionChanged,
    required this.onZoomChanged,
    this.imageLoader,
    this.fallbackFocusNode,
    this.chapterUrl,
    this.offlineReplay = false,
  });

  final ChapterText chapter;
  final ReaderSettings settings;
  final ReaderPaper paper;
  final ScrollController controller;
  final double initialFraction;
  final double zoom;
  final double brightness;
  final ValueChanged<ReaderImagePosition> onPositionChanged;
  final ValueChanged<double> onZoomChanged;
  final ReaderImageLoader? imageLoader;
  final FocusNode? fallbackFocusNode;
  final String? chapterUrl;

  /// Strict offline replay mode: only when the caller has confirmed the source
  /// metadata and book path, and no external [imageLoader] is injected, the
  /// known relative illustration paths render as bundled local illustrations.
  final bool offlineReplay;

  static bool hasContent(ChapterText chapter) => chapter.hasBlocks
      ? chapter.blocks.any(
          (block) =>
              block.isImage || (block.isText && block.text.trim().isNotEmpty),
        )
      : chapter.content.trim().isNotEmpty;

  @override
  State<ReaderImageFlow> createState() => _ReaderImageFlowState();
}

enum _ImageState { waiting, loading, loaded, missing, failed }

const _offlineIllustrations = <String, int>{
  'art/03.svg': 3,
  'art/04.svg': 4,
  'art/05.svg': 5,
  'art/06.svg': 6,
  'art/07.svg': 7,
  'art/08.svg': 8,
  'art/09.svg': 9,
  'art/10.svg': 10,
  'art/11.svg': 11,
};

class _FlowImage {
  _FlowImage(this.block, this.page)
    : state = block.src.trim().isEmpty
          ? _ImageState.missing
          : _ImageState.waiting;

  final ContentBlock block;
  final int page;
  final anchor = GlobalKey();
  _ImageState state;
  int? illustration;
  ImageInfo? frame;
  ImageStream? stream;
  ImageStreamListener? listener;

  String get alt =>
      block.alt.trim().isNotEmpty ? block.alt.trim() : '第 $page 张图片';

  void detach() {
    final activeListener = listener;
    if (activeListener != null) stream?.removeListener(activeListener);
    listener = null;
    stream = null;
  }
}

class _ReaderImageFlowState extends State<ReaderImageFlow> {
  final _viewportKey = GlobalKey();
  final _imagesByBlock = <int, _FlowImage>{};
  final _retries = Queue<_FlowImage>();
  final _touches = <int, Offset>{};
  late final List<ContentBlock> _blocks;
  late final List<_FlowImage> _images;
  _FlowImage? _activeImage;
  int _nextImage = 0;
  int _wantedThrough = 0;
  bool _checkingLayout = false;
  bool _draining = false;
  bool _firstImageSettled = false;
  double? _restoreFraction;
  double _pinchDistance = 0;
  double _pinchZoom = 1;
  ReaderImagePosition? _reportedPosition;

  @override
  void initState() {
    super.initState();
    final chapter = widget.chapter;
    _blocks = chapter.hasBlocks
        ? chapter.blocks
        : [ContentBlock(type: ContentBlock.typeText, text: chapter.content)];
    for (var i = 0; i < _blocks.length; i++) {
      final block = _blocks[i];
      if (block.isImage) {
        _imagesByBlock[i] = _FlowImage(block, _imagesByBlock.length + 1);
      }
    }
    _images = _imagesByBlock.values.toList(growable: false);
    _restoreFraction = widget.initialFraction;
    widget.controller.addListener(_scheduleLayoutCheck);
  }

  @override
  void didUpdateWidget(covariant ReaderImageFlow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.zoom != widget.zoom ||
        oldWidget.settings != widget.settings) {
      _restoreFraction ??= _reportedPosition?.fraction;
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_scheduleLayoutCheck);
    for (final image in _images) {
      image.detach();
      image.frame?.dispose();
    }
    super.dispose();
  }

  void _scheduleLayoutCheck() {
    if (_checkingLayout) return;
    _checkingLayout = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkingLayout = false;
      if (mounted) _checkLayout();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _checkLayout() {
    final viewport = _viewportKey.currentContext?.findRenderObject();
    if (viewport is! RenderBox ||
        !viewport.hasSize ||
        !widget.controller.hasClients) {
      return;
    }
    final position = widget.controller.position;
    if (!position.hasContentDimensions) return;
    final restoreFraction = _restoreFraction;
    if (restoreFraction != null) {
      _restoreFraction = null;
      final target = position.maxScrollExtent * restoreFraction.clamp(0.0, 1.0);
      if (target != position.pixels) {
        position.jumpTo(target);
        _scheduleLayoutCheck();
        return;
      }
    }

    final height = viewport.size.height;
    var page = 1;
    for (final image in _images) {
      final anchor = image.anchor.currentContext?.findRenderObject();
      if (anchor is! RenderBox || !anchor.hasSize) continue;
      final top = anchor.localToGlobal(Offset.zero, ancestor: viewport).dy;
      if (top <= height * 0.5) page = image.page;
      if (top <= height * 2 && top + anchor.size.height >= -height) {
        if (image.page > _wantedThrough) _wantedThrough = image.page;
      }
    }
    _drainQueue();

    final fraction = position.maxScrollExtent > 0
        ? (position.pixels / position.maxScrollExtent)
              .clamp(0.0, 1.0)
              .toDouble()
        : 1.0;
    if (fraction == 1 && _images.isNotEmpty) page = _images.length;
    final next = (
      page: page,
      total: _images.length,
      fraction: fraction,
      waiting: _firstImagePending,
    );
    if (next == _reportedPosition) return;
    _reportedPosition = next;
    widget.onPositionChanged(next);
  }

  void _drainQueue() {
    if (_draining || _activeImage != null) return;
    _draining = true;
    // The first page can start before it is visible. A jump further into the
    // chapter raises the limit while preserving the order of skipped pages.
    final limit = _wantedThrough == 0 ? 1 : _wantedThrough;
    while (_activeImage == null) {
      if (_retries.isNotEmpty) {
        _startImage(_retries.removeFirst());
      } else if (_nextImage < _images.length && _nextImage < limit) {
        final image = _images[_nextImage++];
        if (image.state == _ImageState.waiting) _startImage(image);
      } else {
        break;
      }
    }
    _draining = false;
  }

  void _startImage(_FlowImage image) {
    _activeImage = image;
    setState(() => image.state = _ImageState.loading);
    final illustration =
        widget.offlineReplay &&
            widget.imageLoader == null &&
            !image.block.intendedError
        ? _offlineIllustrations[image.block.src.trim()]
        : null;
    if (illustration != null) {
      setState(() {
        image.illustration = illustration;
        image.frame = null;
        _activeImage = null;
        if (image.page == 1) _firstImageSettled = true;
        image.state = _ImageState.loaded;
      });
      _drainQueue();
      return;
    }
    try {
      final provider =
          widget.imageLoader?.call(image.block) ??
          _defaultImage(
            image.block,
            widget.chapterUrl,
            offlineReplay: widget.offlineReplay,
          );
      final stream = provider.resolve(createLocalImageConfiguration(context));
      final listener = ImageStreamListener(
        (frame, _) => _completeImage(image, frame: frame),
        onError: (error, stack) => _completeImage(image),
      );
      image.stream = stream;
      image.listener = listener;
      stream.addListener(listener);
    } catch (_) {
      _completeImage(image);
    }
  }

  void _completeImage(_FlowImage image, {ImageInfo? frame}) {
    if (!mounted || _activeImage != image) {
      frame?.dispose();
      return;
    }
    image.detach();
    setState(() {
      _activeImage = null;
      if (image.page == 1) _firstImageSettled = true;
      image.frame = frame;
      image.state = frame == null ? _ImageState.failed : _ImageState.loaded;
    });
    _drainQueue();
  }

  bool get _firstImagePending =>
      !_firstImageSettled &&
      _images.isNotEmpty &&
      _images.first.state != _ImageState.missing;

  void _retryImage(_FlowImage image) {
    if (image.state != _ImageState.failed) return;
    widget.fallbackFocusNode?.requestFocus();
    setState(() {
      image.state = _ImageState.waiting;
      _retries.add(image);
    });
    _drainQueue();
  }

  double get _touchDistance =>
      (_touches.values.first - _touches.values.last).distance;

  void _rememberTouch(PointerEvent event) {
    if (_images.isEmpty ||
        event.kind != PointerDeviceKind.touch ||
        _touches.length == 2) {
      return;
    }
    _touches[event.pointer] = event.position;
    if (_touches.length == 2) {
      _pinchDistance = _touchDistance;
      _pinchZoom = widget.zoom;
    }
  }

  void _updatePinch(PointerEvent event) {
    if (!_touches.containsKey(event.pointer)) return;
    _touches[event.pointer] = event.position;
    if (_touches.length == 2 && _pinchDistance > 0) {
      widget.onZoomChanged(_pinchZoom * _touchDistance / _pinchDistance);
    }
  }

  void _forgetTouch(PointerEvent event) => _touches.remove(event.pointer);

  @override
  Widget build(BuildContext context) {
    _scheduleLayoutCheck();
    final paper = widget.paper;
    final settings = widget.settings;
    final bodyStyle = readerBodyTextStyle(settings, paper: paper);
    final textAlign = switch (settings.align) {
      ReaderAlign.justify => TextAlign.justify,
      ReaderAlign.start => TextAlign.start,
      ReaderAlign.center => TextAlign.center,
    };
    return SizedBox.expand(
      key: _viewportKey,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final inset = settings.marginLevel == 1
              ? 8.0
              : settings.horizontalPadding(constraints.maxWidth) / 2;
          final availableWidth = (constraints.maxWidth - inset * 2)
              .clamp(0.0, constraints.maxWidth)
              .toDouble();
          final columnWidth = availableWidth.clamp(0.0, 560.0).toDouble();
          final fittedWidth = (availableWidth * 0.89)
              .clamp(0.0, columnWidth)
              .toDouble();
          final imageWidth = fittedWidth * widget.zoom;
          return Stack(
            children: [
              NotificationListener<ScrollMetricsNotification>(
                onNotification: (_) {
                  _scheduleLayoutCheck();
                  return false;
                },
                child: Listener(
                  onPointerDown: _rememberTouch,
                  onPointerMove: _updatePinch,
                  onPointerUp: _forgetTouch,
                  onPointerCancel: _forgetTouch,
                  child: SingleChildScrollView(
                    key: const ValueKey('reader-image-scroll'),
                    controller: widget.controller,
                    padding: EdgeInsets.fromLTRB(inset, 12, inset, 20),
                    child: Center(
                      child: SizedBox(
                        width: columnWidth,
                        child: Column(
                          children: [
                            for (var i = 0; i < _blocks.length; i++)
                              if (_imagesByBlock[i] case final image?)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 12),
                                  child: _imageTile(
                                    image,
                                    i,
                                    columnWidth: columnWidth,
                                    imageWidth: imageWidth,
                                  ),
                                )
                              else if (_blocks[i].isText &&
                                  _blocks[i].text.trim().isNotEmpty)
                                Padding(
                                  key: ValueKey('reader-block-$i'),
                                  padding: EdgeInsets.fromLTRB(
                                    8,
                                    6,
                                    8,
                                    6 + settings.paragraphGapPixels(),
                                  ),
                                  child: SizedBox(
                                    width: double.infinity,
                                    child: Text(
                                      '${settings.firstLineIndent ? ReaderSettings.indentPrefix : ''}${_blocks[i].text}',
                                      style: bodyStyle,
                                      textAlign: textAlign,
                                    ),
                                  ),
                                ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              if (_firstImagePending)
                Positioned(
                  top: 12,
                  left: 0,
                  right: 0,
                  child: IgnorePointer(
                    child: Center(
                      child: Material(
                        color: paper.background,
                        borderRadius: BorderRadius.circular(6),
                        child: const Padding(
                          padding: EdgeInsets.fromLTRB(10, 4, 10, 0),
                          child: SizedBox(
                            width: 106,
                            child: RegionStatus(
                              kind: RegionStatusKind.loading,
                              message: '加载数据中...',
                              showSpinner: false,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _imageTile(
    _FlowImage image,
    int blockIndex, {
    required double columnWidth,
    required double imageWidth,
  }) {
    final paper = widget.paper;
    final block = image.block;
    final alt = [
      image.alt,
      if (block.note.trim().isNotEmpty) block.note.trim(),
    ].join('。');
    final state = image.state;
    final frame = image.frame;
    final illustration = image.illustration;
    final height = imageWidth * 430 / 300;
    final Widget contents;
    if (frame != null || illustration != null) {
      final Widget visual;
      if (frame != null) {
        visual = RawImage(
          image: frame.image,
          scale: frame.scale,
          width: imageWidth,
          height: height,
          fit: BoxFit.contain,
        );
      } else {
        visual = SizedBox(
          width: imageWidth,
          height: height,
          child: OfflineComicIllustration(index: illustration!),
        );
      }
      contents = ColorFiltered(
        colorFilter: ColorFilter.mode(
          Colors.black.withValues(alpha: 1 - widget.brightness),
          BlendMode.srcATop,
        ),
        child: imageWidth <= columnWidth
            ? visual
            : SingleChildScrollView(
                primary: false,
                scrollDirection: Axis.horizontal,
                child: visual,
              ),
      );
    } else if (state == _ImageState.failed || state == _ImageState.missing) {
      final message = state == _ImageState.missing ? '缺少图片地址' : '图片加载失败';
      contents = Center(
        child: SingleChildScrollView(
          primary: false,
          padding: const EdgeInsets.all(12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Semantics(
                container: true,
                liveRegion: true,
                label: '$alt，$message',
                child: ExcludeSemantics(
                  child: Text(
                    message,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: ModuPalette.forBrightness(paper.brightness)
                          .errorInk,
                      fontSize: 14,
                      height: 1.6,
                    ),
                  ),
                ),
              ),
              if (state == _ImageState.failed) ...[
                const SizedBox(height: 12),
                ModuAction(
                  label: '重试${image.alt}',
                  outlined: true,
                  onPressed: () => _retryImage(image),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Center(
                      widthFactor: 1,
                      child: Text('重试', style: TextStyle(color: paper.ink)),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    } else {
      contents = Center(
        child: Text(
          state == _ImageState.loading ? '图片加载中…' : '等待加载图片',
          style: TextStyle(color: paper.ink, fontSize: 12),
          textAlign: TextAlign.center,
        ),
      );
    }

    return SizedBox(
      key: image.anchor,
      width: imageWidth.clamp(0.0, columnWidth).toDouble(),
      height: height,
      child: ColoredBox(
        key: ValueKey('reader-block-$blockIndex'),
        color: Color.alphaBlend(
          paper.muted.withValues(alpha: 0.12),
          paper.background,
        ),
        child: Semantics(
          container: true,
          image: frame != null || illustration != null,
          label: state == _ImageState.failed || state == _ImageState.missing
              ? null
              : alt,
          child: contents,
        ),
      ),
    );
  }
}

ImageProvider<Object> _defaultImage(
  ContentBlock block,
  String? chapterUrl, {
  bool offlineReplay = false,
}) {
  final src = block.src.trim();
  if (block.intendedError) throw const FormatException('演示图片加载失败');
  final uri = Uri.parse(src);
  if (uri.scheme == 'data') {
    final data = uri.data!;
    if (!data.mimeType.startsWith('image/')) {
      throw const FormatException('图片数据类型无效');
    }
    return MemoryImage(data.contentAsBytes());
  }
  if (block.encoding.trim().toLowerCase() == 'base64' && !uri.hasScheme) {
    return MemoryImage(base64Decode(src));
  }
  if (offlineReplay) throw const FormatException('离线回放图片仅支持内置示意图');
  final base = chapterUrl == null ? null : Uri.tryParse(chapterUrl);
  final address = !uri.hasScheme && base != null ? base.resolveUri(uri) : uri;
  if ((address.scheme == 'https' || address.scheme == 'http') &&
      address.hasAuthority) {
    final referer = block.referer.trim();
    return NetworkImage(
      address.toString(),
      headers: referer.isEmpty ? null : {'Referer': referer},
    );
  }
  if (!uri.hasScheme && !uri.hasAuthority) return AssetImage(src);
  throw const FormatException('图片地址无法加载');
}
