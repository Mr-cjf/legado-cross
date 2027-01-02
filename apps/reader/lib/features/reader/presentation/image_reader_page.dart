import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/gestures.dart' show PointerDeviceKind, PointerEvent;
import 'package:material_ui/material_ui.dart';

import '../../../core/parser/content_blocks.dart';
import '../../../core/parser/source_dispatch.dart';
import '../data/reader_controller.dart';
import '../data/reader_image_cache.dart';
import '../data/reader_image_headers.dart';
import '../data/reader_image_offline_store.dart';
import '../data/reader_image_service.dart';
import '../data/reader_image_uri.dart';
import '../data/reader_models.dart';
import '../data/reader_settings.dart';
import 'image_rotation_state.dart';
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
    this.imageCache,
    this.imageService,
    this.onReachedEnd,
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

  /// 漫画图片磁盘缓存。提供后，http(s) 图片先查磁盘、未命中再下载并写盘；
  /// 省略时保持原有的网络图片加载行为。
  final ReaderImageCache? imageCache;

  /// 统一图片服务单例（应用外壳注入）；省略时由 [ReaderPage] 兼容自建。
  final ReaderImageService? imageService;

  /// 图文流滚动接近底部时触发一次，直到滚离底部或内容高度变化后才再次触发。
  final VoidCallback? onReachedEnd;

  /// Set to false for offline previews that cannot be added to the shelf.
  final bool allowTrialAdd;

  @override
  Widget build(BuildContext context) {
    final reader = ReaderPage(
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
      imageCache: imageCache,
      imageService: imageService,
      allowTrialAdd: allowTrialAdd,
    );
    if (imageCache == null && onReachedEnd == null) return reader;
    return _ImageReaderFlowScope(
      imageCache: imageCache,
      onReachedEnd: onReachedEnd,
      child: reader,
    );
  }
}

/// 把 [ImageReaderPage] 的可选配置传给 [ReaderImageFlow]，无需改动 [ReaderPage]。
class _ImageReaderFlowScope extends InheritedWidget {
  const _ImageReaderFlowScope({
    required this.imageCache,
    required this.onReachedEnd,
    required super.child,
  });

  final ReaderImageCache? imageCache;
  final VoidCallback? onReachedEnd;

  static _ImageReaderFlowScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_ImageReaderFlowScope>();

  @override
  bool updateShouldNotify(_ImageReaderFlowScope oldWidget) =>
      oldWidget.imageCache != imageCache ||
      oldWidget.onReachedEnd != onReachedEnd;
}

/// The current image and scroll position in the active chapter.
typedef ReaderImagePosition = ({
  int page,
  int total,
  double fraction,
  bool waiting,
});

/// Current image's rotation state, for the rotate controls to render and disable.
///
/// `page` is the image position inside this chapter (1-based, the same ordinal
/// the image progress uses) or 0 when the chapter has no image blocks. Only a
/// fully loaded image is rotatable: empty chapters, text-only chapters,
/// loading, missing sources and failed loads all report `enabled: false`.
class ReaderImageRotationTarget {
  const ReaderImageRotationTarget({
    required this.page,
    required this.total,
    required this.quarterTurns,
    required this.enabled,
  });

  /// Ordinal of the current image in this chapter (1-based); 0 when none.
  final int page;

  /// Total image blocks in this chapter.
  final int total;

  /// Effective absolute quarter turns of the current image (0…3 = 0°/90°/180°/270°).
  final int quarterTurns;

  /// Whether the current image is loaded and therefore rotatable.
  final bool enabled;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ReaderImageRotationTarget &&
          other.page == page &&
          other.total == total &&
          other.quarterTurns == quarterTurns &&
          other.enabled == enabled;

  @override
  int get hashCode => Object.hash(page, total, quarterTurns, enabled);
}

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
    this.imageCache,
    this.imageService,
    this.bookId,
    this.sourceHeaders,
    this.sourceHost,
    this.sourceUrl,
    this.onReachedEnd,
    this.fallbackFocusNode,
    this.chapterUrl,
    this.rotationState,
    this.onRotationTargetChanged,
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
  final ReaderImageCache? imageCache;

  /// 统一图片服务（离线固定层 → 可淘汰层 → 网络）。省略时若注入了
  /// [imageCache] 则以其内部创建一个；两者都省略时保持原有图片加载行为。
  final ReaderImageService? imageService;

  /// 当前书籍 id，用于 [bookHashOf] 作用域命中离线固定层。
  final String? bookId;

  /// 书源请求头（白名单 Referer/User-Agent/Cookie 由 [buildImageRequestHeaders] 过滤）。
  final Map<String, String>? sourceHeaders;

  /// 书源 host，用于 Cookie 同源判断。
  final String? sourceHost;

  /// 书源地址（完整 URL），与 [chapterUrl] 一起做 Cookie 的严格同源判断。
  final String? sourceUrl;
  final VoidCallback? onReachedEnd;
  final FocusNode? fallbackFocusNode;
  final String? chapterUrl;

  /// Rotation state of this reading session. When omitted the flow keeps its
  /// own instance so the current chapter still rotates independently.
  final ImageRotationState? rotationState;

  /// Reports the current image's rotation target whenever it changes, so the
  /// rotate controls can show the angle and disable themselves while loading.
  final ValueChanged<ReaderImageRotationTarget>? onRotationTargetChanged;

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

  /// Quarter turns this tile was last laid out with, used to detect a rotation
  /// change and reset the horizontal offset and shared zoom afterwards.
  int appliedQuarterTurns = 0;

  /// Whether the tile has been laid out at least once with a loaded image. The
  /// first successful layout adopts the chapter angle without resetting zoom.
  bool rotationApplied = false;

  /// 用户点了「重试」：下一次取图绕过内存负缓存。
  bool forceRetry = false;

  /// Horizontal scroll position when the zoomed image is wider than the column.
  final ScrollController horizontalScroll = ScrollController();

  String get alt =>
      block.alt.trim().isNotEmpty ? block.alt.trim() : '第 $page 张图片';

  bool get isLoaded =>
      state == _ImageState.loaded && (frame != null || illustration != null);

  /// Decoded size before rotation; offline illustrations are 300 × 430 plates.
  Size get intrinsicSize {
    final image = frame?.image;
    if (image != null && image.width > 0 && image.height > 0) {
      return Size(image.width.toDouble(), image.height.toDouble());
    }
    return const Size(300, 430);
  }

  void detach() {
    final activeListener = listener;
    if (activeListener != null) stream?.removeListener(activeListener);
    listener = null;
    stream = null;
  }

  void dispose() {
    detach();
    frame?.dispose();
    horizontalScroll.dispose();
  }
}

class _ReaderImageFlowState extends State<ReaderImageFlow> {
  final _viewportKey = GlobalKey();
  final _imagesByBlock = <int, _FlowImage>{};
  final _retries = Queue<_FlowImage>();
  final _touches = <int, Offset>{};
  final _ownRotation = ImageRotationState();
  late final List<ContentBlock> _blocks;
  late final List<_FlowImage> _images;
  _FlowImage? _activeImage;
  int _nextImage = 0;
  int _wantedThrough = 0;
  bool _checkingLayout = false;
  bool _draining = false;
  bool _firstImageSettled = false;
  bool _endNotified = false;
  double? _endExtent;
  ReaderImageCache? _scopeImageCache;
  ReaderImageService? _fallbackImageService;
  VoidCallback? _scopeOnReachedEnd;
  double? _restoreFraction;
  double _pinchDistance = 0;
  double _pinchZoom = 1;
  ReaderImagePosition? _reportedPosition;
  ReaderImageRotationTarget? _reportedRotationTarget;

  /// Image whose top edge should stay put after a rotation reflow.
  ({int page, double offset})? _pendingAnchor;

  ImageRotationState get _rotation => widget.rotationState ?? _ownRotation;

  ReaderImageCache? get _imageCache => widget.imageCache ?? _scopeImageCache;

  /// 本次取图使用的统一图片服务：优先外部注入，否则以注入/自建的
  /// [ReaderImageCache] 内部创建一个（兼容单独使用与测试）。
  ReaderImageService? get _imageService {
    final injected = widget.imageService;
    if (injected != null) return injected;
    final cache = _imageCache;
    if (cache == null) return null;
    // 自建服务只复用注入的磁盘缓存，离线固定层用默认根目录：此处读不到
    // 应用级固定层配额（默认根目录由 path_provider 解析），固定层不可用时
    // 由 [_loadImageFromService] 的 try/catch 降级为可淘汰层/网络，不改变行为。
    return _fallbackImageService ??= ReaderImageService(
      evictableCache: cache,
      offlineStore: ReaderImageOfflineStore(),
    );
  }

  VoidCallback? get _onReachedEnd => widget.onReachedEnd ?? _scopeOnReachedEnd;

  /// Angle actually rendered for [image]: only a loaded image rotates.
  int _renderedQuarterTurns(_FlowImage image) => image.isLoaded
      ? normalizeImageQuarterTurns(_rotation.quarterTurnsFor(image.page))
      : image.appliedQuarterTurns;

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
      if (_pendingAnchor == null) {
        _restoreFraction ??= _reportedPosition?.fraction;
      }
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scope = _ImageReaderFlowScope.maybeOf(context);
    _scopeImageCache = scope?.imageCache;
    _scopeOnReachedEnd = scope?.onReachedEnd;
  }

  @override
  void dispose() {
    widget.controller.removeListener(_scheduleLayoutCheck);
    for (final image in _images) {
      image.dispose();
    }
    super.dispose();
  }

  /// Compares each tile's rendered angle with the last laid out one. The first
  /// successful layout adopts the chapter angle, later differences are user
  /// rotations whose layout side effects are applied after the frame.
  Set<int> _syncRotationAngles() {
    final changed = <int>{};
    for (final image in _images) {
      final next = _renderedQuarterTurns(image);
      if (!image.rotationApplied) {
        image.appliedQuarterTurns = next;
        if (image.isLoaded) image.rotationApplied = true;
        continue;
      }
      if (image.appliedQuarterTurns != next) {
        image.appliedQuarterTurns = next;
        changed.add(image.page);
      }
    }
    return changed;
  }

  ({int page, double offset})? _captureAnchorSnapshot() {
    final viewport = _viewportKey.currentContext?.findRenderObject();
    if (viewport is! RenderBox || !viewport.hasSize) return null;
    final page = _reportedPosition?.page;
    if (page == null || page < 1 || page > _images.length) return null;
    final anchor = _images[page - 1].anchor.currentContext?.findRenderObject();
    if (anchor is! RenderBox || !anchor.hasSize) return null;
    final top = anchor.localToGlobal(Offset.zero, ancestor: viewport).dy;
    return (page: page, offset: top);
  }

  /// After a rotation: reset each rotated tile's horizontal offset, reset the
  /// shared zoom to 1.0 and keep the current image anchored in the viewport.
  void _applyRotationChange(
    Set<int> changedPages,
    ({int page, double offset})? anchor,
  ) {
    for (final page in changedPages) {
      final scroll = _images[page - 1].horizontalScroll;
      if (scroll.hasClients) scroll.jumpTo(0);
    }
    if (anchor != null) _pendingAnchor = anchor;
    if (widget.zoom != 1) {
      _restoreFraction = null;
      widget.onZoomChanged(1);
    }
    _scheduleLayoutCheck();
  }

  void _reportRotationTarget(int page) {
    final onChanged = widget.onRotationTargetChanged;
    if (onChanged == null) return;
    final image = page >= 1 && page <= _images.length
        ? _images[page - 1]
        : null;
    final target = ReaderImageRotationTarget(
      page: image?.page ?? 0,
      total: _images.length,
      quarterTurns: normalizeImageQuarterTurns(
        image == null
            ? _rotation.chapterFallbackQuarterTurns
            : _rotation.quarterTurnsFor(image.page),
      ),
      enabled: image?.isLoaded ?? false,
    );
    if (target == _reportedRotationTarget) return;
    _reportedRotationTarget = target;
    onChanged(target);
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
    final pendingAnchor = _pendingAnchor;
    if (pendingAnchor != null) {
      _pendingAnchor = null;
      final anchorImage =
          pendingAnchor.page >= 1 && pendingAnchor.page <= _images.length
          ? _images[pendingAnchor.page - 1]
          : null;
      final anchor = anchorImage?.anchor.currentContext?.findRenderObject();
      if (anchor is RenderBox && anchor.hasSize) {
        final top = anchor.localToGlobal(Offset.zero, ancestor: viewport).dy;
        final target = (position.pixels + top - pendingAnchor.offset)
            .clamp(0.0, position.maxScrollExtent)
            .toDouble();
        if ((target - position.pixels).abs() > 0.5) {
          position.jumpTo(target);
          _scheduleLayoutCheck();
          return;
        }
      }
      _restoreFraction = null;
    }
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
    if (next != _reportedPosition) {
      _reportedPosition = next;
      widget.onPositionChanged(next);
    }
    _reportRotationTarget(page);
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
    final service = _imageService;
    final cacheUri =
        widget.imageLoader == null && service != null && !widget.offlineReplay
        ? cacheableImageUri(image.block, widget.chapterUrl ?? '')
        : null;
    if (cacheUri != null) {
      _loadImageFromService(image, cacheUri, service!);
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
      _resolveImage(image, provider);
    } catch (_) {
      _completeImage(image);
    }
  }

  void _resolveImage(_FlowImage image, ImageProvider<Object> provider) {
    if (!mounted || _activeImage != image) return;
    try {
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

  /// 统一图片服务取图：先查离线固定层（整本下载固定保存的图，按 bookHash
  /// 作用域命中），再交给 [ReaderImageService.ensure]（可淘汰层 → 负缓存 →
  /// 网络 → 写可淘汰层）。阅读页取图写入可淘汰层，不写离线固定层。
  ///
  /// 离线固定层命中后先读文件字节并用 [isSupportedImageBytes] 校验：文件为空、
  /// 损坏或读取失败时视作未命中，继续走 [ReaderImageService.ensure]（可淘汰层
  /// → 网络）；ensure 成功后用合法字节覆盖修复坏 pin（修复失败不影响本次渲染）。
  Future<void> _loadImageFromService(
    _FlowImage image,
    Uri uri,
    ReaderImageService service,
  ) async {
    try {
      // 用户点了「重试」：负缓存绕过只对本次取图生效一次。
      final ignoreNegativeCache = image.forceRetry;
      image.forceRetry = false;
      final bookId = widget.bookId?.trim() ?? '';
      final bookHash = bookId.isEmpty ? null : bookHashOf(bookId);
      var pinnedCorrupt = false;
      if (bookHash != null) {
        try {
          final pinned = await service.offlineStore.lookup(bookHash, uri);
          if (!mounted || _activeImage != image) return;
          if (pinned != null) {
            final pinnedBytes = await _readPinnedBytes(pinned);
            if (!mounted || _activeImage != image) return;
            if (pinnedBytes != null && isSupportedImageBytes(pinnedBytes)) {
              _resolveImage(image, MemoryImage(pinnedBytes));
              return;
            }
            // 命中的是空文件/损坏文件：视作未命中，后续用 ensure 取图并修复 pin。
            pinnedCorrupt = true;
          }
        } catch (_) {
          // 离线固定层不可用时回退到可淘汰层/网络。
        }
      }
      final pageUri = Uri.tryParse(widget.chapterUrl ?? '');
      final sourceUri = Uri.tryParse(widget.sourceUrl ?? '');
      final headers = buildImageRequestHeaders(
        targetUri: uri,
        sourceHeaders: widget.sourceHeaders ?? const <String, String>{},
        blockReferer: image.block.referer,
        sourceHost: widget.sourceHost ?? '',
        pageHost: pageUri?.host ?? '',
        sourceUri: sourceUri,
        pageUri: pageUri,
      );
      final result = await service.ensure(
        uri,
        headers,
        bookHash: bookHash,
        tier: ImageTier.evictable,
        ignoreNegativeCache: ignoreNegativeCache,
      );
      if (!mounted || _activeImage != image) return;
      final bytes = result.bytes;
      if (!result.success || bytes == null || bytes.isEmpty) {
        _completeImage(image);
        return;
      }
      if (pinnedCorrupt && bookHash != null) {
        try {
          // 覆盖修复损坏/空的离线固定文件；修复失败不影响本次渲染。
          await service.offlineStore.pin(bookHash, uri, bytes);
        } catch (_) {
          // 修复失败忽略。
        }
        if (!mounted || _activeImage != image) return;
      }
      _resolveImage(image, MemoryImage(bytes));
    } catch (_) {
      _completeImage(image);
    }
  }

  /// 读取离线固定层文件字节；空文件或读取失败返回 null（视作未命中）。
  Future<Uint8List?> _readPinnedBytes(File file) async {
    try {
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty) return null;
      return bytes;
    } catch (_) {
      return null;
    }
  }

  /// 图文流接近底部时触发一次 [ReaderImageFlow.onReachedEnd]；滚离底部或
  /// 内容高度变化后重新武装。
  void _checkReachedEnd(ScrollMetrics metrics, {required bool allowTrigger}) {
    if (metrics.axis != Axis.vertical || !metrics.hasContentDimensions) return;
    if (_endExtent != metrics.maxScrollExtent) {
      _endExtent = metrics.maxScrollExtent;
      _endNotified = false;
    }
    final remaining = metrics.maxScrollExtent - metrics.pixels;
    final threshold = math.max(80.0, metrics.viewportDimension / 3);
    if (remaining > threshold) {
      _endNotified = false;
      return;
    }
    if (!allowTrigger || _endNotified) return;
    final callback = _onReachedEnd;
    if (callback == null) return;
    _endNotified = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) callback();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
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
      image.forceRetry = true;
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
    final rotatedPages = _syncRotationAngles();
    if (rotatedPages.isNotEmpty) {
      final anchor = _captureAnchorSnapshot();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _applyRotationChange(rotatedPages, anchor);
      });
    }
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
          // 漫画整列铺满：左右不再留额外边距，图片宽度 = 列宽 × 缩放倍数。
          final columnWidth = constraints.maxWidth.clamp(0.0, 720.0).toDouble();
          final imageWidth = columnWidth * widget.zoom;
          return Stack(
            children: [
              NotificationListener<ScrollMetricsNotification>(
                onNotification: (notification) {
                  _scheduleLayoutCheck();
                  _checkReachedEnd(notification.metrics, allowTrigger: false);
                  return false;
                },
                child: NotificationListener<ScrollNotification>(
                  onNotification: (notification) {
                    _checkReachedEnd(notification.metrics, allowTrigger: true);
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
                      padding: EdgeInsets.zero,
                      child: Center(
                        child: SizedBox(
                          width: columnWidth,
                          child: Column(
                            children: [
                              for (var i = 0; i < _blocks.length; i++)
                                if (_imagesByBlock[i] case final image?)
                                  _imageTile(
                                    image,
                                    i,
                                    columnWidth: columnWidth,
                                    imageWidth: imageWidth,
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
    final loaded = frame != null || illustration != null;
    final quarterTurns = loaded ? image.appliedQuarterTurns : 0;
    final swapped = quarterTurns.isOdd;
    final intrinsic = image.intrinsicSize;
    // Rotated sizes swap width and height: 0°/180° keep (w,h), 90°/270° use
    // (h,w), then fit the whole image inside the slide width with contain.
    final displayAspect = swapped
        ? intrinsic.height / intrinsic.width
        : intrinsic.width / intrinsic.height;
    final width = imageWidth;
    final height = width / displayAspect;
    final Widget contents;
    if (loaded) {
      final Widget visual;
      final childWidth = swapped ? height : width;
      final childHeight = swapped ? width : height;
      if (frame != null) {
        visual = RotatedBox(
          quarterTurns: quarterTurns,
          child: RawImage(
            image: frame.image,
            scale: frame.scale,
            width: childWidth,
            height: childHeight,
            fit: BoxFit.contain,
          ),
        );
      } else {
        visual = RotatedBox(
          quarterTurns: quarterTurns,
          child: SizedBox(
            width: childWidth,
            height: childHeight,
            child: OfflineComicIllustration(index: illustration!),
          ),
        );
      }
      final sized = SizedBox(width: width, height: height, child: visual);
      contents = ColorFiltered(
        colorFilter: ColorFilter.mode(
          Colors.black.withValues(alpha: 1 - widget.brightness),
          BlendMode.srcATop,
        ),
        child: width <= columnWidth
            ? sized
            : SingleChildScrollView(
                key: ValueKey('reader-image-horizontal-${image.page}'),
                controller: image.horizontalScroll,
                primary: false,
                scrollDirection: Axis.horizontal,
                child: sized,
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
        color: paper.background,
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
