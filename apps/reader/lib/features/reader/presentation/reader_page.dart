import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart'
    show
        DragStartBehavior,
        HorizontalDragGestureRecognizer,
        PointerCancelEvent,
        PointerDownEvent,
        PointerEvent;
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart'
    show KeyDownEvent, LogicalKeyboardKey, SystemChrome, SystemUiMode;
import 'package:material_ui/material_ui.dart';

import '../../../core/parser/offline_sample.dart';
import '../../../core/parser/source_dispatch.dart';
import '../../../core/persistence/atomic_json_store.dart';
import '../../../core/services/source_diagnostic_models.dart';
import '../../../services/agent_host/file_model_credentials_store.dart';
import '../data/reader_content_repository.dart';
import '../data/reader_controller.dart';
import '../data/reader_image_cache.dart';
import '../data/reader_image_service.dart';
import '../data/reader_models.dart';
import '../data/reader_settings.dart';
import '../data/reader_storage.dart';
import '../speech/cast_models.dart';
import '../speech/cast_resolver.dart';
import '../speech/cast_store.dart';
import '../speech/flutter_tts_engine.dart';
import '../speech/offline_tts_engine.dart';
import '../speech/offline_voice_store.dart';
import '../speech/online_tts_engine.dart';
import '../speech/speech_colors.dart';
import '../speech/speech_controller.dart';
import '../speech/tts_engine.dart';
import '../speech/tts_settings.dart';
import 'image_reader_page.dart'
    show
        ReaderImageFlow,
        ReaderImageLoader,
        ReaderImagePosition,
        ReaderImageRotationTarget;
import 'image_rotation_controls.dart';
import 'image_rotation_state.dart';
import 'pagination.dart';
import 'reader_style_panel.dart';
import 'reader_theme.dart';
import 'reader_toc_panel.dart';
import 'region_status.dart';
import 'source_log_sheet.dart';
import 'speech_panel.dart';
import 'tts_service_sheet.dart';
import 'source_diagnostics/source_diagnostic_action.dart';

/// 阅读页：翻页、滚动和图文流共用目录、样式与阅读进度。
class ReaderPage extends StatefulWidget {
  const ReaderPage({
    super.key,
    required this.book,
    required this.controller,
    this.onBack,
    this.initialChapterIndex,
    this.chapterRequestId = 0,
    this.readingKind,
    this.onOpenDetails,
    this.onSwitchSource,
    this.onDownload,
    this.paperPreferences,
    this.onPaperPreferencesChanged,
    this.imageLoader,
    this.imageCache,
    this.imageService,
    this.allowTrialAdd = true,
  });

  final BookshelfBook book;
  final ReaderController controller;

  /// 保存进度、完成试读决策后返回。调用方可用此回调恢复打开阅读器前的页面。
  final VoidCallback? onBack;

  /// 详情页选择章节时从该章开头进入；省略时继续上次阅读。
  final int? initialChapterIndex;

  /// 外部选章指令的递增编号；同书重建时编号变化即使章节未变也会再次执行指令（回到章首）。
  final int chapterRequestId;

  /// 省略时从当前书源判断阅读形态。带图文块的章节始终按块排序阅读。
  final SourceReadingKind? readingKind;
  final ValueChanged<BookshelfBook>? onOpenDetails;
  final ValueChanged<BookshelfBook>? onSwitchSource;
  final ValueChanged<BookshelfBook>? onDownload;
  final ReaderPaperPreferences? paperPreferences;
  final ValueChanged<ReaderPaperPreferences>? onPaperPreferencesChanged;
  final ReaderImageLoader? imageLoader;

  /// 漫画图片磁盘缓存；省略时优先复用 [imageService] 的可淘汰层，
  /// 两者都省略时由阅读页自建一个并透传给图文流。
  final ReaderImageCache? imageCache;

  /// 统一图片服务；由应用外壳注入单例。省略时图文流以 [imageCache]
  /// （注入或自建）内部创建一个，兼容单独使用与测试。提供时阅读页的
  /// 图片下载与图文流共用其 [ReaderImageService.evictableCache]。
  final ReaderImageService? imageService;

  final bool allowTrialAdd;

  @override
  State<ReaderPage> createState() => _ReaderPageState();
}

class _ReaderPageState extends State<ReaderPage>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  static final _sessionPapers = Expando<ReaderPaperPreferences>();
  static const _imageProgressUnits = 10000;
  /// 菜单收起时底部小进度行的高度：文字阅读在两种菜单状态下都留出同样的
  /// 页脚，末行不会被小进度压住，菜单显隐也不改正文约束与分页键。
  static const double _smallProgressHeight = 36.0;

  // ---- 样式 ----
  late ReaderSettings _settings;
  late ReaderPaperPreferences _paperPreferences;
  Brightness? _brightnessOverride;

  // ---- 主题揭示（圆形展开） ----
  /// 揭示的目标亮度：抓图起即记录，落到 [_brightnessOverride] 前用于接管连点和降级。
  Brightness? _revealTarget;

  /// 旧画面快照，盖在圆形之外；结束、接管或退出时释放。
  ui.Image? _revealSnapshot;
  Offset? _revealOrigin;
  Size? _revealSize;

  /// 最近一次依赖的视口尺寸；变化（旋转 / 窗口调整）时安全结束揭示。
  Size? _revealViewport;
  late final AnimationController _revealController;
  int _revealRevision = 0;
  bool _revealAbortScheduled = false;
  final _revealHostKey = GlobalKey(debugLabel: '阅读页主题揭示宿主');
  final _nightButtonKey = GlobalKey(debugLabel: '阅读夜间主题按钮');

  /// 本章/本书来源操作的本地记录，只在阅读页内查看，不写正文、标题与网址。
  final _log = SourceOperationLog();

  // ---- 目录与章节 ----
  List<ChapterInfo>? _toc;
  bool _tocLoading = false;
  String? _tocError;
  String? _tocErrorDetail;
  bool _tocErrorCanRetry = true;

  ChapterText? _chapter;
  int _chapterIndex = 0;
  int? _resumeChapterIndex;
  bool _chapterLoading = false;
  int? _jumpingIndex;
  String? _chapterError;
  String? _chapterErrorDetail;
  bool _chapterErrorCanRetry = true;
  SourceDiagnosticController? _tocDiagnostic;
  SourceDiagnosticController? _chapterDiagnostic;
  /// 顶栏刷新按钮 / F5 触发的刷新进行中：按钮换成进度环并防重入。
  bool _refreshing = false;
  /// 正常刷新当前章期间正文保持旧内容与阅读位置，不替换成加载状态。
  bool _refreshingInPlace = false;
  int _chapterRequestId = 0;
  int? _failedIndex;
  int? _failedOffset;
  double? _failedFraction;
  bool _failedToEnd = false;
  int _bookRequestId = 0;
  int _chapterRevision = 0;
  SourceReadingKind _readingKind = SourceReadingKind.text;
  bool _readingKindExplicit = false;
  String _sourceName = '';
  String _sourceUrl = '';
  bool _isOfflineComic = false;

  // ---- 下载 / 图片磁盘缓存 ----
  /// 图文图片磁盘缓存：优先复用统一图片服务的可淘汰层（应用级单例），
  /// 其次沿用外部注入的 [ReaderPage.imageCache]，两者都省略时自建；
  /// 仅图文流使用该实例（旧阅读内下载器已删除）。退出阅读页时不销毁，下次继续复用。
  late final ReaderImageCache _imageCache =
      widget.imageService?.evictableCache ??
      widget.imageCache ??
      ReaderImageCache();

  /// 当前书源 header（从书源 JSON 解析，白名单过滤由图片请求头构建负责）
  /// 与书源 host（用于 Cookie 同源判断）。
  Map<String, String>? _imageSourceHeaders;
  String _imageSourceHost = '';

  // ---- 分页 / 滚动 ----
  ChapterPagination? _pagination;
  String? _paginationKey;
  bool _paginationRebuildScheduled = false;
  int _pageIndex = 0;
  int _layoutColumns = 1;
  int _turnDirection = 1;

  /// 当前阅读位置（规范化正文字符偏移，翻页模式真源）。
  int _pendingOffset = 0;

  ReaderPageMode? _activeMode;

  late final ScrollController _scrollController;
  double _scrollFraction = 0;
  double _scrollRestoreFraction = 0;
  int _scrollCharOffset = 0;
  bool _scrollNeedRestore = false;
  late final ValueNotifier<double> _scrollFractionNotifier;
  final _imagePosition = ValueNotifier<ReaderImagePosition?>(null);
  final _tocRevision = ValueNotifier<int>(0);
  double _imageFraction = 0;

  /// 图文流自动翻章的防抖：一次到底只触发一次，滚离底部或内容高度变化后重新武装。
  bool _imageEndNotified = false;
  double? _imageEndExtent;
  double _imageBrightness = 1;
  double _zoom = 1;

  /// 图片旋转的会话状态：单图覆盖 › 本章 › 会话全局默认（设计稿
  /// `comic-image-rotate/README.md`）。切章、换源、退出时清除临时值。
  late ImageRotationState _rotation;

  /// 图文流上报的当前图旋转目标；旋转控件据此显示角度、可用性与菜单范围。
  ReaderImageRotationTarget? _rotationTarget;

  // ---- 界面状态 ----
  bool _chromeVisible = true;

  /// 是否已按偏好隐藏系统状态栏（只在移动端阅读期间生效，离开或关闭即恢复）。
  bool _statusBarHidden = false;

  /// 回到前台时阅读路由被自己的弹层盖住，系统栏重设推迟到弹层关闭后补做。
  bool _statusBarReapplyPending = false;

  /// 正文子树宿主：菜单显隐只改浮层可见性（图文流仍会换 Column / Stack），
  /// 用 GlobalKey 保留子树，滚动位置与已排版内容不会因切换菜单被重建。
  final _bodyHostKey = GlobalKey(debugLabel: '阅读正文宿主');
  bool? _tocSideOpen;
  bool? _styleSideOpen;
  bool _exitPending = false;
  bool _leaving = false;
  bool _shelfCommitPending = false;
  bool _bookmarkPending = false;
  double? _chapterPreview;
  final _readerFocus = FocusNode(debugLabel: '阅读正文');
  final _backFocus = FocusNode(debugLabel: '返回来处');
  final _tocFocus = FocusNode(debugLabel: '阅读目录');
  final _styleFocus = FocusNode(debugLabel: '阅读样式');
  FocusNode? _tocReturnFocus;
  FocusNode? _styleReturnFocus;
  ModalRoute<dynamic>? _styleSheetRoute;

  // ---- 多角色朗读 ----
  /// 角色名册存储（与朗读控制器共用同一存储实例）。
  late final CastStore _castStore;
  late final SpeechController _speech;
  late final TtsSettingsStore _ttsSettingsStore;
  TtsServiceSettings _ttsSettings = const TtsServiceSettings();
  final ValueNotifier<TtsServiceSettings> _ttsSettingsNotifier =
      ValueNotifier<TtsServiceSettings>(const TtsServiceSettings());
  TtsOfflinePackStore? _ttsOfflinePacks;
  FileModelCredentialsStore? _ttsCredentials;
  bool? _speechSideOpen;
  final _speechFocus = FocusNode(debugLabel: '多角色朗读');
  FocusNode? _speechReturnFocus;
  ModalRoute<dynamic>? _speechSheetRoute;

  /// 自动下一章请求令牌：发起加载与用户打断（停止 / 上一句 / 下一句 / 试听 /
  /// 手动切章 / 换源 / 进后台 / 退出）时递增；加载回来只认最新令牌。
  int _speechChapterToken = 0;

  /// 未朗读（或停止后）对白着色用的展示段：页面按当前章正文与内存名册分析，
  /// 不落盘、不启动引擎；用内容签名 + 章号校验，避免沿用旧章偏移。
  List<SpeechSegment> _displaySegments = const <SpeechSegment>[];
  String _displaySignature = '';
  int _displayChapterIndex = -1;
  CastDocument? _displayCast;
  CastDocument? _displayTintCast;
  CastDocument? _syncedSpeechCast;

  bool get _imageMode {
    // 图文流来源按来源类型分派；文字来源仅在章节带图文块（ruleContent
    // imageStyle=FULL）时走图文流，其余保持文字排版；来源元数据缺失的离线
    // 回读同样借助缓存章节的图文块兜底。
    if (_readingKindExplicit) {
      return _readingKind == SourceReadingKind.image ||
          (_chapter?.hasBlocks ?? false);
    }
    return _readingKind == SourceReadingKind.image ||
        (_chapter?.hasBlocks ?? false);
  }

  bool get _isTrial => widget.controller.isTrialBook(widget.book.id);
  bool get _canAddTrial => widget.allowTrialAdd && !_isOfflineComic;

  /// 图片失败时补一条本地记录（只记错误码与异常，不记网址与标题）。
  ReaderImageLoader? get _loggedImageLoader {
    final loader = widget.imageLoader;
    if (loader == null) return null;
    return (block) {
      try {
        return loader(block);
      } catch (error) {
        _log.note('图片加载', code: 'provider', error: error);
        rethrow;
      }
    };
  }

  Brightness get _brightness =>
      _brightnessOverride ?? Theme.of(context).brightness;
  ReaderPaper get _paper => _paperPreferences.forBrightness(_brightness);

  ReaderThemePalette get _palette => _paletteFor(_settings, _paper);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _revealController = AnimationController(
      vsync: this,
      duration: ReaderMotion.themeReveal,
    )..addStatusListener(_handleRevealStatus);
    _scrollFractionNotifier = ValueNotifier<double>(0);
    _scrollController = ScrollController(keepScrollOffset: false);
    _readBookState(startAt: widget.initialChapterIndex);
    // 多角色朗读：状态机 + 系统语音引擎 + 角色名册存储；语速与自动下一章沿用
    // 已加载的阅读设置。
    _castStore = CastStore(widget.controller.storage);
    _ttsSettingsStore = TtsSettingsStore(widget.controller.storage);
    final supportDir = widget.controller.storage is FileReaderStorage
        ? (widget.controller.storage as FileReaderStorage).directory.parent
        : null;
    TtsEngine? onlineEngine;
    TtsEngine? offlineEngine;
    if (supportDir != null) {
      final credentials = FileModelCredentialsStore(
        store: AtomicJsonStore(
          '${supportDir.path}/agent_store/agent_host/model-credentials.v1.json',
        ),
      );
      _ttsCredentials = credentials;
      final offlineStore = OfflineVoiceStore(
        baseDir: Directory('${supportDir.path}/agent_store/tts'),
      );
      _ttsOfflinePacks = _ReaderTtsOfflinePackStore(offlineStore);
      onlineEngine = OnlineTtsEngine(
        provider: TtsProvider.edge,
        openAiBaseUrl: _ttsSettings.openaiBaseUrl,
        openAiModel: _ttsSettings.openaiModel,
        apiKeyProvider: () async {
          try {
            final entry = await credentials.read(
              _ttsSettings.openaiApiKeyRef,
            );
            return entry?.value;
          } catch (_) {
            return null;
          }
        },
      );
      if (kOfflineVoicePacks.isNotEmpty) {
        offlineEngine = OfflineTtsEngine(
          store: offlineStore,
          pack: kOfflineVoicePacks.first,
        );
      }
    }
    _speech =
        SpeechController(
            castStore: _castStore,
            bookId: widget.book.id,
            systemEngine: FlutterTtsEngine(),
            onlineEngine: onlineEngine,
            offlineEngine: offlineEngine,
            serviceSettingsLoader: _loadTtsSettingsForController,
            initialRate: _settings.speechRate,
            initialAutoNextChapter: _settings.speechAutoNextChapter,
          )
          ..addListener(_onSpeechChanged)
          ..onRequestChapter = _onSpeechRequestChapter
          ..onCurrentSegmentChanged = _handleSpeechSegmentChanged;
    unawaited(_loadTtsSettings());
    unawaited(_loadDisplayCast());
    final services = widget.controller.content.services;
    if (services != null) {
      _tocDiagnostic = SourceDiagnosticController(
        diagnosticStore: services.diagnosticStore,
        issueQueue: services.sourceIssueQueue,
        stage: SourceDiagnosticStages.toc,
      );
      _chapterDiagnostic = SourceDiagnosticController(
        diagnosticStore: services.diagnosticStore,
        issueQueue: services.sourceIssueQueue,
        stage: SourceDiagnosticStages.content,
      );
    }
    unawaited(_loadImageSourceHeaders());
    // 书架上的提示条不应跟进阅读页、遮住底栏的翻章按钮。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)?.hideCurrentSnackBar();
      unawaited(_applyStatusBarPreference());
    });
    unawaited(_loadInitial());
  }

  void _readBookState({int? startAt}) {
    final settings = widget.controller.settings;
    // 以控制器加载的设置为准：用户保存过的字号等服务端默认值（包括显式 18）不被页面改写。
    _settings = settings;
    final legacyPaper = ReaderPaper.fromThemeId(settings.themeId);
    _paperPreferences =
        widget.paperPreferences ??
        _sessionPapers[widget.controller] ??
        const ReaderPaperPreferences().withPaper(
          legacyPaper.brightness,
          legacyPaper,
        );
    final progress = widget.controller.progressFor(widget.book);
    _chapterIndex = startAt ?? progress?.chapterIndex ?? 0;
    _resumeChapterIndex = null;
    _pendingOffset = startAt == null ? progress?.charOffset ?? 0 : 0;
    _scrollCharOffset = _pendingOffset;
    _scrollFraction = startAt == null ? progress?.chapterFraction ?? 0 : 0;
    _scrollRestoreFraction = _scrollFraction;
    _readingKind = widget.readingKind ?? SourceReadingKind.text;
    _readingKindExplicit = widget.readingKind != null;
    _sourceName = widget.book.sourceName;
    _sourceUrl = '';
    _isOfflineComic = false;
    _imageSourceHeaders = null;
    _imageSourceHost = '';
    // 换书 / 换源即新会话：临时旋转值随新状态实例清空，全局默认取已保存设置。
    _rotation = ImageRotationState(
      globalDefaultQuarterTurns: settings.imageQuarterTurns,
    );
    _rotationTarget = null;
  }

  @override
  void didUpdateWidget(covariant ReaderPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldBook = oldWidget.book;
    final book = widget.book;
    final preferences = widget.paperPreferences;
    if (preferences != null && preferences != oldWidget.paperPreferences) {
      _paperPreferences = preferences;
    }
    if (oldWidget.controller == widget.controller &&
        oldBook.id == book.id &&
        oldBook.sourceUrl == book.sourceUrl &&
        oldBook.bookUrl == book.bookUrl &&
        oldBook.tocUrl == book.tocUrl &&
        oldWidget.readingKind == widget.readingKind) {
      final requestChanged =
          widget.chapterRequestId != oldWidget.chapterRequestId;
      if (oldWidget.initialChapterIndex != widget.initialChapterIndex ||
          requestChanged) {
        _applyChapterInstruction(
          widget.initialChapterIndex,
          force: requestChanged,
        );
      }
      return;
    }
    _bookRequestId++;
    _chapterRequestId++;
    _toc = null;
    _tocLoading = false;
    _chapter = null;
    _chapterLoading = false;
    _chapterError = null;
    _refreshing = false;
    _refreshingInPlace = false;
    _jumpingIndex = null;
    _pagination = null;
    _paginationKey = null;
    _activeMode = null;
    _chapterPreview = null;
    _invalidateSpeechChapterRequest();
    _resetDisplaySegmentsForNewContent();
    // 换书 / 换源即新会话：停止旧会话朗读，名册由新会话按需重新加载。
    unawaited(_speech.stop());
    // 同书换源不使用可能过期的 initialChapterIndex；换到另一本书才按新指令的起始章进入。
    _readBookState(
      startAt: oldBook.id == book.id ? null : widget.initialChapterIndex,
    );
    _speech.setRate(_settings.speechRate);
    _speech.setAutoNextChapter(_settings.speechAutoNextChapter);
    unawaited(_loadImageSourceHeaders());
    unawaited(_loadDisplayCast());
  }

  /// 同书重建时仅在 `initialChapterIndex` 变化或 `chapterRequestId` 递增后执行指定章指令；
  /// [force] 为 true 时同一章重复指令也会生效（回到章首）。
  /// 一般重建、滚动和换源（book 字段变化）不会重新套用旧指令。
  void _applyChapterInstruction(int? index, {bool force = false}) {
    if (index == null || _leaving) return;
    final toc = _toc;
    if (toc == null || toc.isEmpty || _tocLoading) {
      _chapterIndex = index < 0 ? 0 : index;
      _resumeChapterIndex = null;
      _pendingOffset = 0;
      _scrollCharOffset = 0;
      _scrollFraction = 0;
      _scrollRestoreFraction = 0;
      if (!_tocLoading) unawaited(_loadInitial());
      return;
    }
    if (index < 0 || index >= toc.length) return;
    if (!force &&
        index == _chapterIndex &&
        _chapter != null &&
        _chapterError == null) {
      return;
    }
    unawaited(_loadChapter(index, restoreOffset: 0, restoreFraction: 0));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final viewport = MediaQuery.sizeOf(context);
    final viewportChanged =
        _revealViewport != null && _revealViewport != viewport;
    _revealViewport = viewport;
    // 开启减少动态效果或视口尺寸变化（旋转 / 窗口调整）时立即结束揭示：
    // 直接落到目标亮度，避免旧快照与新的按钮中心、最远角半径错位。
    if (MediaQuery.disableAnimationsOf(context) || viewportChanged) {
      _skipThemeReveal();
    }
    // 阅读路由重新成为前台（自己的弹层关闭）时补做被推迟的系统栏重设。
    if (_statusBarReapplyPending && ModalRoute.of(context)?.isCurrent == true) {
      _statusBarReapplyPending = false;
      unawaited(_applyStatusBarPreference(force: true));
    }
  }

  @override
  void dispose() {
    _dismissStyleSheetRoute();
    _dismissSpeechSheetRoute();
    _restoreStatusBar();
    WidgetsBinding.instance.removeObserver(this);
    if (!_leaving) unawaited(_persistProgress(immediate: true));
    unawaited(widget.controller.flush());
    _revealRevision++;
    _revealController
      ..removeStatusListener(_handleRevealStatus)
      ..dispose();
    _revealSnapshot?.dispose();
    _revealSnapshot = null;
    _rotation.clearOnExit();
    _scrollController.dispose();
    _scrollFractionNotifier.dispose();
    _imagePosition.dispose();
    _tocRevision.dispose();
    _readerFocus.dispose();
    _backFocus.dispose();
    _tocFocus.dispose();
    _styleFocus.dispose();
    _speech.removeListener(_onSpeechChanged);
    _speech.dispose();
    _ttsSettingsNotifier.dispose();
    _speechFocus.dispose();
    _log.dispose();
    _tocDiagnostic?.dispose();
    _chapterDiagnostic?.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // 前后台切换只在阅读路由仍处于前台时重设系统栏偏好。
      if (_statusBarHidden || _settings.hideStatusBar) {
        unawaited(_applyStatusBarPreference(force: true));
      }
      return;
    }
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden) {
      _invalidateSpeechChapterRequest();
      if (_speech.isPlaying) unawaited(_speech.pause());
      unawaited(_persistProgress(immediate: true));
    }
  }

  // -------------------------------------------------------------------------
  // 加载
  // -------------------------------------------------------------------------

  void _notifyTocChanged() {
    if (mounted) _tocRevision.value++;
  }

  /// 加载目录并进入阅读。刷新时可用 [restoreOffset] / [restoreFraction]
  /// 覆盖沿用位置，避免重载后回到旧偏移。
  Future<void> _loadInitial({
    int? restoreOffset,
    double? restoreFraction,
  }) async {
    if (_tocLoading || _leaving) return;
    final request = ++_bookRequestId;
    setState(() {
      _tocLoading = true;
      _tocError = null;
      _tocErrorDetail = null;
      _tocErrorCanRetry = true;
    });
    _notifyTocChanged();
    final controller = widget.controller;
    final book = widget.book;
    if (book.isNetwork) {
      try {
        final source = await controller.content.findSource(book.sourceUrl);
        if (!mounted || request != _bookRequestId || _leaving) return;
        if (source != null) {
          setState(() {
            _readingKind =
                widget.readingKind ?? controller.readingKindOfSource(source);
            _readingKindExplicit = true;
            _sourceName = source.bookSourceName.trim();
            _sourceUrl = source.bookSourceUrl.trim();
            final offlineSample = OfflineSample.tryParse(source);
            _isOfflineComic =
                _readingKind == SourceReadingKind.image &&
                offlineSample != null &&
                (offlineSample.containsPath(book.bookUrl) ||
                    offlineSample.containsPath(book.tocUrl));
          });
        }
      } catch (_) {
        // Cached chapters can still be read if source metadata is unavailable.
      }
    }
    if (!mounted || request != _bookRequestId || _leaving) return;
    try {
      final (chapters: toc, :isComplete) = await _log.run(
        '目录加载',
        () => controller.content.loadTocWithStatus(book),
      );
      if (!mounted || request != _bookRequestId || _leaving) return;
      if (toc.isEmpty) {
        setState(() {
          _toc = toc;
          _tocLoading = false;
          _tocErrorCanRetry = false;
        });
        _notifyTocChanged();
        return;
      }
      final requestedIndex = _resumeChapterIndex ?? _chapterIndex;
      final clampedIndex = requestedIndex.clamp(0, toc.length - 1);
      final unavailable = !isComplete && requestedIndex >= toc.length;
      setState(() {
        _toc = toc;
        _tocLoading = false;
        _tocError = unavailable ? '目录尚未加载完整，暂时无法打开上次阅读的章节。' : null;
        _chapterIndex = clampedIndex;
        _resumeChapterIndex = unavailable ? requestedIndex : null;
      });
      _notifyTocChanged();
      if (unavailable) return;
      if (controller.isInShelf(book.id)) {
        unawaited(controller.markActive(book.id));
      }
      await _loadChapter(
        clampedIndex,
        restoreOffset: restoreOffset ?? _pendingOffset,
        restoreFraction: restoreFraction ?? _scrollRestoreFraction,
      );
    } on ReaderLoadException catch (error) {
      if (!mounted || request != _bookRequestId || _leaving) return;
      setState(() {
        _tocLoading = false;
        _tocError = error.message;
        _tocErrorDetail = error.detail;
        _tocErrorCanRetry = error.canRetry;
      });
      _notifyTocChanged();
    } catch (_) {
      if (!mounted || request != _bookRequestId || _leaving) return;
      setState(() {
        _tocLoading = false;
        _tocError = '目录加载失败，请稍后重试。';
        _tocErrorDetail = null;
        _tocErrorCanRetry = true;
      });
      _notifyTocChanged();
    }
  }

  /// 加载并应用某一章。返回是否成功应用了该章：刷新专用的保留旧内容路径
  /// （[keepContentOnError]）失败时只结束加载态，不写 `_chapterError`、不动
  /// `_chapter` 与阅读位置，由调用方用失败 pill 提示。
  Future<bool> _loadChapter(
    int index, {
    int? restoreOffset,
    double? restoreFraction,
    bool toEnd = false,
    bool keepContentOnError = false,
    int Function()? liveOffset,
    double Function()? liveFraction,
    bool forSpeech = false,
  }) async {
    final toc = _toc;
    if (toc == null || toc.isEmpty || _tocLoading || _leaving) return false;
    if (index < 0 || index >= toc.length) return false;
    if (_chapterLoading && _jumpingIndex == index) return false;
    if (!forSpeech) {
      _invalidateSpeechChapterRequest();
      if (_speech.state != SpeechPlaybackState.idle) {
        unawaited(_speech.stop());
      }
    }

    final requestId = ++_chapterRequestId;
    setState(() {
      if (_resumeChapterIndex != null) {
        _resumeChapterIndex = null;
        _tocError = null;
      }
      _chapterLoading = true;
      _jumpingIndex = index;
      _chapterError = null;
      _chapterErrorDetail = null;
      _chapterErrorCanRetry = true;
      _chapterPreview = null;
      // 章节切换 / 重新加载期间旧图已卸载，先收起旋转目标，避免沿用上一章的可用状态。
      // 刷新重载保留旧内容时不收起：失败后旧图的旋转目标仍然有效。
      if (!keepContentOnError) _rotationTarget = null;
    });

    try {
      final text = await _log.run(
        '章节加载',
        () => widget.controller.content.loadChapter(widget.book, index),
      );
      if (!mounted || requestId != _chapterRequestId || _leaving) {
        return false;
      }
      final length = text.charLength;
      // 原地刷新期间用户仍可滚动 / 翻页：应用新正文时再取一次当前位置，
      // 避免用发起刷新那一刻的旧偏移把阅读位置拉回。
      final appliedOffset =
          liveOffset?.call() ?? restoreOffset ?? 0;
      final appliedFraction = liveFraction?.call();
      final target = (toEnd ? length : appliedOffset)
          .clamp(0, length)
          .toInt();
      final fraction = length > 0 ? target / length : 0.0;
      setState(() {
        if (index != _chapterIndex) {
          // 切章清除单图覆盖与本章值，新章以全局默认作为回退角度。
          _rotation.clearForChapterChange();
        }
        _chapterIndex = index;
        _chapter = text;
        _rebuildDisplaySegments();
        _chapterRevision++;
        _chapterLoading = false;
        _jumpingIndex = null;
        _chapterError = null;
        // 旧目录副本仍可用时，正文加载成功即证明目录可用：清掉残留的目录
        // 错误态（如目录面板重载失败后，顶栏刷新用旧目录恢复了当前章）。
        _tocError = null;
        _tocErrorDetail = null;
        _tocErrorCanRetry = true;
        _pendingOffset = target;
        _pageIndex = 0;
        _pagination = null;
        _paginationKey = null;
        _scrollCharOffset = target;
        _scrollFraction = fraction;
        _scrollRestoreFraction = fraction;
        _scrollFractionNotifier.value = fraction;
        _scrollNeedRestore = true;
        _imageFraction = toEnd ? 1 : appliedFraction ?? restoreFraction ?? 0;
        _imagePosition.value = null;
        _imageEndNotified = false;
        _imageEndExtent = null;
        _turnDirection = 1;
        _failedIndex = null;
        _failedOffset = null;
        _failedFraction = null;
        _failedToEnd = false;
      });
      unawaited(_persistProgress(immediate: true));
      // 读当前章成功后后台预加载后续章节：unawaited 不阻塞界面，预取章数
      // 读取设置（0 为关闭），失败由仓库静默跳过。
      unawaited(widget.controller.prefetchAfter(widget.book, index));
      return true;
    } on ReaderLoadException catch (error) {
      if (!mounted || requestId != _chapterRequestId || _leaving) {
        return false;
      }
      _handleChapterFailure(
        error.message,
        detail: error.detail,
        canRetry: error.canRetry,
        index: index,
        restoreOffset: restoreOffset,
        restoreFraction: restoreFraction,
        toEnd: toEnd,
        keepContent: keepContentOnError,
      );
      return false;
    } catch (_) {
      if (!mounted || requestId != _chapterRequestId || _leaving) {
        return false;
      }
      _handleChapterFailure(
        '章节加载失败，请稍后重试。',
        canRetry: true,
        index: index,
        restoreOffset: restoreOffset,
        restoreFraction: restoreFraction,
        toEnd: toEnd,
        keepContent: keepContentOnError,
      );
      return false;
    }
  }

  void _handleChapterFailure(
    String message, {
    String? detail,
    required bool canRetry,
    required int index,
    int? restoreOffset,
    double? restoreFraction,
    bool toEnd = false,
    bool keepContent = false,
  }) {
    setState(() {
      _chapterLoading = false;
      _jumpingIndex = null;
      // 刷新专用失败路径：保留已加载的旧内容与阅读位置，仅结束加载态，
      // 不写错误状态、不替换正文（首次加载 / 切章失败仍走整页错误视图）。
      if (keepContent) return;
      _chapterError = message;
      _chapterErrorDetail = detail;
      _chapterErrorCanRetry = canRetry;
      _failedIndex = index;
      _failedOffset = restoreOffset;
      _failedFraction = restoreFraction;
      _failedToEnd = toEnd;
    });
  }

  Future<bool> _retryChapter() async {
    final index = _failedIndex ?? _chapterIndex;
    return _loadChapter(
      index,
      restoreOffset: _failedOffset,
      restoreFraction: _failedFraction,
      toEnd: _failedToEnd,
    );
  }

  // -------------------------------------------------------------------------
  // 手动刷新（强制绕过缓存）
  // -------------------------------------------------------------------------

  /// 清掉本书的本地缓存（目录、正文、详情与内存副本），让后续加载重新联网。
  ///
  /// 演示书籍直接读内置章节，没有需要清理的缓存。
  Future<void> _clearBookCache() async {
    final book = widget.book;
    if (!book.isNetwork) return;
    try {
      await widget.controller.content.clearBookCache(book.id);
    } catch (_) {
      // 清理失败不阻断重新加载：界面仍按加载结果呈现成功或失败。
    }
  }

  /// 刷新时沿用的阅读位置：图文用图片进度，滚动用滚动比例，翻页用字符偏移。
  double get _restoreFractionForRefresh =>
      _imageMode ? _imageFraction : _scrollFraction;

  /// 只清目标章的正文缓存（不动目录、其它章节、详情与图片缓存）。
  Future<void> _clearChapterContentCache(int index) async {
    final book = widget.book;
    if (!book.isNetwork) return;
    try {
      await widget.controller.content.clearChapterContent(book.id, index);
    } catch (_) {
      // 清理失败不阻断重新加载：界面仍按加载结果呈现成功或失败。
    }
  }

  /// 强制重拉目录并重新加载当前章（保留当前阅读位置）。
  ///
  /// 用于目录面板下拉刷新，以及刷新按钮在目录缺失 / 目录报错且无正文可读
  /// 时的异常保底（会清整本书缓存，正常单章刷新不调用它）。
  Future<void> _refreshToc() async {
    if (_leaving || _tocLoading) return;
    await _clearBookCache();
    if (!mounted || _leaving) return;
    await _loadInitial(
      restoreOffset: _currentCharOffset,
      restoreFraction: _restoreFractionForRefresh,
    );
  }

  // -------------------------------------------------------------------------
  // 进度
  // -------------------------------------------------------------------------

  int get _currentCharOffset =>
      _activeMode == ReaderPageMode.scroll ? _scrollCharOffset : _pendingOffset;

  Future<void> _persistProgress({bool immediate = false}) async {
    final toc = _toc;
    final chapter = _chapter;
    final controller = widget.controller;
    final bookId = widget.book.id;
    if (_leaving ||
        _shelfCommitPending ||
        toc == null ||
        toc.isEmpty ||
        chapter == null ||
        (!controller.isInShelf(bookId) && !_isTrial)) {
      return;
    }
    final length = _imageMode ? _imageProgressUnits : chapter.charLength;
    final offset = _imageMode
        ? (_imageFraction * length).round()
        : _currentCharOffset.clamp(0, length).toInt();
    final progress = ReadingProgress(
      bookId: bookId,
      chapterIndex: _chapterIndex,
      charOffset: offset,
      chapterLength: length,
      chapterCount: toc.length,
      updatedAt: DateTime.now(),
    );
    await controller.saveProgress(
      progress,
      notify: false,
      immediate: immediate,
    );
  }

  void _onImagePositionChanged(ReaderImagePosition position) {
    if (_leaving || !_imageMode) return;
    _imageFraction = position.fraction;
    _imagePosition.value = position;
    unawaited(_persistProgress());
  }

  /// 图文流滚到底的阈值与防抖：与 `ReaderImageFlow` 内的判定一致
  /// （剩余不足 max(80, 视口/3) 视为到底，一次到底只触发一次；滚离底部或
  /// 内容高度变化后重新武装）。[allowTrigger] 为 false 时（内容高度变化通知）
  /// 只重置武装，不主动翻章。
  void _checkImageReachedEnd(
    ScrollMetrics metrics, {
    required bool allowTrigger,
  }) {
    if (_leaving || !_imageMode) return;
    if (metrics.axis != Axis.vertical || !metrics.hasContentDimensions) return;
    if (_imageEndExtent != metrics.maxScrollExtent) {
      _imageEndExtent = metrics.maxScrollExtent;
      _imageEndNotified = false;
    }
    final remaining = metrics.maxScrollExtent - metrics.pixels;
    if (remaining > math.max(80.0, metrics.viewportDimension / 3)) {
      _imageEndNotified = false;
      return;
    }
    if (!allowTrigger || _imageEndNotified) return;
    final toc = _toc;
    if (toc == null || toc.isEmpty) return;
    if (_chapterIndex + 1 >= toc.length || _chapterLoading) return;
    _imageEndNotified = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _onImageReachedEnd();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// 图文流滚到底自动进入下一章：末章与加载中直接跳过，切章后新章节从顶部开始。
  void _onImageReachedEnd() {
    if (!mounted || _leaving || !_imageMode || _chapterLoading) return;
    final toc = _toc;
    if (toc == null || toc.isEmpty) return;
    final next = _chapterIndex + 1;
    if (next >= toc.length) return;
    _showMessage('正在加载下一章…');
    // 切章前先回到顶部：新章节的图文流以章首位置挂载（initialFraction 0）。
    if (_scrollController.hasClients) _scrollController.jumpTo(0);
    _imageEndNotified = false;
    _imageEndExtent = null;
    _imageFraction = 0;
    _imagePosition.value = null;
    unawaited(_loadChapter(next, restoreOffset: 0));
  }

  // -------------------------------------------------------------------------
  // 交互
  // -------------------------------------------------------------------------

  ReaderPageMode _resolvedModeFor(ReaderSettings settings, double windowWidth) {
    if (settings.pageMode != ReaderPageMode.auto) return settings.pageMode;
    return windowWidth >= 1024 ? ReaderPageMode.scroll : ReaderPageMode.paged;
  }

  /// 同步「排版模式」切换：翻页 ↔ 滚动时用字符偏移衔接阅读位置。
  void _syncMode(ReaderPageMode mode) {
    final previous = _activeMode;
    if (previous == mode) return;
    _activeMode = mode;
    final chapter = _chapter;
    if (chapter == null) return;
    if (mode == ReaderPageMode.scroll) {
      if (previous == ReaderPageMode.paged) {
        _scrollCharOffset = _pendingOffset;
        final length = chapter.charLength;
        _scrollFraction = length > 0
            ? (_pendingOffset / length).clamp(0.0, 1.0).toDouble()
            : 0;
      }
      _scrollRestoreFraction = _scrollFraction;
      _scrollFractionNotifier.value = _scrollFraction;
      _scrollNeedRestore = true;
    } else {
      if (previous == ReaderPageMode.scroll) {
        _pendingOffset = _scrollCharOffset;
      }
      _pagination = null;
      _paginationKey = null;
    }
  }

  void _applySettings(ReaderSettings next) {
    if (next == _settings) return;
    if (!mounted) return;
    // 只改动画 / 状态栏偏好不触碰排版：滚动模式不必走滚动位置恢复。
    final layoutChanged =
        _settings.copyWith(
          pageTurnAnimation: next.pageTurnAnimation,
          hideStatusBar: next.hideStatusBar,
        ) !=
        next;
    final previous = _settings;
    setState(() {
      if (layoutChanged &&
          _activeMode == ReaderPageMode.scroll &&
          !_imageMode) {
        _scrollRestoreFraction = _scrollFraction;
        _scrollNeedRestore = true;
      }
      _settings = next;
      if (previous.castTint != next.castTint) _rebuildDisplaySegments();
    });
    _syncSpeechSettings(previous, next);
    unawaited(_applyStatusBarPreference());
    unawaited(widget.controller.updateSettings(next));
  }

  void _applyPaperPreferences(ReaderPaperPreferences next) {
    if (!mounted) return;
    setState(() => _paperPreferences = next);
    _sessionPapers[widget.controller] = next;
    widget.onPaperPreferencesChanged?.call(next);
  }

  /// 目前请求的亮度：揭示等待抓图或播放时，目标尚未落到 [_brightnessOverride]。
  Brightness get _requestedBrightness => _revealTarget ?? _brightness;

  /// 以顶栏夜间按钮为圆心切换纸色：新主题按圆形揭示展开（设计稿 550 ms）。
  void _toggleNight() {
    final requested = _requestedBrightness == Brightness.dark
        ? Brightness.light
        : Brightness.dark;
    final geometry = _themeRevealGeometry();
    if (geometry == null ||
        requested == _brightness ||
        MediaQuery.disableAnimationsOf(context)) {
      _endThemeReveal();
      setState(() => _brightnessOverride = requested);
      return;
    }
    _startThemeReveal(requested, geometry.$1, geometry.$2);
  }

  /// 按钮中心（阅读页宿主局部坐标）与宿主尺寸；读不到时返回 null（走即时切换）。
  (Offset origin, Size size)? _themeRevealGeometry() {
    final button = _nightButtonKey.currentContext?.findRenderObject();
    final host = _revealHostKey.currentContext?.findRenderObject();
    if (button is! RenderBox || host is! RenderBox) return null;
    if (!button.hasSize || !host.hasSize || host.size.isEmpty) return null;
    final center = button.localToGlobal(button.size.center(Offset.zero));
    return (host.globalToLocal(center), host.size);
  }

  void _startThemeReveal(Brightness target, Offset origin, Size size) {
    final revision = ++_revealRevision;
    final host = _revealHostKey.currentContext?.findRenderObject();
    if (host is! RenderRepaintBoundary || !host.hasSize) {
      _endThemeReveal();
      setState(() => _brightnessOverride = target);
      return;
    }
    final Future<ui.Image> shot;
    try {
      final ratio = MediaQuery.devicePixelRatioOf(context).clamp(1.0, 3.0);
      shot = host.toImage(pixelRatio: ratio.toDouble());
    } catch (_) {
      // 抓图失败时直接切换，与减少动效同一降级路径。
      _endThemeReveal();
      setState(() => _brightnessOverride = target);
      return;
    }
    // 抓图尚未完成也记录目标和几何：期间尺寸变化时降级路径可直接落定亮度并作废本次抓图。
    _revealTarget = target;
    _revealOrigin = origin;
    _revealSize = size;
    unawaited(_playThemeReveal(shot, target, origin, size, revision));
  }

  /// 抓图完成后应用新主题：旧画面留在圆外，圆内以裁剪揭示新主题。
  Future<void> _playThemeReveal(
    Future<ui.Image> shot,
    Brightness target,
    Offset origin,
    Size size,
    int revision,
  ) async {
    ui.Image? image;
    try {
      image = await shot;
    } catch (_) {
      image = null;
    }
    if (!mounted || revision != _revealRevision) {
      image?.dispose();
      return;
    }
    if (image == null) {
      _endThemeReveal();
      setState(() => _brightnessOverride = target);
      return;
    }
    final host = _revealHostKey.currentContext?.findRenderObject();
    if (host is! RenderBox || !host.hasSize || host.size != size) {
      // 抓图期间视口 / 布局尺寸已变化：丢弃旧几何快照，直接落到目标亮度。
      image.dispose();
      _endThemeReveal();
      setState(() => _brightnessOverride = target);
      return;
    }
    final previous = _revealSnapshot;
    _revealSnapshot = image;
    _revealOrigin = origin;
    _revealSize = size;
    _revealTarget = target;
    _revealController
      ..stop()
      ..value = 0;
    setState(() => _brightnessOverride = target);
    _retireRevealImage(previous);
    unawaited(_revealController.forward());
  }

  void _handleRevealStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed) return;
    _endThemeReveal();
    if (mounted) setState(() {});
  }

  /// 减少动效或视口变化时立即结束揭示：目标亮度直接落定。
  void _skipThemeReveal() {
    final target = _revealTarget;
    if (target == null && _revealSnapshot == null) return;
    if (target != null) _brightnessOverride = target;
    _endThemeReveal();
  }

  /// 结束揭示并释放快照；不改亮度、不触发重建（调用方负责）。
  void _endThemeReveal() {
    _revealRevision++;
    final image = _revealSnapshot;
    _revealSnapshot = null;
    _revealOrigin = null;
    _revealSize = null;
    _revealTarget = null;
    if (_revealController.isAnimating) _revealController.stop();
    _retireRevealImage(image);
  }

  /// 快照可能还引用在已提交的图层里，下一帧之后再释放。
  void _retireRevealImage(ui.Image? image) {
    if (image == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => image.dispose());
  }

  /// 揭示中视口或宿主尺寸变化（旋转 / 窗口调整）：下一帧结束揭示并落定目标亮度。
  void _scheduleRevealAbort() {
    if (_revealAbortScheduled) return;
    final revision = _revealRevision;
    _revealAbortScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _revealAbortScheduled = false;
      if (!mounted || revision != _revealRevision) return;
      if (_revealSize == null && _revealSnapshot == null) return;
      setState(_skipThemeReveal);
    });
  }

  /// 揭示半径：0 → 覆盖最远角的向上取整距离 + 4 逻辑像素余量（设计稿 §12.4）。
  double _themeRevealRadius(Offset origin, Size size) {
    final progress = ReaderMotion.themeRevealCurve.transform(
      _revealController.value,
    );
    if (progress <= 0) return 0;
    final dx = math.max(origin.dx, size.width - origin.dx);
    final dy = math.max(origin.dy, size.height - origin.dy);
    return (math.sqrt(dx * dx + dy * dy).ceilToDouble() + 4) * progress;
  }

  /// 圆形揭示层：圆外保留旧画面快照（不接收指针与语义），圆内露出新主题。
  Widget? _buildThemeRevealOverlay(Size hostSize) {
    final revealSize = _revealSize;
    if (revealSize != null && revealSize != hostSize) {
      // 包括抓图尚未完成、旧快照尚未建立的阶段：只要宿主尺寸与点击时不同就降级。
      _scheduleRevealAbort();
      return null;
    }
    final snapshot = _revealSnapshot;
    final origin = _revealOrigin;
    if (snapshot == null || origin == null) return null;
    return Positioned.fill(
      child: IgnorePointer(
        child: ExcludeSemantics(
          child: AnimatedBuilder(
            animation: _revealController,
            builder: (context, child) => ClipPath(
              key: const ValueKey('reader-theme-reveal'),
              clipper: _ThemeRevealClipper(
                center: origin,
                radius: _themeRevealRadius(origin, hostSize),
              ),
              child: child,
            ),
            child: RawImage(
              image: snapshot,
              fit: BoxFit.fill,
              filterQuality: FilterQuality.low,
            ),
          ),
        ),
      ),
    );
  }

  void _toggleChrome() {
    setState(() {
      _chromeVisible = !_chromeVisible;
    });
  }

  /// 隐藏状态栏只在移动端阅读期间生效；桌面保持系统窗口标题栏与任务栏原状
  /// （iOS 宿主视图控制器对状态栏可见性的支持仍待真机核验）。
  bool get _supportsSystemStatusBar {
    final platform = Theme.of(context).platform;
    return platform == TargetPlatform.android || platform == TargetPlatform.iOS;
  }

  /// 按当前偏好与阅读路由前台状态应用系统栏模式。
  ///
  /// 普通菜单显隐不调用系统栏 API：只有开启或关闭「隐藏状态栏」、退出阅读
  /// 或回到前台时才会调用。系统拒绝隐藏时吞掉异常，阅读页继续按安全区避让。
  Future<void> _applyStatusBarPreference({bool force = false}) async {
    if (!mounted) return;
    // 桌面平台永不触碰系统栏 API（系统窗口标题栏与任务栏保持原状），
    // 也从未隐藏过系统栏，因此无需恢复调用。
    if (!_supportsSystemStatusBar) {
      _statusBarReapplyPending = false;
      _statusBarHidden = false;
      return;
    }
    final desired = _settings.hideStatusBar;
    if (!force && desired == _statusBarHidden) return;
    // 回到前台重设时只在阅读路由仍处于前台时执行；用户在界面面板里切换开关
    // 时即使面板弹层盖在阅读页上也要立即按新偏好生效。
    if (force && desired && ModalRoute.of(context)?.isCurrent == false) {
      // 弹层（样式面板）盖在阅读页上：等它关闭后在 _openStyle 里补做。
      _statusBarReapplyPending = true;
      return;
    }
    _statusBarReapplyPending = false;
    _statusBarHidden = desired;
    await _setSystemUiMode(
      desired ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
    );
  }

  /// 退出阅读或卸载阅读页时恢复系统栏（Android 为 edge-to-edge 全栏可见，
  /// iOS 恢复状态栏与底部指示条），再次进入时重新应用偏好。
  void _restoreStatusBar() {
    _statusBarReapplyPending = false;
    if (!_statusBarHidden) return;
    _statusBarHidden = false;
    unawaited(_setSystemUiMode(SystemUiMode.edgeToEdge));
  }

  Future<void> _setSystemUiMode(SystemUiMode mode) async {
    try {
      await SystemChrome.setEnabledSystemUIMode(mode);
    } catch (_) {
      // 平台不支持或被系统拒绝时忽略：阅读页继续按安全区避让系统栏。
    }
  }

  void _turnPage(int delta) {
    final pagination = _pagination;
    if (pagination == null || _chapter == null || _chapterLoading) return;
    final step = _layoutColumns;
    final current = _pageIndex.clamp(0, pagination.pageCount - 1);
    final target = delta > 0
        ? ((current ~/ step) + 1) * step
        : ((current ~/ step) - 1) * step;
    if (target >= 0 && target < pagination.pageCount) {
      setState(() {
        _turnDirection = delta;
        _pageIndex = target;
        _pendingOffset = pagination.offsetForPage(target);
      });
      unawaited(_persistProgress());
      return;
    }
    if (delta > 0) {
      _jumpChapter(_chapterIndex + 1);
    } else {
      _jumpChapter(_chapterIndex - 1, toEnd: true);
    }
  }

  void _jumpChapter(int index, {bool toEnd = false}) {
    final toc = _toc;
    if (toc == null || toc.isEmpty || _chapterLoading) return;
    if (index < 0) {
      _showMessage('已经是第一章了。');
      return;
    }
    if (index >= toc.length) {
      _showMessage('已经是最后一章了。');
      return;
    }
    unawaited(
      _loadChapter(index, restoreOffset: toEnd ? null : 0, toEnd: toEnd),
    );
  }

  void _prevChapter() {
    if (_chapterIndex <= 0) {
      _showMessage('已经是第一章了。');
      return;
    }
    _jumpChapter(_chapterIndex - 1);
  }

  void _nextChapter() {
    final toc = _toc;
    if (toc == null || toc.isEmpty) return;
    if (_chapterIndex >= toc.length - 1) {
      _showMessage('已经是最后一章了。');
      return;
    }
    _jumpChapter(_chapterIndex + 1);
  }

  void _handleBack({FocusNode? trigger}) {
    unawaited(_exitReader(trigger));
  }

  Future<void> _exitReader(FocusNode? trigger) async {
    if (_exitPending || _leaving || _shelfCommitPending || _bookmarkPending) {
      return;
    }
    _exitPending = true;
    final focus = trigger ?? FocusManager.instance.primaryFocus;
    try {
      await _persistProgress(immediate: true);
      if (!mounted) return;
      if (_isTrial) {
        final canAdd = _canAddTrial;
        final progress = widget.controller.progressFor(widget.book);
        final choice = await showDialog<_TrialExit>(
          context: context,
          barrierColor: ModuPalette.dialogScrim,
          animationStyle: MediaQuery.disableAnimationsOf(context)
              ? AnimationStyle.noAnimation
              : null,
          builder: (dialogContext) => AlertDialog(
            title: Text(canAdd ? '把这本书留在书架？' : '退出试读？'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (canAdd) ...[
                  Text(widget.book.title),
                  if (_chapterTitle.isNotEmpty) Text(_chapterTitle),
                  if (progress != null && progress.chapterCount > 0)
                    Text('已读 ${percentLabel(progress.bookFraction)}'),
                ] else ...[
                  const Text('此图文试读暂不支持加入书架。'),
                  const Text('退出后不保留本次阅读位置。'),
                ],
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
                child: const Text('再读一会儿'),
              ),
              OutlinedButton(
                onPressed: () =>
                    Navigator.of(dialogContext).pop(_TrialExit.discard),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(44, 44),
                ),
                child: Text(canAdd ? '暂不加入，返回' : '放弃并返回'),
              ),
              if (canAdd)
                FilledButton(
                  onPressed: () =>
                      Navigator.of(dialogContext).pop(_TrialExit.add),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(44, 44),
                  ),
                  child: const Text('加入并返回'),
                ),
            ],
          ),
        );
        if (!mounted || choice == null) return;
        if (choice == _TrialExit.add && !await _addTrial(showSuccess: false)) {
          return;
        }
        if (!mounted) return;
        if (choice == _TrialExit.discard && _isTrial) {
          widget.controller.discardTrial();
        }
      }
      _leaving = true;
      _invalidateSpeechChapterRequest();
      unawaited(_speech.stop());
      _restoreStatusBar();
      _rotation.clearOnExit();
      _rotationTarget = null;
      unawaited(widget.controller.flush());
      _finishBack();
    } catch (_) {
      _showMessage('阅读进度保存失败，请重试。');
    } finally {
      _exitPending = false;
      if (mounted && !_leaving) _restoreFocus(focus, _backFocus);
    }
  }

  void _finishBack() {
    final onBack = widget.onBack;
    if (onBack != null) {
      onBack();
      return;
    }
    final navigator = Navigator.of(context);
    if (navigator.canPop()) {
      navigator.pop();
    } else {
      _leaving = false;
    }
  }

  Future<bool> _addTrial({bool showSuccess = true}) async {
    if (!_isTrial || _shelfCommitPending || _bookmarkPending) return false;
    if (!_canAddTrial) {
      _showMessage('此图文试读暂不支持加入书架。');
      return false;
    }
    final controller = widget.controller;
    final bookId = widget.book.id;
    final saving = _persistProgress(immediate: true);
    setState(() => _shelfCommitPending = true);
    try {
      await saving;
      if (!mounted ||
          widget.book.id != bookId ||
          !controller.isTrialBook(bookId)) {
        return false;
      }
      final result = await controller.commitTrialToShelf();
      if (result.notFound) return false;
      final added = result.book;
      if (added != null) {
        try {
          await controller.markActive(added.id);
        } catch (_) {
          _showMessage('已加入书架，最近阅读记录暂未保存。');
          return true;
        }
      }
      if (showSuccess) _showMessage('已放入书架，阅读进度一并保留。');
      return true;
    } on OfflineReplayTargetException catch (error) {
      _showMessage(error.message);
      return false;
    } catch (_) {
      _showMessage('加入书架失败，请重试。');
      return false;
    } finally {
      if (mounted) setState(() => _shelfCommitPending = false);
    }
  }

  Future<void> _toggleBookmark() async {
    if (_bookmarkPending || _shelfCommitPending || _exitPending) return;
    final controller = widget.controller;
    setState(() => _bookmarkPending = true);
    try {
      await controller.toggleBookmark(widget.book.id, _chapterIndex);
    } catch (_) {
      _showMessage('书签保存失败，请重试。');
    } finally {
      if (mounted) setState(() => _bookmarkPending = false);
    }
  }

  /// 刷新当前章（顶栏刷新按钮与 F5 共用，对齐 Legado 的点按刷新语义）。
  ///
  /// 正常路径只清当前章正文缓存并重载当前章，保留阅读位置；不重拉目录、
  /// 不清其它章节 / 目录 / 详情 / 图片缓存。目录缺失或目录报错时先重拉目录
  /// 作异常保底；当前章处于报错态时清失败章正文缓存后重试（失败仍走整页
  /// 错误视图）。正常路径失败时保留旧内容与位置，只用失败 pill 提示。
  Future<void> _refresh() async {
    if (_leaving || _refreshing || _chapterLoading || _tocLoading) return;
    final toc = _toc;
    // 目录保底只覆盖「没有可用目录」或「目录报错且没有可读正文」：旧目录
    // 可用且正文可读时，_tocError 仍可能非空，此时不应清整本书缓存。
    final needsTocFallback =
        toc == null || toc.isEmpty || (_tocError != null && _chapter == null);
    if (needsTocFallback) {
      final hadChapter = _chapter != null;
      setState(() => _refreshing = true);
      try {
        await _refreshToc();
      } finally {
        if (mounted) {
          setState(() => _refreshing = false);
          if (!_leaving && hadChapter) {
            if (_tocError != null || _chapterError != null) {
              _showMessage(
                '刷新失败，已保留当前内容，可再点刷新重试',
                duration: const Duration(seconds: 3),
                isError: true,
              );
            } else {
              _showMessage(
                '已刷新本章',
                duration: const Duration(milliseconds: 2400),
              );
            }
          }
        }
      }
      return;
    }
    if (_chapterError != null) {
      final index = _failedIndex ?? _chapterIndex;
      await _clearChapterContentCache(index);
      if (!mounted || _leaving) return;
      setState(() => _refreshing = true);
      var ok = false;
      try {
        ok = await _retryChapter();
      } finally {
        if (mounted) {
          setState(() => _refreshing = false);
          if (ok && !_leaving && _chapterIndex == index) {
            _showMessage(
              '已刷新本章',
              duration: const Duration(milliseconds: 2400),
            );
          }
        }
      }
      return;
    }
    final index = _chapterIndex;
    final requestBefore = _chapterRequestId;
    setState(() {
      _refreshing = true;
      _refreshingInPlace = true;
    });
    var ok = false;
    try {
      await _clearChapterContentCache(index);
      if (!mounted || _leaving) return;
      ok = await _loadChapter(
        index,
        restoreOffset: _imageMode ? null : _currentCharOffset,
        restoreFraction: _restoreFractionForRefresh,
        keepContentOnError: true,
        liveOffset: _imageMode ? null : () => _currentCharOffset,
        liveFraction: () => _restoreFractionForRefresh,
      );
    } finally {
      if (mounted) {
        setState(() {
          _refreshing = false;
          _refreshingInPlace = false;
        });
        if (!_leaving) {
          if (ok && _chapterIndex == index) {
            _showMessage(
              '已刷新本章',
              duration: const Duration(milliseconds: 2400),
            );
          } else if (!ok && _chapterRequestId == requestBefore + 1) {
            _showMessage(
              '刷新失败，已保留当前内容，可再点刷新重试',
              duration: const Duration(seconds: 3),
              isError: true,
            );
          }
        }
      }
    }
  }

  void _restoreFocus(FocusNode? origin, FocusNode fallback) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || ModalRoute.of(context)?.isCurrent == false) return;
      if (origin?.context?.mounted == true && origin!.canRequestFocus) {
        origin.requestFocus();
      } else if (fallback.context?.mounted == true) {
        fallback.requestFocus();
      } else {
        _readerFocus.requestFocus();
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _showMessage(
    String message, {
    Duration duration = const Duration(seconds: 2),
    bool isError = false,
  }) {
    if (!mounted) return;
    final palette = _palette;
    // 失败 pill 用应用语义色 --error-ink / --surface，随纸张明暗取值。
    final modu = ModuPalette.forBrightness(_paper.brightness);
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          message,
          style: TextStyle(
            fontSize: 13.5,
            color: isError
                ? modu.surface
                : (palette.isDark ? palette.text : palette.onAccent),
            fontFamilyFallback: kShelfSansFallback,
          ),
        ),
        behavior: SnackBarBehavior.floating,
        backgroundColor: isError
            ? modu.errorInk
            : (palette.isDark ? palette.surface : palette.text),
        elevation: 0,
        margin: const EdgeInsets.fromLTRB(20, 0, 20, 18),
        duration: duration,
      ),
    );
  }

  // -------------------------------------------------------------------------
  // 下载与图片磁盘缓存
  // -------------------------------------------------------------------------

  /// 异步解析当前书源的 header（JSON 字符串；可能含 `@js:` 动态值，随后由
  /// `buildImageRequestHeaders` 过滤白名单并跳过 `@js:`）。拿不到时保持为空，
  /// 阅读页仍以图片块 `referer` 作为 Referer。
  Future<void> _loadImageSourceHeaders() async {
    // book.sourceUrl 是来源键（sourceKey），不一定是 URL；书源地址取
    // BookSource.bookSourceUrl，同源判断与 ReaderImageFlow.sourceUrl 均用它。
    final sourceKey = widget.book.sourceUrl.trim();
    Map<String, String>? headers;
    String sourceHost = '';
    if (sourceKey.isNotEmpty) {
      try {
        final source = await widget.controller.content.findSource(sourceKey);
        final bookSourceUrl = source?.bookSourceUrl.trim() ?? '';
        sourceHost = Uri.tryParse(bookSourceUrl)?.host ?? '';
        final raw = source?.header;
        if (raw != null && raw.trim().isNotEmpty) {
          final decoded = jsonDecode(raw);
          if (decoded is Map) {
            final parsed = <String, String>{};
            decoded.forEach((key, value) {
              if (key is String && value is String) parsed[key] = value;
            });
            if (parsed.isNotEmpty) headers = parsed;
          }
        }
      } catch (_) {
        headers = null;
      }
    }
    if (!mounted || widget.book.sourceUrl.trim() != sourceKey) return;
    if (_imageSourceHost != sourceHost ||
        !_sameImageSourceHeaders(_imageSourceHeaders, headers)) {
      setState(() {
        _imageSourceHost = sourceHost;
        _imageSourceHeaders = headers;
      });
    }
  }

  static bool _sameImageSourceHeaders(
    Map<String, String>? a,
    Map<String, String>? b,
  ) {
    if (a == null || b == null) return a == b;
    if (a.length != b.length) return false;
    for (final entry in a.entries) {
      if (b[entry.key] != entry.value) return false;
    }
    return true;
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      if (!_chromeVisible) {
        _toggleChrome();
      } else if (_isDesktop &&
          (_styleSideOpen == true || _speechSideOpen == true || _showTocSide)) {
        final wasStyle = _styleSideOpen == true;
        final wasSpeech = !wasStyle && _speechSideOpen == true;
        setState(() {
          _styleSideOpen = false;
          _tocSideOpen = false;
          _speechSideOpen = false;
        });
        _restoreFocus(
          wasStyle
              ? _styleReturnFocus
              : (wasSpeech ? _speechReturnFocus : _tocReturnFocus),
          wasStyle ? _styleFocus : (wasSpeech ? _speechFocus : _tocFocus),
        );
      } else {
        _handleBack();
      }
      return KeyEventResult.handled;
    }
    if (!_readerFocus.hasPrimaryFocus) return KeyEventResult.ignored;
    // F5：刷新当前章（与顶栏刷新按钮同一语义），桌面端快捷键入口。
    if (key == LogicalKeyboardKey.f5) {
      unawaited(_refresh());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowRight) {
      final direction = key == LogicalKeyboardKey.arrowRight ? 1 : -1;
      if (!_imageMode && _activeMode == ReaderPageMode.paged) {
        _turnPage(direction);
      } else {
        _jumpChapter(_chapterIndex + direction);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.pageDown ||
        key == LogicalKeyboardKey.pageUp ||
        key == LogicalKeyboardKey.space ||
        key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowDown) {
      final backwards =
          key == LogicalKeyboardKey.pageUp || key == LogicalKeyboardKey.arrowUp;
      final direction = backwards ? -1 : 1;
      if (!_imageMode && _activeMode == ReaderPageMode.paged) {
        _turnPage(direction);
      } else if (_scrollController.hasClients) {
        final position = _scrollController.position;
        final unit =
            key == LogicalKeyboardKey.arrowUp ||
                key == LogicalKeyboardKey.arrowDown
            ? 48.0
            : position.viewportDimension * 0.85;
        final target = (position.pixels + unit * direction)
            .clamp(0.0, position.maxScrollExtent)
            .toDouble();
        if (MediaQuery.disableAnimationsOf(context)) {
          position.jumpTo(target);
        } else {
          unawaited(
            position.animateTo(
              target,
              duration: ReaderMotion.fast,
              curve: ReaderMotion.enter,
            ),
          );
        }
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  bool get _isDesktop => MediaQuery.sizeOf(context).width >= 1200;
  bool get _showTocSide => _tocSideOpen ?? !_imageMode;
  AnimationStyle? get _sheetAnimation => MediaQuery.disableAnimationsOf(context)
      ? AnimationStyle.noAnimation
      : null;

  Future<void> _openToc({bool forceOpen = false, FocusNode? trigger}) async {
    final origin = trigger ?? FocusManager.instance.primaryFocus;
    if (_isDesktop) {
      final open = forceOpen || !_showTocSide;
      setState(() => _tocSideOpen = open);
      if (open) {
        _tocReturnFocus = origin;
      } else {
        _restoreFocus(origin, _tocFocus);
      }
      return;
    }
    final screen = MediaQuery.sizeOf(context);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: _palette.surface,
      barrierColor: ModuPalette.dialogScrim,
      sheetAnimationStyle: _sheetAnimation,
      elevation: 0,
      clipBehavior: Clip.antiAlias,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      constraints: BoxConstraints(
        maxWidth: screen.width < 600 ? screen.width : 560,
      ),
      builder: (sheetContext) => SizedBox(
        height: screen.height * 0.82,
        child: SafeArea(
          top: false,
          child: ListenableBuilder(
            listenable: _tocRevision,
            builder: (context, _) {
              if (!mounted) return const SizedBox.shrink();
              return Theme(
                data: buildModuTheme(brightness: _paper.brightness),
                child: _buildTocPanel(
                  onClose: () => Navigator.of(sheetContext).pop(),
                  closeOnSelect: true,
                ),
              );
            },
          ),
        ),
      ),
    );
    if (mounted) _restoreFocus(origin, _tocFocus);
  }

  /// 阅读页卸载时，移除由它弹出的样式面板路由（仅移除记录的那一条）。
  void _dismissStyleSheetRoute() {
    final route = _styleSheetRoute;
    _styleSheetRoute = null;
    if (route == null) return;
    final navigator = route.navigator;
    if (navigator == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (navigator.mounted && route.isActive) navigator.removeRoute(route);
    });
  }

  Future<void> _openStyle(FocusNode origin) async {
    if (_isDesktop) {
      setState(() {
        _styleSideOpen = !(_styleSideOpen ?? false);
      });
      if (_styleSideOpen == true) {
        _styleReturnFocus = origin;
      } else {
        _restoreFocus(origin, _styleFocus);
      }
      return;
    }
    // 记录打开弹层时的显示与偏好快照：弹层独立于父 State 生命周期，
    // 即使 ReaderPage 已卸载也不能再从父 State 读取 Theme/纸色。
    final screen = MediaQuery.sizeOf(context);
    final sheetBrightness = _brightness;
    final sheetPalette = _palette;
    var sheetSettings = _settings;
    var sheetPapers = _paperPreferences;
    final showPageMode = !_imageMode;
    ModalRoute<dynamic>? sheetRoute;
    _styleSheetRoute = null;
    try {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: sheetPalette.surface,
        barrierColor: ModuPalette.dialogScrim,
        sheetAnimationStyle: _sheetAnimation,
        elevation: 0,
        clipBehavior: Clip.antiAlias,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
        ),
        constraints: BoxConstraints(
          maxWidth: screen.width < 600 ? screen.width : 620,
          maxHeight: screen.height * 0.86,
        ),
        builder: (sheetContext) {
          sheetRoute = ModalRoute.of(sheetContext);
          if (sheetRoute != null) _styleSheetRoute = sheetRoute;
          return StatefulBuilder(
            builder: (context, setSheetState) {
              final paper = sheetPapers.forBrightness(sheetBrightness);
              return SafeArea(
                top: false,
                child: Theme(
                  data: buildModuTheme(brightness: paper.brightness),
                  child: ReaderStylePanel(
                    settings: sheetSettings,
                    palette: _paletteFor(sheetSettings, paper),
                    brightness: sheetBrightness,
                    paperPreferences: sheetPapers,
                    showPageMode: showPageMode,
                    onClose: () => Navigator.of(sheetContext).pop(),
                    onChanged: (settings) {
                      setSheetState(() => sheetSettings = settings);
                      _applySettings(settings);
                    },
                    onPaperPreferencesChanged: (preferences) {
                      setSheetState(() => sheetPapers = preferences);
                      _applyPaperPreferences(preferences);
                    },
                  ),
                ),
              );
            },
          );
        },
      );
    } finally {
      if (identical(_styleSheetRoute, sheetRoute)) _styleSheetRoute = null;
    }
    if (mounted) _restoreFocus(origin, _styleFocus);
  }

  // -------------------------------------------------------------------------
  // 多角色朗读
  // -------------------------------------------------------------------------

  /// 阅读页卸载时，移除由它弹出的朗读面板路由（仅移除记录的那一条）。
  void _dismissSpeechSheetRoute() {
    final route = _speechSheetRoute;
    _speechSheetRoute = null;
    if (route == null) return;
    final navigator = route.navigator;
    if (navigator == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (navigator.mounted && route.isActive) navigator.removeRoute(route);
    });
  }

  /// 打开多角色朗读面板：桌面宽度 ≥1200 为右侧栏（宽 316），其余为底部弹层
  /// （最大宽 620、最大高 86%，与样式面板一致）。
  Future<void> _openSpeech(FocusNode origin) async {
    // 面板打开前预加载角色名册（store 已有数据而控制器尚未加载时）。
    unawaited(_ensureSpeechCastLoaded());
    if (_isDesktop) {
      setState(() {
        final open = !(_speechSideOpen ?? false);
        _speechSideOpen = open;
        if (open) _speechReturnFocus = origin;
      });
      if (_speechSideOpen != true) _restoreFocus(origin, _speechFocus);
      return;
    }
    // 弹层独立于父 State 的生命周期：打开时快照纸色与设置，卸载后也不再从
    // 父 State 读取 Theme / 纸色。
    final screen = MediaQuery.sizeOf(context);
    final sheetPalette = _palette;
    final sheetBrightness = _paper.brightness;
    var sheetSettings = _settings;
    ModalRoute<dynamic>? sheetRoute;
    _speechSheetRoute = null;
    try {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: sheetPalette.surface,
        barrierColor: ModuPalette.dialogScrim,
        sheetAnimationStyle: _sheetAnimation,
        elevation: 0,
        clipBehavior: Clip.antiAlias,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
        ),
        constraints: BoxConstraints(
          maxWidth: screen.width < 600 ? screen.width : 620,
          maxHeight: screen.height * 0.86,
        ),
        builder: (sheetContext) {
          sheetRoute = ModalRoute.of(sheetContext);
          if (sheetRoute != null) _speechSheetRoute = sheetRoute;
          return StatefulBuilder(
            builder: (context, setSheetState) => SafeArea(
              top: false,
              child: Theme(
                data: buildModuTheme(brightness: sheetBrightness),
                child: ValueListenableBuilder<TtsServiceSettings>(
                  valueListenable: _ttsSettingsNotifier,
                  builder: (context, ttsSettings, _) => SpeechPanel(
                    controller: _speech,
                    settings: sheetSettings,
                    palette: sheetPalette,
                    serviceSettings: ttsSettings,
                    onOpenVoiceServices: () => unawaited(_openTtsServiceSheet()),
                    onSettingsChanged: (next) {
                      setSheetState(() => sheetSettings = next);
                      _applySettings(next);
                    },
                    onStartFromCurrent: _startSpeechFromCurrent,
                    onInterruptSpeech: _invalidateSpeechChapterRequest,
                    onClose: () => Navigator.of(sheetContext).pop(),
                  ),
                ),
              ),
            ),
          );
        },
      );
    } finally {
      if (identical(_speechSheetRoute, sheetRoute)) _speechSheetRoute = null;
    }
    if (mounted) _restoreFocus(origin, _speechFocus);
  }

  /// 桌面右侧栏里的朗读面板（设置变化经 [_applySettings] 回流并同步控制器）。
  Widget _buildSpeechPanel({required VoidCallback onClose}) {
    return SpeechPanel(
      controller: _speech,
      settings: _settings,
      palette: _palette,
      serviceSettings: _ttsSettings,
      onOpenVoiceServices: () => unawaited(_openTtsServiceSheet()),
      onSettingsChanged: _applySettings,
      onStartFromCurrent: _startSpeechFromCurrent,
      onInterruptSpeech: _invalidateSpeechChapterRequest,
      onClose: onClose,
    );
  }

  // -------------------------------------------------------------------------
  // 语音服务设置
  // -------------------------------------------------------------------------

  /// 读取持久化的 TTS 服务设置并同步到控制器（initState 后异步调用）。
  Future<void> _loadTtsSettings() async {
    final loaded = _normalizeTtsSettings(await _ttsSettingsStore.load());
    if (!mounted) return;
    _ttsSettings = loaded;
    _ttsSettingsNotifier.value = loaded;
    setState(() {});
  }

  /// 供 SpeechController 首次朗读/检测时惰性读取设置（避免 initState 就探测引擎）。
  Future<TtsServiceSettings> _loadTtsSettingsForController() async {
    final loaded = _normalizeTtsSettings(await _ttsSettingsStore.load());
    if (mounted) {
      _ttsSettings = loaded;
      _ttsSettingsNotifier.value = loaded;
    }
    return loaded;
  }

  /// 在线服务未获得隐私同意时回退到离线（已选包）或系统 TTS，避免未同意即联网。
  static TtsServiceSettings _normalizeTtsSettings(TtsServiceSettings next) {
    final online = next.provider == TtsProvider.edge ||
        next.provider == TtsProvider.openaiCompatible;
    if (online && !next.onlineConsent) {
      return next.copyWith(
        provider:
            next.offlinePackId != null ? TtsProvider.offline : TtsProvider.system,
      );
    }
    return next;
  }

  /// 语音服务设置变更：控制器即时生效 + 落盘 + 刷新面板。
  void _onTtsSettingsChanged(TtsServiceSettings next) {
    final normalized = _normalizeTtsSettings(next);
    _ttsSettings = normalized;
    _ttsSettingsNotifier.value = normalized;
    unawaited(_ttsSettingsStore.save(normalized));
    unawaited(_speech.setServiceSettings(normalized));
    if (mounted) setState(() {});
  }

  /// 当前引擎状态文案（服务设置面板的状态行 / 重新检测结果）。
  String _ttsEngineStatusText() {
    final kindName = _speech.engineKind.name;
    final base = switch (kindName) {
      'online' => '在线语音引擎可用',
      'offline' => '离线语音引擎可用',
      'systemVoice' => '系统语音引擎可用',
      _ => '静音跟读（无可用语音引擎）',
    };
    final message = _speech.statusMessage?.trim() ?? '';
    return message.isEmpty ? base : '$base：$message';
  }

  Future<String?> _readTtsApiKey() async {
    final credentials = _ttsCredentials;
    if (credentials == null) return null;
    try {
      final entry = await credentials.read(_ttsSettings.openaiApiKeyRef);
      return entry?.value;
    } catch (_) {
      return null;
    }
  }

  Future<void> _saveTtsApiKey(String apiKey) async {
    final credentials = _ttsCredentials;
    if (credentials == null) return;
    await credentials.write(_ttsSettings.openaiApiKeyRef, apiKey);
  }

  /// 打开「语音服务」设置面板（底部弹层）。
  Future<void> _openTtsServiceSheet() async {
    final screen = MediaQuery.sizeOf(context);
    final sheetPalette = _palette;
    final sheetBrightness = _paper.brightness;
    final animationStyle = _sheetAnimation;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: sheetPalette.surface,
      barrierColor: ModuPalette.dialogScrim,
      sheetAnimationStyle: animationStyle,
      elevation: 0,
      clipBehavior: Clip.antiAlias,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      constraints: BoxConstraints(
        maxWidth: screen.width < 600 ? screen.width : 620,
        maxHeight: screen.height * 0.88,
      ),
      builder: (sheetContext) => Theme(
        data: buildModuTheme(brightness: sheetBrightness),
        child: ValueListenableBuilder<TtsServiceSettings>(
          valueListenable: _ttsSettingsNotifier,
          builder: (context, settings, _) => ListenableBuilder(
            listenable: _speech,
            builder: (context, _) => TtsServiceSheet(
              settings: settings,
              palette: sheetPalette,
              offlineStore: _ttsOfflinePacks,
              statusText: _ttsEngineStatusText(),
              onSettingsChanged: _onTtsSettingsChanged,
              onRefreshAvailability: () async {
                await _speech.refreshEngineAvailability();
                if (!mounted) return null;
                return _ttsEngineStatusText();
              },
              loadApiKey: _readTtsApiKey,
              saveApiKey: _saveTtsApiKey,
            ),
          ),
        ),
      ),
    );
  }

  /// 使进行中的自动下一章请求失效（用户打断 / 切章 / 换源 / 进后台 / 退出）。
  void _invalidateSpeechChapterRequest() {
    _speechChapterToken++;
  }

  /// 清空未朗读着色缓存（换书 / 换源时）。
  void _resetDisplaySegmentsForNewContent() {
    _displaySegments = const <SpeechSegment>[];
    _displaySignature = '';
    _displayChapterIndex = -1;
    _displayTintCast = null;
    _displayCast = null;
    _syncedSpeechCast = null;
  }

  /// 内容签名：长度 + 固定步长采样哈希 + 首尾字符，用于校验段偏移仍对应当前章。
  static String _contentSignature(String text) {
    if (text.isEmpty) return '';
    var hash = 0;
    final step = text.length <= 64 ? 1 : text.length ~/ 64;
    for (var i = 0; i < text.length; i += step) {
      hash = (hash * 31 + text.codeUnitAt(i)) & 0x7fffffff;
    }
    hash = (hash * 31 + text.length) & 0x7fffffff;
    return '${text.length}:$hash:${text.codeUnitAt(0)}:${text.codeUnitAt(text.length - 1)}';
  }

  /// 页面缓存的对白段（仅当签名与章号都对应当前正文时有效）。
  List<SpeechSegment> get _pageDisplaySegments {
    if (_displaySegments.isEmpty) return const <SpeechSegment>[];
    final content = _chapter?.normalizedContent ?? '';
    if (content.isEmpty) return const <SpeechSegment>[];
    if (_displayChapterIndex != _chapterIndex) return const <SpeechSegment>[];
    if (_displaySignature != _contentSignature(content)) {
      return const <SpeechSegment>[];
    }
    return _displaySegments;
  }

  /// 按当前章正文与内存名册重算展示段（纯内存分析，不保存、不启动引擎）。
  void _rebuildDisplaySegments() {
    final content = _chapter?.normalizedContent ?? '';
    if (!_settings.castTint || content.trim().isEmpty) {
      _displaySegments = const <SpeechSegment>[];
      _displaySignature = '';
      _displayChapterIndex = -1;
      _displayTintCast = null;
      return;
    }
    final cast = _displayCast ?? CastDocument.empty(widget.book.id);
    final analysis = const CastResolver().analyze(
      content: content,
      chapterIndex: _chapterIndex,
      cast: cast,
    );
    _displaySegments = analysis.segments;
    _displayTintCast = analysis.cast;
    _displaySignature = _contentSignature(content);
    _displayChapterIndex = _chapterIndex;
  }

  /// 预加载角色名册供未朗读着色使用（只用 store 已有数据；失败按空名册分析）。
  Future<void> _loadDisplayCast() async {
    final bookId = widget.book.id;
    CastDocument stored;
    try {
      stored = await _castStore.load(bookId);
    } catch (_) {
      stored = CastDocument.empty(bookId);
    }
    if (!mounted || widget.book.id != bookId) return;
    // 朗读中控制器名册为准，由 _onSpeechChanged 同步。
    if (_speech.hasContent) return;
    if (stored.characters.isEmpty && stored.overrides.isEmpty) return;
    _displayCast = stored;
    if (_settings.castTint) {
      setState(_rebuildDisplaySegments);
    }
  }

  /// 段偏移与文本是否仍落在当前正文内（过滤旧章 / 旧源残留的段）。
  static bool _segmentMatchesContent(SpeechSegment segment, String content) {
    if (segment.start < 0 || segment.end < segment.start) return false;
    if (segment.end > content.length) return false;
    return content.substring(segment.start, segment.end) == segment.text;
  }

  static bool _segmentsMatchContent(
    List<SpeechSegment> segments,
    String content,
  ) {
    if (segments.isEmpty) return false;
    return _segmentMatchesContent(segments.first, content) &&
        _segmentMatchesContent(segments[segments.length ~/ 2], content) &&
        _segmentMatchesContent(segments.last, content);
  }

  /// 朗读状态变化：重绘（底栏按钮激活态、当前句高亮、小进度行与自动翻页）。
  void _onSpeechChanged() {
    if (!mounted) return;
    // 停止 / 暂停 / 上一句 / 下一句使 state 离开缓冲态：自动下一章请求失效。
    if (_speech.state != SpeechPlaybackState.buffering) {
      _invalidateSpeechChapterRequest();
    }
    final cast = _speech.cast;
    if (!identical(cast, _syncedSpeechCast)) {
      _syncedSpeechCast = cast;
      if (cast.bookId == widget.book.id &&
          (_speech.hasContent ||
              cast.characters.isNotEmpty ||
              cast.overrides.isNotEmpty)) {
        // 控制器名册（分析结果 / 用户编辑）是权威来源，同步给未朗读着色。
        _displayCast = cast;
        _rebuildDisplaySegments();
      }
    }
    setState(() {});
  }

  /// 当前句变化钩子：分页模式自动跳到当前句所在页，滚动模式把当前句滚入视口。
  ///
  /// 高亮与小进度行由 [_onSpeechChanged] 触发的重建读取当前句；这里只处理
  /// 需要改变阅读位置的自动翻页 / 滚动。
  void _handleSpeechSegmentChanged(SpeechSegment? segment) {
    if (!mounted || segment == null) return;
    if (_speech.chapterIndex != _chapterIndex) return;
    final mode = _activeMode;
    if (mode == ReaderPageMode.scroll) {
      _scrollSpeechSegmentIntoView(segment);
      return;
    }
    if (mode != ReaderPageMode.paged) return;
    _pageToSpeechSegment(segment);
  }

  /// 分页模式：当前句不在当前可见跨页时跳到它所在页，并同步进度偏移。
  ///
  /// 分页尚未生成（刚切章）时只把锚点放到当前句起点，下一次分页按偏移定位。
  void _pageToSpeechSegment(SpeechSegment segment) {
    final pagination = _pagination;
    if (pagination == null || pagination.pageCount == 0) {
      if (_pendingOffset != segment.start) {
        setState(() => _pendingOffset = segment.start);
      }
      return;
    }
    final columns = _layoutColumns > 0 ? _layoutColumns : 1;
    final target = pagination
        .pageIndexForOffset(segment.start)
        .clamp(0, pagination.pageCount - 1)
        .toInt();
    final current = _pageIndex.clamp(0, pagination.pageCount - 1).toInt();
    if (current ~/ columns == target ~/ columns) return;
    final offset = pagination.offsetForPage(target);
    setState(() {
      _turnDirection = target > current ? 1 : -1;
      _pageIndex = target;
      _pendingOffset = offset;
    });
    unawaited(_persistProgress());
  }

  /// 滚动模式：按当前句在章内的字符比例近似滚动到可视区域。
  ///
  /// 当前句已在视口中段时不移动，避免每次自动推进都抖动；只做位置跳转，
  /// 不播放动画，减少动效下也安全。
  void _scrollSpeechSegmentIntoView(SpeechSegment segment) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _leaving) return;
      if (_activeMode != ReaderPageMode.scroll || _imageMode) return;
      if (_speech.chapterIndex != _chapterIndex) return;
      if (!_scrollController.hasClients) return;
      final position = _scrollController.position;
      if (position.maxScrollExtent <= 0) return;
      final length = _chapter?.charLength ?? 0;
      if (length <= 0) return;
      final fraction = (segment.start / length).clamp(0.0, 1.0).toDouble();
      final target = (fraction * position.maxScrollExtent)
          .clamp(0.0, position.maxScrollExtent)
          .toDouble();
      final viewport = position.viewportDimension;
      final current = position.pixels;
      if (target >= current + viewport * 0.12 &&
          target <= current + viewport * 0.88) {
        return;
      }
      final destination = (target - viewport * 0.35)
          .clamp(0.0, position.maxScrollExtent)
          .toDouble();
      if ((destination - current).abs() < 1) return;
      _scrollController.jumpTo(destination);
    });
  }

  /// 当前章朗读中的当前句（播放 / 暂停且章节一致）；停止或切章后为 null。
  SpeechSegment? get _speechCurrentSegment {
    final state = _speech.state;
    if (state != SpeechPlaybackState.playing &&
        state != SpeechPlaybackState.paused) {
      return null;
    }
    if (_speech.chapterIndex != _chapterIndex) return null;
    final segment = _speech.currentSegment;
    if (segment == null) return null;
    final content = _chapter?.normalizedContent ?? '';
    if (!_segmentMatchesContent(segment, content)) return null;
    return segment;
  }

  /// 小进度行朗读版左侧文案：`角色名 · 当前句节选`（去换行，超过 14 字截断）。
  String _speechProgressLabel(SpeechSegment segment) {
    final speaker = _speech.cast.speakerLabel(segment.speakerId);
    final compact = segment.text.replaceAll(RegExp(r'\s+'), '');
    final excerpt = compact.characters.length > 14
        ? '${compact.characters.take(14)}…'
        : compact;
    return '$speaker · $excerpt';
  }

  /// 当前章正文装饰（当前句高亮 + 角色着色）；没有可装饰内容时返回 null。
  ///
  /// 着色只凭 `speakerId != null`（override 把旁白句改派给角色后同样着色；
  /// 旁白 / 未归属不着色）。朗读中优先控制器当前章分段；未朗读或已停止时用
  /// 页面按当前正文分析的展示段（castTint 开启才着色）；两者都要通过内容校验。
  _ReadingDecorations? _speechDecorations(ReaderThemePalette palette) {
    final highlight = _speechCurrentSegment;
    final content = _chapter?.normalizedContent ?? '';
    final controllerUsable =
        _speech.hasContent &&
        _speech.chapterIndex == _chapterIndex &&
        _segmentsMatchContent(_speech.segments, content);
    final pageSegments = _settings.castTint
        ? _pageDisplaySegments
        : const <SpeechSegment>[];
    final List<SpeechSegment> segments;
    CastDocument? tintCast;
    if (_settings.castTint && controllerUsable) {
      segments = _speech.segments;
      tintCast = _speech.cast;
    } else if (pageSegments.isNotEmpty) {
      segments = pageSegments;
      tintCast = _displayTintCast ?? _displayCast;
    } else {
      segments = const <SpeechSegment>[];
    }
    final tintColors = <String, Color>{};
    final tintRuns = <_TintRun>[];
    if (segments.isNotEmpty) {
      final characters = tintCast?.characters ?? const <CharacterProfile>[];
      for (final segment in segments) {
        final speakerId = segment.speakerId;
        if (speakerId == null || speakerId.isEmpty) continue;
        if (segment.end <= segment.start) continue;
        if (!tintColors.containsKey(speakerId)) {
          final index = characters.indexWhere((c) => c.id == speakerId);
          tintColors[speakerId] = castTintColorFor(
            index >= 0 ? index : _stableSpeakerColorIndex(speakerId),
            isDark: palette.isDark,
          );
        }
        tintRuns.add(
          _TintRun(segment.start, segment.end, tintColors[speakerId]!),
        );
      }
      tintRuns.sort((a, b) => a.start.compareTo(b.start));
    }
    if (highlight == null && tintRuns.isEmpty) return null;
    return _ReadingDecorations(
      highlightStart: highlight?.start,
      highlightEnd: highlight?.end,
      highlightColor: palette.accent.withValues(
        alpha: palette.isDark ? 0.24 : 0.14,
      ),
      tintRuns: tintRuns,
    );
  }

  /// 页面设置变化时把语速 / 自动下一章同步到朗读控制器。
  void _syncSpeechSettings(ReaderSettings previous, ReaderSettings next) {
    if (next.speechRate != previous.speechRate) {
      _speech.setRate(next.speechRate);
    }
    if (next.speechAutoNextChapter != previous.speechAutoNextChapter) {
      _speech.setAutoNextChapter(next.speechAutoNextChapter);
    }
  }

  /// 从当前章与当前阅读位置开始朗读（面板 idle / 已停止状态点「播放」）。
  void _startSpeechFromCurrent() {
    _invalidateSpeechChapterRequest();
    final chapter = _chapter;
    if (chapter == null || _chapterLoading) {
      _showMessage('章节还在加载，请稍候再试');
      return;
    }
    final content = chapter.normalizedContent;
    if (content.trim().isEmpty) {
      _showMessage('本章暂无可朗读的正文');
      return;
    }
    unawaited(
      _speech.start(
        chapterIndex: _chapterIndex,
        content: content,
        fromCharOffset: _currentCharOffset,
      ),
    );
  }

  /// 控制器读完当前章请求下一章（自动下一章）：复用现有章节加载，成功后续播。
  void _onSpeechRequestChapter(int next) {
    unawaited(_continueSpeechOnChapter(next));
  }

  Future<void> _continueSpeechOnChapter(int next) async {
    final toc = _toc;
    if (toc == null || next < 0 || next >= toc.length) {
      // 已是最后一章（或目录缺失）：结束缓冲态，回到 idle。
      await _speech.stop();
      return;
    }
    final token = ++_speechChapterToken;
    final applied = await _loadChapter(next, restoreOffset: 0, forSpeech: true);
    if (!mounted || _leaving) return;
    // 加载期间用户停止 / 上一句 / 试听 / 手动切章 / 进后台 / 退出：令牌失效。
    final stale = token != _speechChapterToken;
    final chapter = _chapter;
    if (stale || !applied || chapter == null || _chapterIndex != next) {
      // 加载失败、被新的加载取代或请求已失效：不启动下一章，复位朗读状态。
      if (_speech.state == SpeechPlaybackState.buffering) {
        await _speech.stop();
      }
      return;
    }
    // 已不在缓冲态（用户已停止 / 暂停 / 试听等）：不自动续播。
    if (_speech.state != SpeechPlaybackState.buffering) return;
    await _speech.start(chapterIndex: next, content: chapter.normalizedContent);
  }

  /// 面板打开前预加载角色名册：store 已有数据而控制器尚未加载过时补上，
  /// 不覆盖已由 start() 加载 / 分析好的名册，也不重复保存空文档。
  Future<void> _ensureSpeechCastLoaded() async {
    if (_speech.hasContent || _speech.cast.characters.isNotEmpty) return;
    final CastDocument stored;
    try {
      stored = await _castStore.load(widget.book.id);
    } catch (_) {
      return;
    }
    if (!mounted) return;
    if (stored.characters.isEmpty && stored.overrides.isEmpty) return;
    // 等待期间可能已点播放由 start() 自行加载（或用户已编辑）：不覆盖。
    if (_speech.hasContent ||
        _speech.cast.characters.isNotEmpty ||
        _speech.cast.overrides.isNotEmpty) {
      return;
    }
    await _speech.updateCast(stored);
  }

  // -------------------------------------------------------------------------
  // 滚动模式
  // -------------------------------------------------------------------------

  bool _onScrollNotification(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    final metrics = notification.metrics;
    if (metrics.maxScrollExtent <= 0) return false;
    final fraction = (metrics.pixels / metrics.maxScrollExtent)
        .clamp(0.0, 1.0)
        .toDouble();
    if ((fraction - _scrollFraction).abs() < 0.0002) return false;
    _scrollFraction = fraction;
    _scrollFractionNotifier.value = fraction;
    final length = _chapter?.charLength ?? 0;
    _scrollCharOffset = (fraction * length).round();
    unawaited(_persistProgress());
    return false;
  }

  void _applyScrollRestore() {
    if (!mounted) return;
    final chapter = _chapter;
    if (chapter == null) return;
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    if (position.maxScrollExtent <= 0) {
      // 整章不足一屏：视为已读完整章。
      _scrollFraction = 1;
      _scrollFractionNotifier.value = 1;
      _scrollCharOffset = chapter.charLength;
      unawaited(_persistProgress());
      return;
    }
    final target =
        (_scrollRestoreFraction.clamp(0.0, 1.0)) * position.maxScrollExtent;
    _scrollController.jumpTo(target);
  }

  // -------------------------------------------------------------------------
  // 构建
  // -------------------------------------------------------------------------

  String get _chapterTitle {
    final toc = _toc;
    if (toc != null && _chapterIndex >= 0 && _chapterIndex < toc.length) {
      return toc[_chapterIndex].title;
    }
    return _chapter?.title ?? '';
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final mode = _resolvedModeFor(_settings, size.width);
    if (!_imageMode) _syncMode(mode);
    final palette = _palette;
    final compactLandscape = size.width >= 600 && size.height <= 560;

    return PopScope(
      canPop: !_isTrial && widget.onBack == null,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) {
          unawaited(widget.controller.flush());
        } else if (!_leaving) {
          _handleBack();
        }
      },
      child: Theme(
        data: buildModuTheme(brightness: _paper.brightness),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final reveal = _buildThemeRevealOverlay(constraints.biggest);
            return Stack(
              fit: StackFit.expand,
              children: [
                RepaintBoundary(
                  key: _revealHostKey,
                  child: Scaffold(
                    backgroundColor: palette.background,
                    resizeToAvoidBottomInset: false,
                    body: SafeArea(
                      child: Focus(
                        focusNode: _readerFocus,
                        autofocus: true,
                        onKeyEvent: _handleKeyEvent,
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Expanded(
                              child: _buildReaderColumn(
                                mode,
                                palette,
                                compactLandscape: compactLandscape,
                              ),
                            ),
                            if (_isDesktop && _showTocSide) ...[
                              VerticalDivider(
                                width: 1,
                                thickness: 1,
                                color: palette.divider,
                              ),
                              SizedBox(
                                width: 360,
                                child: _buildTocPanel(
                                  onClose: () {
                                    setState(() => _tocSideOpen = false);
                                    _restoreFocus(_tocReturnFocus, _tocFocus);
                                  },
                                ),
                              ),
                            ],
                            if (_isDesktop && _styleSideOpen == true) ...[
                              VerticalDivider(
                                width: 1,
                                thickness: 1,
                                color: palette.divider,
                              ),
                              SizedBox(
                                width: 316,
                                child: _buildStylePanel(
                                  onClose: () {
                                    setState(() => _styleSideOpen = false);
                                    _restoreFocus(
                                      _styleReturnFocus,
                                      _styleFocus,
                                    );
                                  },
                                ),
                              ),
                            ],
                            if (_isDesktop && _speechSideOpen == true) ...[
                              VerticalDivider(
                                width: 1,
                                thickness: 1,
                                color: palette.divider,
                              ),
                              SizedBox(
                                width: 316,
                                child: _buildSpeechPanel(
                                  onClose: () {
                                    setState(() => _speechSideOpen = false);
                                    _restoreFocus(
                                      _speechReturnFocus,
                                      _speechFocus,
                                    );
                                  },
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                ?reveal,
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildStylePanel({
    required VoidCallback onClose,
    VoidCallback? onPanelChanged,
  }) {
    return ReaderStylePanel(
      settings: _settings,
      palette: _palette,
      brightness: _brightness,
      paperPreferences: _paperPreferences,
      onChanged: (settings) {
        _applySettings(settings);
        onPanelChanged?.call();
      },
      onPaperPreferencesChanged: (preferences) {
        _applyPaperPreferences(preferences);
        onPanelChanged?.call();
      },
      showPageMode: !_imageMode,
      onClose: onClose,
    );
  }

  Widget _buildTocPanel({
    required VoidCallback onClose,
    bool closeOnSelect = false,
  }) {
    return ReaderTocPanel(
      toc: _toc ?? const <ChapterInfo>[],
      currentIndex: _chapterIndex,
      palette: _palette,
      bookTitle: widget.book.title,
      loading: _tocLoading,
      error: _tocError,
      jumpingIndex: _jumpingIndex,
      bookmarks: widget.controller.bookmarksFor(widget.book.id).toSet(),
      onClose: onClose,
      onRetry: _tocErrorCanRetry ? () => unawaited(_loadInitial()) : null,
      onRefresh: _refreshToc,
      errorFooter: SourceLogButton(log: _log, filter: '目录'),
      onSelect: (index) {
        if (_chapterLoading) return;
        if (closeOnSelect) onClose();
        if (index != _chapterIndex || _chapter == null) _jumpChapter(index);
      },
    );
  }

  Widget _buildReaderColumn(
    ReaderPageMode mode,
    ReaderThemePalette palette, {
    required bool compactLandscape,
  }) {
    // 原地刷新（_refreshingInPlace）保持 chrome 现状：刷新中不应弹出顶/底栏。
    // 首次加载、切章加载与错误态加载仍显示 chrome。
    final chromeVisible =
        _chromeVisible ||
        _chapter == null ||
        (_chapterLoading && !_refreshingInPlace) ||
        _chapterError != null;
    final bottom = _buildBottomBar(
      palette,
      mode,
      compactLandscape: compactLandscape,
    );
    final topRegion = _ChromeRegion(
      key: const ValueKey('reader-top-chrome'),
      visible: chromeVisible,
      slideOffset: const Offset(0, -0.19),
      child: _imageMode
          ? _buildImageHeader(palette)
          : _buildTopBar(palette, compactLandscape: compactLandscape),
    );
    final bottomRegion = _ChromeRegion(
      key: const ValueKey('reader-bottom-dock'),
      visible: chromeVisible,
      slideOffset: const Offset(0, 0.18),
      child: _imageMode
          ? _buildImageControls(palette, bottom)
          : _buildTextDock(palette, bottom, compactLandscape: compactLandscape),
    );
    // 正文子树挂 GlobalKey：菜单显隐只改浮层可见性，不重建正文、不换结构。
    // 刷新入口为顶栏独立按钮（点按刷新当前章），正文区不再包裹下拉刷新。
    final body = KeyedSubtree(
      key: _bodyHostKey,
      child: KeyedSubtree(
        key: const ValueKey('reader-content-body'),
        child: _buildBodyArea(mode: mode),
      ),
    );
    if (_imageMode) {
      // 图文阅读维持原有分层：菜单可见时让出顶/底栏高度，隐藏时图片铺满整屏。
      if (chromeVisible) {
        return Column(
          children: [
            topRegion,
            Expanded(child: body),
            bottomRegion,
          ],
        );
      }
      return Stack(
        children: [
          Positioned.fill(child: body),
          Positioned(top: 0, left: 0, right: 0, child: topRegion),
          Positioned(left: 0, right: 0, bottom: 0, child: bottomRegion),
        ],
      );
    }
    // 文字阅读始终用同一个 Stack：正文只让出固定的一行小进度高度，顶栏、
    // 底栏与小进度都是浮层。菜单显隐只改透明度与位移，正文约束、分页键、
    // 字符锚点与滚动偏移都不变（分页不再因菜单显隐重新分页）。
    return Stack(
      children: [
        Positioned.fill(
          child: Padding(
            padding: const EdgeInsets.only(bottom: _smallProgressHeight),
            child: body,
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: _buildSmallProgress(
            palette,
            mode: mode,
            visible: !chromeVisible,
          ),
        ),
        Positioned(top: 0, left: 0, right: 0, child: topRegion),
        Positioned(left: 0, right: 0, bottom: 0, child: bottomRegion),
      ],
    );
  }

  /// 菜单收起时底部一行小进度：左章节名、右章内页码与全书百分比。
  ///
  /// 与菜单交替淡入：菜单展开时不显示，内容不响应点击。
  Widget _buildSmallProgress(
    ReaderThemePalette palette, {
    required ReaderPageMode mode,
    required bool visible,
  }) {
    final toc = _toc ?? const <ChapterInfo>[];
    final total = toc.length;
    // 朗读中把左侧章节名换成「角色名 · 当前句节选」；停止后恢复章节名。
    final activeSegment = _speechCurrentSegment;
    final chapterTitle = activeSegment == null
        ? _chapterTitle
        : _speechProgressLabel(activeSegment);
    final Widget content;
    if (mode == ReaderPageMode.scroll) {
      // 滚动模式没有稳定页号：只显示章名与全书百分比。
      content = ValueListenableBuilder<double>(
        valueListenable: _scrollFractionNotifier,
        builder: (context, fraction, _) {
          final bookFraction = total > 0
              ? ((_chapterIndex + fraction) / total)
                    .clamp(0.0, 1.0)
                    .toDouble()
              : null;
          return _SmallProgressRow(
            palette: palette,
            chapterTitle: chapterTitle,
            progressText: bookFraction == null
                ? ''
                : _percentWithDecimal(bookFraction),
          );
        },
      );
    } else {
      final pagination = _pagination;
      final columns = _layoutColumns;
      final pageCount = pagination?.pageCount ?? 0;
      final current = pageCount > 0 ? _pageIndex.clamp(0, pageCount - 1) : 0;
      final String pageText;
      if (pagination == null || pageCount == 0) {
        pageText = '';
      } else if (columns == 2) {
        final first = (current ~/ 2) * 2;
        final last = math.min(first + 1, pageCount - 1);
        pageText = first == last
            ? '${first + 1}/$pageCount'
            : '${first + 1}–${last + 1}/$pageCount';
      } else {
        pageText = '${current + 1}/$pageCount';
      }
      // 分页在布局阶段完成，首帧可能还没有 _pagination：与底栏一致按当前
      // 章节与字符偏移估算全书进度，避免误显示 0%。
      final double? fraction;
      if (pagination != null && total > 0) {
        fraction =
            ((_chapterIndex + pagination.fractionForPage(current)) / total)
                .clamp(0.0, 1.0)
                .toDouble();
      } else if (total > 0) {
        final chapterLength = _chapter?.charLength ?? 0;
        final chapterFraction = chapterLength > 0
            ? (_pendingOffset / chapterLength).clamp(0.0, 1.0).toDouble()
            : 0.0;
        fraction = ((_chapterIndex + chapterFraction) / total)
            .clamp(0.0, 1.0)
            .toDouble();
      } else {
        fraction = null;
      }
      content = _SmallProgressRow(
        palette: palette,
        chapterTitle: chapterTitle,
        progressText: <String>[
          if (pageText.isNotEmpty) pageText,
          if (fraction != null) _percentWithDecimal(fraction),
        ].join(' '),
      );
    }
    return _ChromeRegion(
      key: const ValueKey('reader-small-progress'),
      visible: visible,
      slideOffset: const Offset(0, 0.25),
      acceptInput: false,
      child: SizedBox(height: _smallProgressHeight, child: content),
    );
  }

  Widget _buildTopBar(
    ReaderThemePalette palette, {
    required bool compactLandscape,
  }) {
    final canBookmark =
        _chapter != null &&
        !_chapterLoading &&
        (widget.controller.isInShelf(widget.book.id) || _isTrial);
    final bookmarked = widget.controller
        .bookmarksFor(widget.book.id)
        .contains(_chapterIndex);
    final backLabel = _isTrial || widget.initialChapterIndex != null
        ? '返回来处'
        : '返回书架';
    return Material(
      color: palette.background,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: SizedBox(
          height: compactLandscape ? 54 : 75,
          child: LayoutBuilder(
            builder: (context, constraints) {
              // 顶栏按钮多时按可用宽度收缩触控区（下限 24），为书名保留至少
              // 48 逻辑像素：窄屏加下载入口与刷新按钮后也不把标题挤没或让
              // 整行溢出。刷新按钮固定 44×44 热区（不压缩），单独从可用
              // 宽度里预留。
              const double backSize = 48;
              const double refreshSize = kModuMinTapTarget;
              const double logWidth = 40;
              const double titleMinWidth = 48;
              final actionCount =
                  (_isTrial ? 1 : 0) +
                  (widget.onSwitchSource != null ? 1 : 0) +
                  (widget.onDownload != null ? 1 : 0) +
                  2 + // 夜间主题 + 本章书签
                  (widget.onOpenDetails != null ? 1 : 0);
              final fit =
                  (constraints.maxWidth -
                      backSize -
                      refreshSize -
                      logWidth -
                      titleMinWidth) /
                  actionCount;
              final actionSize = fit.clamp(24.0, kModuMinTapTarget).toDouble();
              return Row(
                children: [
                  _ChromeButton(
                    icon: Icons.arrow_back_rounded,
                    tooltip: backLabel,
                    palette: palette,
                    onTap: () => _handleBack(trigger: _backFocus),
                    focusNode: _backFocus,
                    size: backSize,
                  ),
                  Expanded(
                    child: Tooltip(
                      message: widget.book.title,
                      excludeFromSemantics: true,
                      child: Text(
                        widget.book.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 13,
                          color: palette.text,
                          fontFamilyFallback: kReaderSerifFallback,
                        ),
                      ),
                    ),
                  ),
                  if (_isTrial)
                    _ChromeButton(
                      icon: Icons.add_rounded,
                      tooltip: '加入书架',
                      palette: palette,
                      size: actionSize,
                      onTap: _shelfCommitPending || !_canAddTrial
                          ? null
                          : () => unawaited(_addTrial()),
                    ),
                  if (widget.onSwitchSource != null)
                    _ChromeButton(
                      icon: Icons.swap_horiz_rounded,
                      tooltip: '换源',
                      palette: palette,
                      size: actionSize,
                      onTap: () => widget.onSwitchSource?.call(widget.book),
                    ),
                  if (widget.onDownload != null)
                    _ChromeButton(
                      key: const ValueKey<String>('reader-download-button'),
                      icon: Icons.download_rounded,
                      tooltip: '下载整本',
                      palette: palette,
                      size: actionSize,
                      onTap: () => widget.onDownload?.call(widget.book),
                    ),
                  _ChromeButton(
                    key: _nightButtonKey,
                    icon: _brightness == Brightness.dark
                        ? Icons.light_mode_outlined
                        : Icons.dark_mode_outlined,
                    tooltip: '切换阅读夜间主题',
                    palette: palette,
                    size: actionSize,
                    onTap: _toggleNight,
                  ),
                  _ChromeButton(
                    icon: bookmarked
                        ? Icons.bookmark_rounded
                        : Icons.bookmark_border_rounded,
                    tooltip: bookmarked ? '移除本章书签' : '添加本章书签',
                    palette: palette,
                    active: bookmarked,
                    size: actionSize,
                    onTap: canBookmark && !_bookmarkPending
                        ? () => unawaited(_toggleBookmark())
                        : null,
                  ),
                  _buildRefreshButton(palette),
                  if (widget.onOpenDetails != null)
                    _ChromeButton(
                      icon: Icons.more_horiz_rounded,
                      tooltip: '查看书籍详情',
                      palette: palette,
                      size: actionSize,
                      onTap: () => widget.onOpenDetails?.call(widget.book),
                    ),
                  // 40 宽只为窄屏留出标题空间：顶栏按钮多时不让标题被挤没或整行溢出。
                  SizedBox(
                    width: logWidth,
                    child: SourceLogButton(log: _log, compact: true),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  /// 顶栏独立刷新按钮（图文与文字共用）：点按刷新当前章。
  ///
  /// 刷新中 / 目录加载中 / 章节加载中禁用，避免重复触发；点击只清当前章
  /// 正文缓存并重载当前章，保留阅读位置。
  Widget _buildRefreshButton(ReaderThemePalette palette) {
    return _RefreshButton(
      key: const ValueKey<String>('reader-refresh-button'),
      palette: palette,
      size: kModuMinTapTarget,
      refreshing: _refreshing,
      enabled: !_refreshing && !_tocLoading && !_chapterLoading && !_leaving,
      onTap: () => unawaited(_refresh()),
    );
  }

  Widget _buildImageHeader(ReaderThemePalette palette) {
    final title = _chapterTitle;
    final gap = (MediaQuery.sizeOf(context).width * 0.015)
        .clamp(4.0, 16.0)
        .toDouble();
    return Material(
      color: palette.background,
      child: DecoratedBox(
        key: const ValueKey('reader-image-toolbar'),
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: palette.divider)),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              _readerTextButton(
                palette,
                '返回',
                () => _handleBack(trigger: _backFocus),
                focusNode: _backFocus,
              ),
              SizedBox(width: gap),
              // 标题即目录入口：顶栏只保留「返回 | 标题 | 刷新 | 更多」，
              // 章节信息不再在标题、目录按钮与章节下拉里重复三遍。
              Expanded(
                child: Semantics(
                  header: true,
                  liveRegion: true,
                  child: Tooltip(
                    message: title,
                    excludeFromSemantics: true,
                    child: InkWell(
                      key: const ValueKey('reader-image-title-toc'),
                      onTap: () => unawaited(_openToc(trigger: _tocFocus)),
                      borderRadius: BorderRadius.circular(8),
                      child: SizedBox(
                        height: kModuMinTapTarget,
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: palette.text,
                              fontSize:
                                  (MediaQuery.sizeOf(context).width * 0.024)
                                      .clamp(13.0, 18.0)
                                      .toDouble(),
                              height: 1.4,
                              fontWeight: FontWeight.w600,
                              fontFamilyFallback: kReaderSerifFallback,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              SizedBox(width: gap),
              _buildRefreshButton(palette),
              _buildImageMenu(palette),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildImageMenu(ReaderThemePalette palette) {
    final inShelf = widget.controller.isInShelf(widget.book.id);
    final toc = _toc ?? const <ChapterInfo>[];
    final chapterUrl = toc.isEmpty ? '' : toc[_chapterIndex].url;
    // 仅真实 bookSourceUrl 可辨认时展示网址；内部键缺失时展示缺源文案。
    final sourceName = _sourceName.isNotEmpty
        ? _sourceName
        : sourceFallbackLabel(_sourceUrl, widget.book.sourceUrl);
    return PopupMenuButton<_ImageMenu>(
      tooltip: '更多',
      icon: Icon(Icons.more_horiz_rounded, color: palette.text),
      iconSize: 20,
      style: _readerIconStyle(palette),
      popUpAnimationStyle: _sheetAnimation,
      onSelected: (action) {
        switch (action) {
          case _ImageMenu.details:
            widget.onOpenDetails?.call(widget.book);
          case _ImageMenu.switchSource:
            widget.onSwitchSource?.call(widget.book);
          case _ImageMenu.download:
            // 下载统一由外部 [ReaderPage.onDownload] 打开整本下载面板；
            // 未注入回调时菜单不展示下载入口。
            widget.onDownload?.call(widget.book);
          case _ImageMenu.downloadBook:
            widget.onDownload?.call(widget.book);
          case _ImageMenu.night:
            _toggleNight();
          case _ImageMenu.add:
            unawaited(_addTrial());
          case _ImageMenu.adjust:
            unawaited(_openImageAdjust());
          case _ImageMenu.style:
            unawaited(_openStyle(_styleFocus));
        }
      },
      itemBuilder: (context) => [
        PopupMenuItem<_ImageMenu>(
          enabled: false,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 240),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  widget.book.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: palette.text,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (chapterUrl.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Tooltip(
                    message: chapterUrl,
                    excludeFromSemantics: true,
                    child: Text(
                      chapterUrl,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: palette.secondaryText,
                        fontSize: 11,
                      ),
                    ),
                  ),
                ],
                if (sourceName.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    '来源：$sourceName',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: palette.secondaryText,
                      fontSize: 12,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        const PopupMenuDivider(),
        PopupMenuItem(
          value: _ImageMenu.details,
          enabled: widget.onOpenDetails != null,
          child: const Text('书籍详情'),
        ),
        PopupMenuItem(
          value: _ImageMenu.switchSource,
          enabled: widget.onSwitchSource != null,
          child: const Text('换源'),
        ),
        if (widget.onDownload != null) ...[
          PopupMenuItem(
            value: _ImageMenu.download,
            child: const Text('下载'),
          ),
          PopupMenuItem(
            value: _ImageMenu.downloadBook,
            child: const Text('下载整本'),
          ),
        ],
        PopupMenuItem(
          value: _ImageMenu.night,
          child: Text(_brightness == Brightness.dark ? '日间阅读' : '夜读'),
        ),
        PopupMenuItem(
          value: _ImageMenu.add,
          enabled: !inShelf && _isTrial && _canAddTrial && !_shelfCommitPending,
          child: Text(
            inShelf
                ? '已在书架'
                : (_isTrial && !_canAddTrial ? '此图文试读暂不支持加入书架' : '加入书架'),
          ),
        ),
        const PopupMenuDivider(),
        PopupMenuItem(
          value: _ImageMenu.adjust,
          child: const Text('画面'),
        ),
        PopupMenuItem(
          value: _ImageMenu.style,
          child: const Text('界面与设置'),
        ),
      ],
    );
  }

  Widget _buildImageControls(
    ReaderThemePalette palette,
    Widget navigator,
  ) {
    // 底栏固定两行：行 1 主工具、行 2 进度行；原来的 dock 行已取消
    // （目录 → 顶栏标题点击，界面 / 设置 → 更多菜单与「画面」面板）。
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: palette.divider)),
          ),
          child: SizedBox(
            width: double.infinity,
            child: Center(
              // 窄屏（320 宽）横向可滚：不压缩 44px 触控热区，也不整行溢出。
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: _buildImageTools(palette),
              ),
            ),
          ),
        ),
        navigator,
      ],
    );
  }

  void _changeZoom(double zoom) {
    final target = zoom.clamp(0.6, 2.5).toDouble();
    if (target != _zoom) setState(() => _zoom = target);
  }

  /// 当前图在本章内的位置（图片进度显示的 1 起序号）；无图时为 0。
  ///
  /// 方向菜单由弹出层模态阻断底层滚动，[_rotationTarget] 即锁定的操作目标。
  int get _rotationPage {
    final target = _rotationTarget;
    if (target != null && target.page > 0) return target.page;
    return _imagePosition.value?.page ?? 0;
  }

  /// 当前图实际生效的绝对角度档位（单图显式值 › 本章值 › 本章回退）。
  int get _rotationQuarterTurns {
    final page = _rotationPage;
    if (page < 1) return _rotation.chapterFallbackQuarterTurns;
    return _rotation.quarterTurnsFor(page);
  }

  void _onRotationTargetChanged(ReaderImageRotationTarget target) {
    if (!mounted || _rotationTarget == target) return;
    setState(() => _rotationTarget = target);
  }

  /// 主键 / 方向菜单：只改当前图，并把共享缩放还原为 1.0。
  ///
  /// 横向偏移由图文流在检测到角度变化后清零，并重新锚定当前图位置。
  void _rotateCurrentImage(int quarterTurns) {
    final page = _rotationPage;
    if (page < 1 || !(_rotationTarget?.enabled ?? false)) return;
    setState(() => _rotation.setImageQuarterTurns(page, quarterTurns));
    _changeZoom(1);
  }

  /// 「应用到本章」：把当前绝对角度赋给本章所有图，不改全局默认。
  void _applyRotationToChapter(int quarterTurns) {
    if (!_imageMode) return;
    setState(() => _rotation.applyToChapter(quarterTurns));
    _changeZoom(1);
  }

  /// 「设为全局默认」：写入会话状态并持久化到 ReaderSettings，下次阅读生效。
  void _saveRotationAsGlobalDefault(int quarterTurns) {
    final normalized = normalizeImageQuarterTurns(quarterTurns);
    setState(() => _rotation.setGlobalDefault(normalized));
    _applySettings(_settings.copyWith(imageQuarterTurns: normalized));
  }

  void _seekImage(double fraction) {
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    position.jumpTo(position.maxScrollExtent * fraction);
  }

  Widget _buildImageTools(ReaderThemePalette palette) {
    final canZoom =
        (_imagePosition.value?.total ?? 0) > 0 ||
        (_chapter?.blocks.any((block) => block.isImage) ?? false);
    final canBookmark =
        _chapter != null &&
        !_chapterLoading &&
        !_bookmarkPending &&
        (widget.controller.isInShelf(widget.book.id) || _isTrial);
    final bookmarked = widget.controller
        .bookmarksFor(widget.book.id)
        .contains(_chapterIndex);
    final mirror = _settings.sidebarHand == SidebarHand.right;
    final rotationPage = _rotationPage;
    final rotationTotal = _rotationTarget?.total ?? 0;
    final rotationDegrees = imageRotationDegrees(_rotationQuarterTurns);
    final rotation = ImageRotationControls(
      quarterTurns: _rotationQuarterTurns,
      enabled: _rotationTarget?.enabled ?? false,
      mirror: mirror,
      scopeDescription: rotationPage > 0
          ? '仅第 $rotationPage 张 · 当前 $rotationDegrees°'
          : '当前章暂无可旋转的图片',
      imageCount: rotationTotal > 0 ? rotationTotal : null,
      defaultAngleDegrees: imageRotationDegrees(
        _rotation.globalDefaultQuarterTurns,
      ),
      onQuarterTurnsChanged: _rotateCurrentImage,
      onApplyToChapter: _applyRotationToChapter,
      onSetAsGlobalDefault: _saveRotationAsGlobalDefault,
    );
    final toolButtons = <Widget>[
      for (final (icon, label, action) in <(IconData, String, VoidCallback?)>[
        (
          Icons.remove_rounded,
          '缩小',
          canZoom && _zoom > 0.6 ? () => _changeZoom(_zoom / 1.25) : null,
        ),
        (
          Icons.add_rounded,
          '放大',
          canZoom && _zoom < 2.5 ? () => _changeZoom(_zoom * 1.25) : null,
        ),
        (
          Icons.fit_screen_outlined,
          '适合窗口',
          canZoom && _zoom != 1 ? () => _changeZoom(1) : null,
        ),
        (
          bookmarked ? Icons.bookmark_rounded : Icons.bookmark_border_rounded,
          '本卷书签',
          canBookmark ? () => unawaited(_toggleBookmark()) : null,
        ),
        (
          Icons.tune_rounded,
          '画面',
          () => unawaited(_openImageAdjust()),
        ),
      ])
        _ChromeButton(
          icon: icon,
          tooltip: label,
          palette: palette,
          active: label == '本卷书签' && bookmarked,
          onTap: action,
          outlined: true,
        ),
    ];
    // 左手模式旋转在工具组左端；右手模式整体镜像，旋转移到右端。
    final children = <Widget>[rotation, ...toolButtons];
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: mirror ? children.reversed.toList(growable: false) : children,
    );
  }

  /// 画面面板：旋转（四档 / 重置 / 应用范围）、缩放与亮度集中在一处，
  /// 左侧不再常驻竖条遮挡画面。
  Future<void> _openImageAdjust({FocusNode? trigger}) async {
    final origin = trigger ?? FocusManager.instance.primaryFocus;
    final screen = MediaQuery.sizeOf(context);
    final sheetBrightness = _brightness;
    final sheetPalette = _palette;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: sheetPalette.surface,
      barrierColor: ModuPalette.dialogScrim,
      sheetAnimationStyle: _sheetAnimation,
      elevation: 0,
      clipBehavior: Clip.antiAlias,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      constraints: BoxConstraints(
        maxWidth: screen.width < 600 ? screen.width : 560,
      ),
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheetState) => SafeArea(
          top: false,
          child: Theme(
            data: buildModuTheme(brightness: sheetBrightness),
            child: _buildImageAdjustPanel(
              sheetPalette,
              setSheetState,
              sheetContext,
            ),
          ),
        ),
      ),
    );
    if (mounted) _restoreFocus(origin, _readerFocus);
  }

  Widget _buildImageAdjustPanel(
    ReaderThemePalette palette,
    StateSetter setSheetState,
    BuildContext sheetContext,
  ) {
    final canZoom =
        (_imagePosition.value?.total ?? 0) > 0 ||
        (_chapter?.blocks.any((block) => block.isImage) ?? false);
    final labelStyle = TextStyle(
      fontSize: 13,
      fontWeight: FontWeight.w600,
      color: palette.text,
      fontFamilyFallback: kShelfSansFallback,
    );
    return Padding(
      key: const ValueKey('reader-image-adjust-panel'),
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 18),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text(
                '画面',
                style: labelStyle.copyWith(fontSize: 15),
              ),
              const Spacer(),
              IconButton(
                tooltip: '关闭画面面板',
                onPressed: () => Navigator.of(sheetContext).pop(),
                icon: Icon(Icons.close_rounded, color: palette.text),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              Text('旋转', style: labelStyle),
              const SizedBox(width: 8),
              Expanded(
                child: Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 2,
                  children: [
                    // 四档角度直接可点，另有「重置」回到 0°；
                    // 「应用到本章 / 设为全局默认」仍在工具行旋转控件的方向菜单里。
                    for (final turns in const <int>[0, 1, 2, 3])
                      _adjustAngleButton(palette, turns, setSheetState),
                    _adjustAngleResetButton(palette, setSheetState),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              Text('缩放', style: labelStyle),
              const Spacer(),
              _ChromeButton(
                key: const ValueKey('reader-image-panel-zoom-out'),
                icon: Icons.remove_rounded,
                tooltip: '画面缩小',
                palette: palette,
                onTap: canZoom && _zoom > 0.6
                    ? () {
                        _changeZoom(_zoom / 1.25);
                        setSheetState(() {});
                      }
                    : null,
              ),
              SizedBox(
                width: 56,
                child: Text(
                  '${(_zoom * 100).round()}%',
                  key: const ValueKey('reader-image-panel-zoom-label'),
                  textAlign: TextAlign.center,
                  style: labelStyle.copyWith(
                    fontWeight: FontWeight.w500,
                    fontFeatures: const <FontFeature>[
                      FontFeature.tabularFigures(),
                    ],
                  ),
                ),
              ),
              _ChromeButton(
                key: const ValueKey('reader-image-panel-zoom-in'),
                icon: Icons.add_rounded,
                tooltip: '画面放大',
                palette: palette,
                onTap: canZoom && _zoom < 2.5
                    ? () {
                        _changeZoom(_zoom * 1.25);
                        setSheetState(() {});
                      }
                    : null,
              ),
              _ChromeButton(
                key: const ValueKey('reader-image-panel-zoom-reset'),
                icon: Icons.fit_screen_outlined,
                tooltip: '画面复位',
                palette: palette,
                onTap: canZoom && _zoom != 1
                    ? () {
                        _changeZoom(1);
                        setSheetState(() {});
                      }
                    : null,
              ),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              Text('亮度', style: labelStyle),
              const SizedBox(width: 8),
              Expanded(
                child: SizedBox(
                  height: kModuMinTapTarget,
                  child: Slider(
                    key: const ValueKey('reader-image-brightness'),
                    min: 0.4,
                    max: 1,
                    divisions: 12,
                    activeColor: palette.accent,
                    value: _imageBrightness,
                    label: '图面亮度 ${percentLabel(_imageBrightness)}',
                    semanticFormatterCallback: (value) =>
                        '图面亮度 ${percentLabel(value)}',
                    onChanged: (value) {
                      setState(() => _imageBrightness = value);
                      setSheetState(() {});
                    },
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 画面面板的角度档位按钮：当前档高亮，选中档不可重复点。
  Widget _adjustAngleButton(
    ReaderThemePalette palette,
    int quarterTurns,
    StateSetter setSheetState,
  ) {
    final selected = _rotationQuarterTurns == quarterTurns;
    final enabled = (_rotationTarget?.enabled ?? false) && !selected;
    return TextButton(
      key: ValueKey('reader-image-panel-angle-$quarterTurns'),
      onPressed: enabled
          ? () {
              _rotateCurrentImage(quarterTurns);
              setSheetState(() {});
            }
          : null,
      style: _adjustButtonStyle(palette, selected: selected),
      child: Text(
        '${quarterTurns * 90}°',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }

  Widget _adjustAngleResetButton(
    ReaderThemePalette palette,
    StateSetter setSheetState,
  ) {
    final enabled =
        (_rotationTarget?.enabled ?? false) && _rotationQuarterTurns != 0;
    return TextButton(
      key: const ValueKey('reader-image-panel-angle-reset'),
      onPressed: enabled
          ? () {
              _rotateCurrentImage(0);
              setSheetState(() {});
            }
          : null,
      style: _adjustButtonStyle(palette, selected: false),
      child: const Text('重置', maxLines: 1, overflow: TextOverflow.ellipsis),
    );
  }

  ButtonStyle _adjustButtonStyle(
    ReaderThemePalette palette, {
    required bool selected,
  }) {
    return TextButton.styleFrom(
      minimumSize: const Size(44, kModuMinTapTarget),
      padding: const EdgeInsets.symmetric(horizontal: 4),
      visualDensity: VisualDensity.standard,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      foregroundColor: selected ? palette.accent : palette.text,
      disabledForegroundColor: palette.text.withValues(alpha: 0.40),
      backgroundColor: selected
          ? palette.accent.withValues(alpha: 0.14)
          : Colors.transparent,
      textStyle: const TextStyle(
        fontSize: 12,
        fontFamilyFallback: kShelfSansFallback,
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
    );
  }

  Widget _progressSlider(ReaderThemePalette palette, Slider slider) {
    return SliderTheme(
      data: SliderThemeData(
        trackHeight: 2,
        activeTrackColor: ModuPalette.readerProgressTrack,
        inactiveTrackColor: palette.divider,
        thumbColor: ModuPalette.readerProgressThumb,
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
      ),
      child: SizedBox(height: kModuMinTapTarget, child: slider),
    );
  }

  Widget _buildTextDock(
    ReaderThemePalette palette,
    Widget navigator, {
    required bool compactLandscape,
  }) {
    final isPhone = MediaQuery.sizeOf(context).width < 600;
    final radius = BorderRadius.vertical(
      top: const Radius.circular(14),
      bottom: Radius.circular(isPhone ? 0 : 12),
    );
    return Padding(
      padding: EdgeInsets.fromLTRB(
        isPhone ? 0 : 32,
        0,
        isPhone ? 0 : 32,
        isPhone
            ? 0
            : compactLandscape
            ? 9
            : 12,
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 620,
          minHeight: isPhone
              ? 87
              : compactLandscape
              ? 58
              : 70,
        ),
        child: Material(
          color: palette.background,
          shape: RoundedRectangleBorder(
            borderRadius: radius,
            side: BorderSide(color: palette.divider),
          ),
          child: Row(
            children: [
              _ChromeButton(
                icon: Icons.format_list_bulleted_rounded,
                tooltip: '目录',
                size: 48,
                palette: palette,
                active: _isDesktop && _showTocSide,
                onTap: () => unawaited(_openToc(trigger: _tocFocus)),
                focusNode: _tocFocus,
              ),
              Expanded(child: navigator),
              _ChromeButton(
                key: const ValueKey<String>('reader-speech-button'),
                icon: Icons.record_voice_over_rounded,
                tooltip: '多角色朗读',
                size: 48,
                palette: palette,
                active:
                    (_isDesktop && _speechSideOpen == true) ||
                    _speech.isPlaying,
                onTap: () => unawaited(_openSpeech(_speechFocus)),
                focusNode: _speechFocus,
              ),
              _ChromeButton(
                icon: Icons.text_fields_rounded,
                tooltip: '样式设置',
                size: 48,
                palette: palette,
                active: _isDesktop && _styleSideOpen == true,
                onTap: () => unawaited(_openStyle(_styleFocus)),
                focusNode: _styleFocus,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBottomBar(
    ReaderThemePalette palette,
    ReaderPageMode mode, {
    required bool compactLandscape,
  }) {
    final toc = _toc ?? const <ChapterInfo>[];
    final total = toc.length;
    final chapterLabel = total > 0
        ? '第 ${(_chapterIndex + 1).clamp(1, total)}/$total 章'
        : '';
    final canPrev = total > 0 && !_chapterLoading && _chapterIndex > 0;
    final canNext = total > 0 && !_chapterLoading && _chapterIndex < total - 1;
    // 目录尚未加载（total == 0）时没有章数可用，回退到已保存进度；
    // 连保存进度也没有则不显示百分比，避免把加载状态误显示为全书 0%。
    final savedProgress = total > 0
        ? null
        : widget.controller.progressFor(widget.book);
    final double? savedFraction =
        savedProgress != null && savedProgress.chapterCount > 0
        ? savedProgress.bookFraction
        : null;

    final Widget progress;
    if (_imageMode) {
      progress = ValueListenableBuilder<ReaderImagePosition?>(
        valueListenable: _imagePosition,
        builder: (context, position, _) {
          final String label;
          if (_chapterLoading || position == null || position.waiting) {
            label = '1/0 0.0%';
          } else if (position.total == 0) {
            label = '1/~ 进度未知';
          } else {
            final percent = position.page / position.total * 100;
            label =
                '${position.page}/${position.total} ${percent.toStringAsFixed(1)}%';
          }
          final canSeek =
              !_chapterLoading &&
              position != null &&
              !position.waiting &&
              position.total > 0 &&
              _scrollController.hasClients &&
              _scrollController.position.maxScrollExtent > 0;
          final slider = _progressSlider(
            palette,
            Slider(
              key: const ValueKey('reader-image-progress'),
              value: position?.fraction ?? 0,
              semanticFormatterCallback: (value) =>
                  '本卷滚动进度 ${percentLabel(value)}',
              onChanged: canSeek ? _seekImage : null,
            ),
          );
          // 进度行只留页码（如「3/12 25.0%」）：章节标题已在顶栏标题里，
          // 不再在底栏重复第二遍。
          final readout = Semantics(
            liveRegion: true,
            child: Text(
              label,
              key: const ValueKey('reader-image-progress-label'),
              maxLines: 1,
              style: TextStyle(
                fontSize: 11,
                color: palette.secondaryText,
                fontFamilyFallback: kShelfSansFallback,
                fontFeatures: const <FontFeature>[
                  FontFeature.tabularFigures(),
                ],
              ),
            ),
          );
          return Row(
            children: [
              Expanded(child: slider),
              const SizedBox(width: 8),
              readout,
            ],
          );
        },
      );
    } else if (mode == ReaderPageMode.scroll) {
      progress = ValueListenableBuilder<double>(
        valueListenable: _scrollFractionNotifier,
        builder: (context, fraction, _) {
          final double? bookFraction = total > 0
              ? ((_chapterIndex + fraction) / total).clamp(0.0, 1.0).toDouble()
              : savedFraction;
          final top = bookFraction != null
              ? '全书 ${percentLabel(bookFraction)}'
              : '';
          return _ProgressText(
            top: top,
            bottom: chapterLabel,
            palette: palette,
          );
        },
      );
    } else {
      final pagination = _pagination;
      final columns = _layoutColumns;
      final pageCount = pagination?.pageCount ?? 0;
      final current = pageCount > 0 ? _pageIndex.clamp(0, pageCount - 1) : 0;
      final String pageLabel;
      if (pagination == null || pageCount == 0) {
        pageLabel = chapterLabel;
      } else if (columns == 2) {
        final first = (current ~/ 2) * 2;
        final last = math.min(first + 1, pageCount - 1);
        final pageText = first == last
            ? '第 ${first + 1}/$pageCount 页'
            : '第 ${first + 1}–${last + 1}/$pageCount 页';
        pageLabel = '$pageText · $chapterLabel';
      } else {
        pageLabel = '第 ${current + 1}/$pageCount 页 · $chapterLabel';
      }
      // 分页在布局阶段完成，首帧底栏可能还没有 _pagination；
      // 此时按当前章节与字符偏移估算全书进度，避免误显示 0%。
      final double? fraction;
      if (pagination != null && total > 0) {
        fraction =
            ((_chapterIndex + pagination.fractionForPage(current)) / total)
                .clamp(0.0, 1.0)
                .toDouble();
      } else if (total > 0) {
        final chapterLength = _chapter?.charLength ?? 0;
        final chapterFraction = chapterLength > 0
            ? (_pendingOffset / chapterLength).clamp(0.0, 1.0).toDouble()
            : 0.0;
        fraction = ((_chapterIndex + chapterFraction) / total)
            .clamp(0.0, 1.0)
            .toDouble();
      } else {
        fraction = savedFraction;
      }
      final top = fraction != null ? '全书 ${percentLabel(fraction)}' : '';
      progress = _ProgressText(top: top, bottom: pageLabel, palette: palette);
    }

    final chapterSlider = total > 1 && !_imageMode
        ? _progressSlider(
            palette,
            Slider(
              value: _chapterPreview ?? _chapterIndex.toDouble(),
              max: (total - 1).toDouble(),
              divisions: total - 1,
              semanticFormatterCallback: (value) =>
                  '章节进度 第 ${value.round() + 1}/$total 章',
              onChanged: _chapterLoading
                  ? null
                  : (value) => setState(() => _chapterPreview = value),
              onChangeEnd: _chapterLoading
                  ? null
                  : (value) {
                      final index = value.round();
                      if (index != _chapterIndex) _jumpChapter(index);
                      setState(() => _chapterPreview = null);
                    },
            ),
          )
        : null;
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 48),
      child: Row(
        children: [
          _readerTextButton(
            palette,
            '上一章',
            canPrev ? _prevChapter : null,
            size: 48,
          ),
          Expanded(
            child: chapterSlider == null
                ? progress
                : compactLandscape
                ? Row(
                    children: [
                      Expanded(child: chapterSlider),
                      Expanded(child: progress),
                    ],
                  )
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [progress, chapterSlider],
                  ),
          ),
          _readerTextButton(
            palette,
            '下一章',
            canNext ? _nextChapter : null,
            size: 48,
          ),
        ],
      ),
    );
  }

  Widget _buildBodyArea({required ReaderPageMode mode}) {
    final palette = _palette;
    final toc = _toc;
    final chapter = _chapter;
    if (_tocLoading) {
      return _buildStatus(
        RegionStatusKind.loading,
        _imageMode ? '加载数据中...' : '正在加载目录…',
      );
    }
    // 旧目录仍可用且已有正文章节时，目录重载失败不遮挡已加载的正文；
    // 只有在没有可读正文（或目录为空）时才由目录错误视图兜底。
    final tocUnavailable = toc == null || toc.isEmpty;
    if (_tocError != null && (_chapter == null || tocUnavailable)) {
      final tocDiagnostic = _tocDiagnostic;
      tocDiagnostic?.configure(
        sourceRef: widget.book.sourceUrl,
        sourceName: _sourceName,
        title: _sourceName,
        url: _sourceUrl.isNotEmpty ? _sourceUrl : widget.book.tocUrl,
      );
      final showTocDiagnostic = _tocErrorCanRetry && tocDiagnostic != null;
      return _buildStatus(
        RegionStatusKind.error,
        '目录加载失败',
        description: [
          _tocError,
          _tocErrorDetail,
        ].whereType<String>().join('\n'),
        onAction: _tocErrorCanRetry
            ? () => unawaited(_loadInitial())
            : _handleBack,
        actionLabel: _tocErrorCanRetry ? '重试' : '返回',
        footer: SourceLogButton(log: _log, filter: '目录'),
        secondaryAction: showTocDiagnostic
            ? SourceDiagnosticButton(controller: tocDiagnostic)
            : null,
        actionNotice: showTocDiagnostic
            ? SourceDiagnosticNotice(controller: tocDiagnostic)
            : null,
      );
    }
    if (toc == null) {
      return _buildStatus(
        RegionStatusKind.loading,
        _imageMode ? '加载数据中...' : '正在加载目录…',
      );
    }
    if (toc.isEmpty) {
      return _buildStatus(
        RegionStatusKind.empty,
        '暂无可读章节',
        onAction: _handleBack,
        actionLabel: '返回',
      );
    }
    if (_chapterError != null) {
      final chapterDiagnostic = _chapterDiagnostic;
      final currentToc = _toc;
      final failedChapterUrl =
          currentToc != null &&
              _chapterIndex >= 0 &&
              _chapterIndex < currentToc.length
          ? currentToc[_chapterIndex].url
          : '';
      chapterDiagnostic?.configure(
        sourceRef: widget.book.sourceUrl,
        sourceName: _sourceName,
        title: _sourceName,
        url: failedChapterUrl.isNotEmpty
            ? failedChapterUrl
            : widget.book.bookUrl,
      );
      final showChapterDiagnostic =
          _chapterErrorCanRetry && chapterDiagnostic != null;
      return _buildStatus(
        RegionStatusKind.error,
        '章节加载失败',
        description: [
          _chapterError,
          _chapterErrorDetail,
        ].whereType<String>().join('\n'),
        onAction: _chapterErrorCanRetry ? _retryChapter : _openTocFromStatus,
        actionLabel: _chapterErrorCanRetry ? '重试' : '返回目录',
        footer: SourceLogButton(log: _log, filter: '章节'),
        secondaryAction: showChapterDiagnostic
            ? SourceDiagnosticButton(controller: chapterDiagnostic)
            : null,
        actionNotice: showChapterDiagnostic
            ? SourceDiagnosticNotice(controller: chapterDiagnostic)
            : null,
      );
    }
    // 正常刷新当前章期间保留旧正文与阅读位置（不切换为加载状态视图）。
    if ((_chapterLoading && !_refreshingInPlace) || chapter == null) {
      return _buildStatus(
        RegionStatusKind.loading,
        _imageMode ? '加载数据中...' : '正在加载章节…',
      );
    }
    if (_imageMode) {
      if (!ReaderImageFlow.hasContent(chapter)) {
        return _buildStatus(
          RegionStatusKind.empty,
          '本章暂无图文内容',
          onAction: _openTocFromStatus,
          actionLabel: '返回目录',
        );
      }
      return LayoutBuilder(
        builder: (context, constraints) => GestureDetector(
          // 点画面中央切换 chrome（沉浸阅读）：chrome 隐藏后顶/底栏不占位，
          // 图片铺满整屏；再点中央恢复。
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          onTapUp: (details) {
            final x = details.localPosition.dx;
            if (x >= constraints.maxWidth * 0.27 &&
                x <= constraints.maxWidth * 0.73) {
              _toggleChrome();
            }
          },
          child: Stack(
            fit: StackFit.expand,
            children: [
              // 滚到底自动翻章：由外层监听滚动通知（不改图文流内部），
              // 阈值与防抖见 [_checkImageReachedEnd]。
              NotificationListener<ScrollMetricsNotification>(
                onNotification: (notification) {
                  _checkImageReachedEnd(
                    notification.metrics,
                    allowTrigger: false,
                  );
                  return false;
                },
                child: NotificationListener<ScrollNotification>(
                  onNotification: (notification) {
                    _checkImageReachedEnd(
                      notification.metrics,
                      allowTrigger: true,
                    );
                    return false;
                  },
                  child: ReaderImageFlow(
                      key: ValueKey(_chapterRevision),
                      chapter: chapter,
                      settings: _settings,
                      paper: _paper,
                      controller: _scrollController,
                      initialFraction: _imageFraction,
                      zoom: _zoom,
                      brightness: _imageBrightness,
                      onPositionChanged: _onImagePositionChanged,
                      onZoomChanged: _changeZoom,
                      imageLoader: _loggedImageLoader,
                      imageCache: _imageCache,
                      imageService: widget.imageService,
                      bookId: widget.book.id,
                      sourceHeaders: _imageSourceHeaders,
                      sourceHost: _imageSourceHost,
                      sourceUrl: _sourceUrl,
                      fallbackFocusNode: _readerFocus,
                      chapterUrl: toc[_chapterIndex].url,
                      offlineReplay: _isOfflineComic,
                      rotationState: _rotation,
                      onRotationTargetChanged: _onRotationTargetChanged,
                    ),
                ),
              ),
            ],
          ),
        ),
      );
    }
    if (chapter.paragraphs.isEmpty) {
      return _buildStatus(
        RegionStatusKind.empty,
        '本章暂无正文',
        description: '可能是书源规则没有匹配到正文，可以尝试上一章或下一章。',
        onAction: _openTocFromStatus,
        actionLabel: '返回目录',
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        if (mode == ReaderPageMode.scroll) {
          return _buildScrollLayout(constraints, chapter, palette);
        }
        return _buildPagedLayout(constraints, chapter, palette);
      },
    );
  }

  void _openTocFromStatus() => unawaited(_openToc(forceOpen: true));

  Widget _buildStatus(
    RegionStatusKind kind,
    String message, {
    String? description,
    VoidCallback? onAction,
    String? actionLabel,
    Widget? footer,
    Widget? secondaryAction,
    Widget? actionNotice,
  }) {
    return Center(
      child: SingleChildScrollView(
        primary: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: kind == RegionStatusKind.loading ? 140 : 520,
          ),
          child: RegionStatus(
            kind: kind,
            message: message,
            description: description,
            onAction: onAction,
            actionLabel: actionLabel,
            secondaryAction: secondaryAction,
            actionNotice: actionNotice,
            showSpinner: !_imageMode,
            returnFocusNode: _readerFocus,
            child: footer == null
                ? null
                : Padding(
                    padding: const EdgeInsets.fromLTRB(24, 0, 24, 28),
                    child: Center(child: footer),
                  ),
          ),
        ),
      ),
    );
  }

  // ---- 翻页模式 ----

  /// 分页在布局阶段完成，不能直接 setState；调度一帧后重建，让底栏读到页码与真实进度。
  /// 用标志避免同一轮布局重复调度；重建后分页键已匹配，不会再进入分页分支，不会形成循环。
  void _schedulePaginationRebuild() {
    if (_paginationRebuildScheduled) return;
    _paginationRebuildScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _paginationRebuildScheduled = false;
      if (!mounted) return;
      setState(() {});
    });
  }

  Widget _buildPagedLayout(
    BoxConstraints constraints,
    ChapterText chapter,
    ReaderThemePalette palette,
  ) {
    final windowWidth = MediaQuery.sizeOf(context).width;
    final availWidth = constraints.maxWidth;
    final availHeight = constraints.maxHeight;
    final horizontalPadding = _textHorizontalPadding(windowWidth, availWidth);
    final contentWidth = math.max(
      1.0,
      math.min(availWidth - horizontalPadding * 2, 690.0),
    );
    // 菜单可见时正文已经让出顶/底栏高度，页内上下只保留极小的呼吸间距。
    const verticalPadding = 8.0;
    final contentHeight = math.max(1.0, availHeight - verticalPadding * 2);
    const columnGap = 36.0;
    final columns = contentWidth >= 660 ? 2 : 1;
    final pageWidth = columns == 2
        ? (contentWidth - columnGap) / 2
        : contentWidth;
    final pageHeight = contentHeight;
    // 分页测量与渲染共用同一个语言环境：断行与字形回退都按它走。
    final locale = Localizations.maybeLocaleOf(context);

    final signature = readerLayoutSignature(
      settings: _settings,
      maxWidth: pageWidth,
      maxHeight: pageHeight,
      showTitle: true,
      locale: locale,
    );
    final layoutKey = '${widget.book.id}|$_chapterIndex|$columns|$signature';

    if (_paginationKey != layoutKey || _pagination == null) {
      final pagination = paginateChapter(
        title: chapter.title,
        paragraphs: chapter.paragraphs,
        settings: _settings,
        maxWidth: pageWidth,
        maxHeight: pageHeight,
        showTitle: true,
        locale: locale,
      );
      _pagination = pagination;
      _paginationKey = layoutKey;
      _pageIndex = pagination.pageIndexForOffset(_pendingOffset);
      // 重排（菜单显隐、旋转、改字号）只重算所在页，不把锚点挪到新页首：
      // 锚点留在原字符偏移上，撤销重排后能回到原来那一页；翻页时才归一。
      _schedulePaginationRebuild();
    }
    _layoutColumns = columns;
    final pagination = _pagination!;
    final current = _pageIndex.clamp(0, pagination.pageCount - 1);
    final spread = current ~/ columns;
    final firstPage = spread * columns;

    final spreadContent = _buildPageSpread(
      pagination: pagination,
      columns: columns,
      firstPage: firstPage,
      pageWidth: pageWidth,
      pageHeight: pageHeight,
      columnGap: columnGap,
      layoutKey: layoutKey,
      ink: palette.text,
    );
    // 覆盖翻页的相邻跨页预览：只在 cover 且未开减少动效时构建，静止时不入树，
    // 也不改 _pageIndex、不触发分页与重新布局。
    final coverMotion =
        _settings.pageTurnAnimation == ReaderPageTurnAnimation.cover &&
        !MediaQuery.disableAnimationsOf(context);
    Widget? nextSpread;
    Widget? prevSpread;
    if (coverMotion) {
      if (firstPage + columns < pagination.pageCount) {
        nextSpread = _buildPageSpread(
          pagination: pagination,
          columns: columns,
          firstPage: firstPage + columns,
          pageWidth: pageWidth,
          pageHeight: pageHeight,
          columnGap: columnGap,
          layoutKey: layoutKey,
          ink: palette.text,
        );
      }
      if (firstPage - columns >= 0) {
        prevSpread = _buildPageSpread(
          pagination: pagination,
          columns: columns,
          firstPage: firstPage - columns,
          pageWidth: pageWidth,
          pageHeight: pageHeight,
          columnGap: columnGap,
          layoutKey: layoutKey,
          ink: palette.text,
        );
      }
    }
    // 分页内容高度等于视口，套一层滚动视图承接翻页手势（横向拖动与点击
    // 左右区）；刷新入口为顶栏独立按钮，不再依赖下拉手势。
    return SingleChildScrollView(
      key: const ValueKey('reader-paged-scroll'),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        // 覆盖翻页的横向拖动由正文区内的跟手手势接管（见 _CoverPageTurn），
        // 其余动画仍按速度翻页；点击翻页与切 chrome 不变。
        onHorizontalDragEnd: coverMotion
            ? null
            : (details) {
                final velocity = details.primaryVelocity ?? 0;
                if (velocity.abs() >= 180) _turnPage(velocity < 0 ? 1 : -1);
              },
        onTapUp: (details) {
          final x = details.localPosition.dx;
          if (x < availWidth * 0.27) {
            _turnPage(-1);
          } else if (x > availWidth * 0.73) {
            _turnPage(1);
          } else {
            _toggleChrome();
          }
        },
        child: ClipRect(
          child: Center(
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: verticalPadding),
              child: _buildPagedBody(
                spreadContent: spreadContent,
                layoutKey: layoutKey,
                paper: palette.background,
                palette: palette,
                nextSpread: nextSpread,
                prevSpread: prevSpread,
                viewportWidth: availWidth,
                pageHeight: pageHeight,
                spreadWidth: contentWidth,
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 构建首页码为 [firstPage] 的跨页内容：当前页与覆盖翻页的目标页预览共用，
  /// 预览只构建 Widget 不入树，不触发分页与重新布局。
  Widget _buildPageSpread({
    required ChapterPagination pagination,
    required int columns,
    required int firstPage,
    required double pageWidth,
    required double pageHeight,
    required double columnGap,
    required String layoutKey,
    required Color ink,
  }) {
    // 当前句高亮与角色着色：随正文分段与当前朗读状态计算。
    final decorations = _speechDecorations(_palette);
    final spreadChildren = <Widget>[];
    for (var i = 0; i < columns; i++) {
      if (i > 0) spreadChildren.add(SizedBox(width: columnGap));
      final index = firstPage + i;
      spreadChildren.add(
        SizedBox(
          width: pageWidth,
          height: pageHeight,
          child: index < pagination.pageCount
              ? _PageContent(
                  slice: pagination.pages[index],
                  settings: _settings,
                  ink: ink,
                  decorations: decorations,
                )
              : const SizedBox.shrink(),
        ),
      );
    }
    return KeyedSubtree(
      key: ValueKey<String>(
        'paged-${widget.book.id}-$_chapterIndex-$firstPage-${layoutKey.hashCode}',
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: spreadChildren,
      ),
    );
  }

  /// 翻页动画分支：滑淡沿用 210 ms 淡变与 4.5% 短距离滑入；覆盖为跟手拖动
  /// 与 280 ms 整页滑出；无动画与减少动效直接替换且不创建过渡层。仅文字分页走这里。
  Widget _buildPagedBody({
    required Widget spreadContent,
    required String layoutKey,
    required Color paper,
    required ReaderThemePalette palette,
    required Widget? nextSpread,
    required Widget? prevSpread,
    required double viewportWidth,
    required double pageHeight,
    required double spreadWidth,
  }) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    switch (_settings.pageTurnAnimation) {
      case ReaderPageTurnAnimation.none:
        return spreadContent;
      case ReaderPageTurnAnimation.slideFade:
        if (reduceMotion) return spreadContent;
        return AnimatedSwitcher(
          duration: const Duration(milliseconds: 210),
          switchInCurve: Curves.easeOutCubic,
          switchOutCurve: Curves.easeInCubic,
          transitionBuilder: _pageTransition,
          child: spreadContent,
        );
      case ReaderPageTurnAnimation.cover:
        if (reduceMotion) return spreadContent;
        return _CoverPageTurn(
          scope: layoutKey,
          direction: _turnDirection,
          paper: paper,
          palette: palette,
          viewportWidth: viewportWidth,
          pageHeight: pageHeight,
          spreadWidth: spreadWidth,
          nextPage: nextSpread,
          prevPage: prevSpread,
          onCommit: _turnPage,
          child: spreadContent,
        );
    }
  }

  Widget _pageTransition(Widget child, Animation<double> animation) {
    final curved = CurvedAnimation(
      parent: animation,
      curve: Curves.easeOutCubic,
    );
    final slide = Tween<Offset>(
      begin: Offset(0.045 * _turnDirection, 0),
      end: Offset.zero,
    ).animate(curved);
    return FadeTransition(
      opacity: animation,
      child: SlideTransition(position: slide, child: child),
    );
  }

  // ---- 滚动模式 ----

  double _textHorizontalPadding(double windowWidth, double bodyWidth) {
    final base = windowWidth < 360
        ? 21.0
        : windowWidth < 600
        ? 25.0
        : 50.0;
    final delta =
        _settings.horizontalPadding(windowWidth) -
        ReaderSettings.defaults.horizontalPadding(windowWidth);
    return (base + delta).clamp(0.0, bodyWidth / 4).toDouble();
  }

  Widget _buildScrollLayout(
    BoxConstraints constraints,
    ChapterText chapter,
    ReaderThemePalette palette,
  ) {
    if (_scrollNeedRestore) {
      _scrollNeedRestore = false;
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _applyScrollRestore(),
      );
    }
    final windowWidth = MediaQuery.sizeOf(context).width;
    final horizontalPadding = _textHorizontalPadding(
      windowWidth,
      constraints.maxWidth,
    );
    final bodyStyle = readerBodyTextStyle(
      _settings,
      paper: _paper,
    ).copyWith(letterSpacing: 0.5);
    final titleStyle = readerPageTitleStyle(_settings, paper: _paper).copyWith(
      fontSize: 33,
      height: 1.6,
      fontWeight: FontWeight.w600,
      letterSpacing: 4,
    );
    final paragraphs = chapter.paragraphs;
    final toc = _toc ?? const <ChapterInfo>[];
    final paragraphGap = _settings.paragraphGapPixels();
    final align = readerTextAlignFor(_settings.align);
    final indent = _settings.firstLineIndent ? ReaderSettings.indentPrefix : '';
    final hasPrev = _chapterIndex > 0;
    final hasNext = _chapterIndex < toc.length - 1;
    final decorations = _speechDecorations(palette);
    // 段落起始偏移：与 ChapterText.normalizedContent（段落以换行连接）一致。
    final paragraphOffsets = <int>[];
    var paragraphOffset = 0;
    for (final paragraph in paragraphs) {
      paragraphOffsets.add(paragraphOffset);
      paragraphOffset += paragraph.length + 1;
    }

    final scrollingBody = NotificationListener<ScrollNotification>(
      onNotification: _onScrollNotification,
      child: MediaQuery.withNoTextScaling(
        child: SingleChildScrollView(
          controller: _scrollController,
          padding: EdgeInsets.fromLTRB(
            horizontalPadding,
            12,
            horizontalPadding,
            16,
          ),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 690),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Row(
                    children: [
                      SizedBox(
                        width: 23,
                        height: 1,
                        child: ColoredBox(color: palette.secondaryText),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '第 ${_chapterIndex + 1} 章',
                        style: TextStyle(
                          fontSize: 10,
                          letterSpacing: 3,
                          color: palette.text,
                        ),
                      ),
                    ],
                  ),
                  Semantics(
                    header: true,
                    liveRegion: true,
                    child: Text(
                      chapter.title,
                      style: titleStyle,
                      textAlign: TextAlign.start,
                    ),
                  ),
                  const SizedBox(height: 37),
                  for (var i = 0; i < paragraphs.length; i++)
                    Padding(
                      padding: EdgeInsets.only(top: i == 0 ? 0 : paragraphGap),
                      child: i == 0
                          ? _firstParagraph(
                              paragraphs[i],
                              bodyStyle,
                              align,
                              decorations: decorations,
                              startOffset: paragraphOffsets[i],
                            )
                          : _scrollParagraph(
                              paragraphs[i],
                              bodyStyle,
                              align,
                              indent: indent,
                              decorations: decorations,
                              startOffset: paragraphOffsets[i],
                            ),
                    ),
                  const SizedBox(height: 36),
                  if (hasPrev || hasNext)
                    Row(
                      children: <Widget>[
                        if (hasPrev)
                          Expanded(
                            child: _ChapterEndCard(
                              palette: palette,
                              label: '上一章',
                              title: toc[_chapterIndex - 1].title,
                              icon: Icons.chevron_left_rounded,
                              onTap: _prevChapter,
                            ),
                          ),
                        if (hasPrev && hasNext) const SizedBox(width: 12),
                        if (hasNext)
                          Expanded(
                            child: _ChapterEndCard(
                              palette: palette,
                              label: '下一章',
                              title: toc[_chapterIndex + 1].title,
                              icon: Icons.chevron_right_rounded,
                              trailingIcon: true,
                              onTap: _nextChapter,
                            ),
                          ),
                      ],
                    ),
                  if (!hasNext)
                    Padding(
                      padding: EdgeInsets.only(top: hasPrev ? 16 : 0),
                      child: Center(
                        child: Text(
                          '已读到最后一章 · 感谢阅读',
                          style: TextStyle(
                            fontSize: 11,
                            letterSpacing: 5,
                            color: palette.secondaryText,
                            fontFamilyFallback: kShelfSansFallback,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      onTapUp: (details) {
        final x = details.localPosition.dx;
        if (x >= constraints.maxWidth * 0.27 &&
            x <= constraints.maxWidth * 0.73) {
          _toggleChrome();
        }
      },
      child: scrollingBody,
    );
  }

  Widget _firstParagraph(
    String paragraph,
    TextStyle style,
    TextAlign align, {
    required _ReadingDecorations? decorations,
    required int startOffset,
  }) {
    if (paragraph.isEmpty) return const SizedBox.shrink();
    final first = paragraph.characters.first;
    final firstStyle = TextStyle(
      fontSize: _settings.fontSize * 1.5,
      fontWeight: FontWeight.w500,
    );
    if (decorations == null || decorations.isEmpty) {
      return Text.rich(
        TextSpan(
          children: [
            TextSpan(text: first, style: firstStyle),
            TextSpan(text: paragraph.substring(first.length)),
          ],
        ),
        style: style,
        textAlign: align,
      );
    }
    // 首字放大保持不变；装饰只叠加到 span 的 color / backgroundColor。
    return Text.rich(
      TextSpan(
        children: _decoratedSpans(
          text: paragraph,
          prefixLength: 0,
          startOffset: startOffset,
          decorations: decorations,
          firstCharStyle: firstStyle,
          firstCharLength: first.length,
        ),
      ),
      style: style,
      textAlign: align,
    );
  }

  /// 滚动模式正文段落：有朗读装饰时用 Text.rich 保留原 base style，
  /// 只给 span 叠加 color / backgroundColor；无装饰时保持原 Text 渲染。
  Widget _scrollParagraph(
    String paragraph,
    TextStyle style,
    TextAlign align, {
    required String indent,
    required _ReadingDecorations? decorations,
    required int startOffset,
  }) {
    final text = '$indent$paragraph';
    if (decorations == null || decorations.isEmpty) {
      return Text(text, style: style, textAlign: align);
    }
    return Text.rich(
      TextSpan(
        children: _decoratedSpans(
          text: text,
          prefixLength: indent.length,
          startOffset: startOffset,
          decorations: decorations,
        ),
      ),
      style: style,
      textAlign: align,
    );
  }
}

// ---------------------------------------------------------------------------
// 私有组件
// ---------------------------------------------------------------------------

enum _TrialExit { discard, add }

enum _ImageMenu {
  details,
  switchSource,
  download,
  downloadBook,
  night,
  add,
  adjust,
  style,
}

ButtonStyle _readerIconStyle(
  ReaderThemePalette palette, {
  bool active = false,
  bool outlined = false,
  double size = kModuMinTapTarget,
}) {
  return IconButton.styleFrom(
    foregroundColor: active ? palette.accent : palette.text,
    disabledForegroundColor: palette.text.withValues(alpha: 0.40),
    backgroundColor: active
        ? palette.accent.withValues(alpha: 0.14)
        : Colors.transparent,
    minimumSize: Size.square(size),
    padding: EdgeInsets.zero,
    visualDensity: VisualDensity.standard,
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    shape: outlined
        ? const CircleBorder()
        : RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
  ).copyWith(
    side: WidgetStateProperty.resolveWith((states) {
      if (states.contains(WidgetState.focused)) {
        return BorderSide(color: palette.accent, width: kModuFocusWidth);
      }
      return outlined ? BorderSide(color: palette.divider) : BorderSide.none;
    }),
  );
}

Widget _readerTextButton(
  ReaderThemePalette palette,
  String label,
  VoidCallback? onPressed, {
  FocusNode? focusNode,
  double size = kModuMinTapTarget,
}) {
  return TextButton(
    focusNode: focusNode,
    onPressed: onPressed,
    style:
        TextButton.styleFrom(
          foregroundColor: palette.text,
          disabledForegroundColor: palette.text.withValues(alpha: 0.40),
          minimumSize: Size.square(size),
          padding: const EdgeInsets.symmetric(horizontal: 8),
          visualDensity: VisualDensity.standard,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          textStyle: const TextStyle(
            fontSize: 12,
            fontFamilyFallback: kShelfSansFallback,
          ),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ).copyWith(
          side: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.focused)
                ? BorderSide(color: palette.accent, width: kModuFocusWidth)
                : BorderSide.none,
          ),
        ),
    child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
  );
}

/// 顶栏 / 底栏 / 小进度的显隐过渡：只控制透明度与位移，不参与布局。
/// 文字阅读里三者都是浮层，显隐不改变正文约束、分页键与滚动偏移。
class _ChromeRegion extends StatelessWidget {
  const _ChromeRegion({
    super.key,
    required this.visible,
    required this.child,
    this.slideOffset = Offset.zero,
    this.acceptInput = true,
  });

  final bool visible;
  final Widget child;

  /// 隐藏时的位移（相对自身尺寸的比例）：顶栏向上、底栏向下淡出滑出。
  final Offset slideOffset;

  /// 可见时是否接收指针与焦点；小进度这类只读浮层恒为 false。
  final bool acceptInput;

  @override
  Widget build(BuildContext context) {
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : ReaderMotion.fast;
    return IgnorePointer(
      ignoring: !visible || !acceptInput,
      child: ExcludeFocus(
        excluding: !visible,
        child: ExcludeSemantics(
          excluding: !visible,
          child: AnimatedSlide(
            offset: visible ? Offset.zero : slideOffset,
            duration: duration,
            curve: ReaderMotion.enter,
            child: AnimatedOpacity(
              opacity: visible ? 1 : 0,
              duration: duration,
              curve: ReaderMotion.enter,
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}

/// 菜单收起时底部一行小进度：左侧章节名（过长省略），右侧章内页码与全书
/// 百分比（保留一位小数，数字不省略）。
class _SmallProgressRow extends StatelessWidget {
  const _SmallProgressRow({
    required this.palette,
    required this.chapterTitle,
    required this.progressText,
  });

  final ReaderThemePalette palette;
  final String chapterTitle;
  final String progressText;

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(
      fontSize: 12,
      color: palette.secondaryText,
      fontFamilyFallback: kShelfSansFallback,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              chapterTitle,
              key: const ValueKey('reader-small-progress-title'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: style,
            ),
          ),
          if (progressText.isNotEmpty) ...<Widget>[
            const SizedBox(width: 12),
            Text(
              progressText,
              key: const ValueKey('reader-small-progress-label'),
              maxLines: 1,
              style: style.copyWith(
                fontFeatures: const <FontFeature>[
                  FontFeature.tabularFigures(),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 全书百分比（保留一位小数）：如 `99.9%`，末页前最多到 99.9%。
String _percentWithDecimal(double fraction) =>
    '${(fraction.clamp(0.0, 1.0) * 100).toStringAsFixed(1)}%';

class _ChromeButton extends StatelessWidget {
  const _ChromeButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.palette,
    required this.onTap,
    this.active,
    this.focusNode,
    this.size = kModuMinTapTarget,
    this.outlined = false,
  });

  final IconData icon;
  final String tooltip;
  final ReaderThemePalette palette;
  final VoidCallback? onTap;
  final bool? active;
  final FocusNode? focusNode;
  final double size;
  final bool outlined;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onTap,
      focusNode: focusNode,
      isSelected: active,
      icon: Icon(icon, size: 20),
      style: _readerIconStyle(
        palette,
        active: active ?? false,
        size: size,
        outlined: outlined,
      ),
    );
  }
}

/// 顶栏独立刷新按钮：默认 22px 刷新图标；刷新中换成 20px 进度环并禁用。
/// 目录 / 章节加载或刷新中禁用，图标按 38% 透明度显示。
class _RefreshButton extends StatelessWidget {
  const _RefreshButton({
    super.key,
    required this.palette,
    required this.refreshing,
    required this.enabled,
    required this.onTap,
    this.size = kModuMinTapTarget,
  });

  final ReaderThemePalette palette;
  final bool refreshing;
  final bool enabled;
  final VoidCallback onTap;
  final double size;

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final Widget icon;
    if (refreshing) {
      icon = SizedBox(
        width: 20,
        height: 20,
        child: CircularProgressIndicator(
          strokeWidth: 2,
          color: palette.accent,
          // 减少动效时不用旋转动画，改为静态弧线。
          value: reduceMotion ? 0.72 : null,
        ),
      );
    } else {
      icon = const Icon(Icons.refresh_rounded, size: 22);
    }
    return Semantics(
      label: refreshing ? '正在刷新' : '刷新',
      button: true,
      enabled: enabled,
      container: true,
      excludeSemantics: true,
      onTap: enabled ? onTap : null,
      child: IconButton(
        tooltip: '刷新',
        onPressed: enabled ? onTap : null,
        style: _readerIconStyle(palette, size: size).copyWith(
          foregroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.disabled)) {
              return palette.text.withValues(alpha: 0.38);
            }
            return palette.text;
          }),
        ),
        icon: icon,
      ),
    );
  }
}

/// 主题揭示的旧画面裁剪：保留圆形之外的区域，圆内露出新主题。
class _ThemeRevealClipper extends CustomClipper<Path> {
  const _ThemeRevealClipper({required this.center, required this.radius});

  final Offset center;
  final double radius;

  @override
  Path getClip(Size size) {
    final bounds = Path()..addRect(Offset.zero & size);
    if (radius <= 0) return bounds;
    final revealed = Path()
      ..addOval(Rect.fromCircle(center: center, radius: radius));
    return Path.combine(PathOperation.difference, bounds, revealed);
  }

  @override
  bool shouldReclip(_ThemeRevealClipper oldClipper) =>
      oldClipper.center != center || oldClipper.radius != radius;
}

class _ProgressText extends StatelessWidget {
  const _ProgressText({
    required this.top,
    required this.bottom,
    required this.palette,
  });

  final String top;
  final String bottom;
  final ReaderThemePalette palette;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: <Widget>[
        Text(
          top,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: palette.text,
            fontFamilyFallback: kShelfSansFallback,
            fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
          ),
        ),
        const SizedBox(height: 1),
        Text(
          bottom,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 11,
            color: palette.secondaryText,
            fontFamilyFallback: kShelfSansFallback,
          ),
        ),
      ],
    );
  }
}

/// 覆盖翻页跟手拖动使用的水平拖动识别器：补一个取消标记（见 [cancelled]）。
class _CoverDragGestureRecognizer extends HorizontalDragGestureRecognizer {
  /// 本次收尾是否由 PointerCancelEvent 触发。
  ///
  /// Flutter 在「已接受的拖动」被取消时也回调 `onEnd`（`DragEndDetails` 不带
  /// 取消标记），只有未接受的取消才走 `onCancel`。补这个标记才能让松手判定
  /// 区分「抬手」与「取消」：取消一律回弹，不提交翻页。
  bool cancelled = false;

  @override
  void addAllowedPointer(PointerDownEvent event) {
    cancelled = false;
    super.addAllowedPointer(event);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerCancelEvent) cancelled = true;
    super.handleEvent(event);
  }
}

/// 覆盖翻页（cover）：当前页整页跟随手指水平平移，下层目标页静止露出。
///
/// 视觉叠层：上层是当前页（或轻点翻页时滑出的旧页），整页 `Transform.translate`，
/// 不缩放不旋转；下层是静止的目标页（或新跨页）。移动边缘贴接缝阴影（28 px
/// 渐隐，方向随拖动镜像）、2 px 分界线与圆形手柄，随边缘同步移动。
/// 松手按进度（≥ 35%）或同向速度（≥ 400 px/s）收尾：240 ms easeOutCubic 把
/// 进度收到 1 后提交翻页，否则同样 240 ms 回弹到 0；轻点翻页走同一套叠层，
/// 280 ms easeOutCubic，隐藏手柄。手势被系统取消时一律回弹。换章、重排、
/// 减少动效或动画设置切换时直切。
class _CoverPageTurn extends StatefulWidget {
  const _CoverPageTurn({
    required this.child,
    required this.scope,
    required this.direction,
    required this.paper,
    required this.palette,
    required this.viewportWidth,
    required this.pageHeight,
    required this.spreadWidth,
    required this.nextPage,
    required this.prevPage,
    required this.onCommit,
  });

  /// 当前跨页内容（带 spreadKey 的 KeyedSubtree）。
  final Widget child;

  /// 章与排版标识（当前 layoutKey）：变化说明换章或重排，直切不播动画。
  final String scope;

  /// 翻页方向：1 向前（当前页向左滑出），-1 向后（当前页向右滑出）。
  final int direction;

  /// 页面纸色。
  final Color paper;

  /// 阅读主题调色：接缝阴影、分界线与手柄配色随浅/深色主题适配。
  final ReaderThemePalette palette;

  /// 手势热区宽度（正文区整宽，含左右留白）。
  final double viewportWidth;

  /// 页高（手柄垂直居中、阴影铺满页高）。
  final double pageHeight;

  /// 跨页宽度：跟手平移 100% 的基准，也是接缝裁剪范围。
  final double spreadWidth;

  /// 下一页预览；null 表示已到本章末页（松手后走换章直切）。
  final Widget? nextPage;

  /// 上一页预览；null 表示已到本章首页（松手后走换章直切）。
  final Widget? prevPage;

  /// 收尾到位后提交翻页：由父级更新 `_pageIndex`，不重播自动动画。
  final ValueChanged<int> onCommit;

  /// 轻点自动翻页时长。
  static const Duration duration = Duration(milliseconds: 280);

  /// 松手收尾（完成或回弹）时长。
  static const Duration settleDuration = Duration(milliseconds: 240);

  /// 完成翻页所需的最小进度，相对跨页宽（单栏=页宽；双栏=两页+栏间距）。
  static const double commitThreshold = 0.35;

  /// 完成翻页所需的最小同向速度（px/s）；进度口径同 [commitThreshold]：
  /// 相对跨页宽（单栏=页宽；双栏=两页+栏间距）。
  static const double commitVelocity = 400;

  /// 接缝阴影宽度（px）。
  static const double shadowWidth = 28;

  /// 本章首/末页没有目标页时保留的跟手阻力比例。
  static const double boundaryResistance = 0.22;

  /// 跟手拖动死区（px）：位移未超过它时不计进度、不切换方向，
  /// 避免原点 1 px 抖动反复换 underlay 与左右接缝。
  static const double dragDeadZone = 8;

  /// 手柄最小直径，以及相对跨页宽的比例。
  static const double gripMinDiameter = 44;
  static const double gripWidthRatio = 0.12;

  static const ValueKey<String> underlayKey = ValueKey(
    'reader-page-turn-underlay',
  );
  static const ValueKey<String> foregroundKey = ValueKey(
    'reader-page-turn-foreground',
  );
  static const ValueKey<String> shadowKey = ValueKey(
    'reader-page-turn-shadow',
  );
  static const ValueKey<String> handleKey = ValueKey(
    'reader-page-turn-handle',
  );

  @override
  State<_CoverPageTurn> createState() => _CoverPageTurnState();
}

class _CoverPageTurnState extends State<_CoverPageTurn>
    with SingleTickerProviderStateMixin {
  /// 进度 0→1；乘上 [_sign] 得到有符号进度。拖动时直接赋值，收尾与自动播由动画驱动。
  late final AnimationController _controller;

  /// 方向：1 向前（上层页左移，右侧露出目标页），-1 向后，0 静止。
  int _sign = 0;

  /// 轻点自动翻页时滑出的旧跨页；静止时为 null。
  Widget? _exiting;

  /// 轻点自动翻页进行中（隐藏手柄）。
  bool _autoPlaying = false;

  /// 跟手拖动进行中。
  bool _dragging = false;

  /// 松手收尾动画进行中。
  bool _settling = false;

  /// 拖动起点（手势局部坐标）与最近一次原始进度（未计阻力）。
  double _dragStartX = 0;
  double _dragRaw = 0;

  /// 收尾动画的目标进度：0 回弹 / 1 完成。
  double _settleTarget = 0;

  /// 提交翻页后新跨页的 key：命中即直切，不重播 280 ms 自动动画。
  Key? _committedKey;

  /// 动画代数：新动画或新手势让上一段收尾回调失效。
  int _animToken = 0;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: _CoverPageTurn.settleDuration,
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  // ---- 跟手手势 ----

  Widget? _targetFor(int sign) {
    if (sign > 0) return widget.nextPage;
    if (sign < 0) return widget.prevPage;
    return null;
  }

  void _handleDragStart(DragStartDetails details) {
    // 先清掉旧的提交标记：收尾途中再次按下时，下面落地这次翻页会重新写入新标记。
    _committedKey = null;
    // 上一段自动翻页/收尾还没走完：先落地再开始新的跟手，避免两层动画叠加。
    if (_autoPlaying) _finishAutoPlay();
    if (_settling) _abortSettle();
    _animToken++;
    _dragging = true;
    _dragStartX = details.localPosition.dx;
    _dragRaw = 0;
  }

  void _handleDragUpdate(DragUpdateDetails details) {
    if (!_dragging) return;
    final width = widget.spreadWidth;
    if (width <= 0) return;
    // 相对位移：始终相对拖动起点，反向拖回原点不会跳变。
    final dx = details.localPosition.dx - _dragStartX;
    // 死区：|dx| 未超过死区时视为原点抖动，进度为 0 且不切方向，
    // 反向拖动也必须先回死区再切到另一侧。
    final pastDeadZone = dx.abs() > _CoverPageTurn.dragDeadZone;
    final raw = pastDeadZone
        ? ((dx.abs() - _CoverPageTurn.dragDeadZone) / width)
              .clamp(0.0, 1.0)
              .toDouble()
        : 0.0;
    final sign = !pastDeadZone ? 0 : (dx < 0 ? 1 : -1);
    // 没有可露出的目标页时只留阻力，不把当前页拖空。
    final next = sign == 0
        ? 0.0
        : _targetFor(sign) == null
        ? raw * _CoverPageTurn.boundaryResistance
        : raw;
    _dragRaw = raw;
    // 按住不动没有新事件：画面停在这里，没有惯性也没有自动动画。
    // 进度上限预留死区宽度：拖动平移量 = 进度 × 跨页宽 + 死区宽度，
    // 最多恰好滑出跨页宽；松手把死区折进进度时也不会越过 1（控制器会截断）。
    final capped = math.min(next, _maxDragValue);
    if (sign == _sign && capped == _controller.value) return;
    setState(() {
      _sign = sign;
      _controller.value = capped;
    });
  }

  void _handleDragEnd(DragEndDetails details, {bool cancelled = false}) {
    if (!_dragging) return;
    _dragging = false;
    // 松手瞬间把拖动时额外补回的死区宽度折进进度，否则 extraShift 归零会让
    // 当前页瞬间回跳一个死区宽度（8 px）。
    _foldDragDeadZone();
    if (cancelled) {
      // 系统取消（多指、来电或其它抢占）：无论进度一律回弹，不提交翻页。
      _springBack();
      return;
    }
    final sign = _sign;
    if (sign == 0) {
      _springBack();
      return;
    }
    if (_targetFor(sign) == null) {
      // 本章首/末页没有可预览的目标页：阻力折算后进度很容易过阈值，
      // 松手一律回弹，不能用拖动直接整章跳转（换章走轻点、键盘等原有路径）。
      _springBack();
      return;
    }
    final velocity = details.primaryVelocity ?? 0;
    // 同向速度：向前（下一页）对应手指向左（velocity < 0），取反后才是同向正值。
    final sameWaySpeed = -velocity * sign;
    final complete =
        _dragRaw >= _CoverPageTurn.commitThreshold ||
        sameWaySpeed >= _CoverPageTurn.commitVelocity;
    if (!complete) {
      _springBack();
      return;
    }
    _settleTo(1, _commit);
  }

  void _handleDragCancel() {
    if (!_dragging) return;
    _dragging = false;
    _foldDragDeadZone();
    _springBack();
  }

  /// 拖动进度上限：平移量再补回 [dragDeadZone] 后不超过跨页宽，
  /// 让松手把死区折进进度时不会越过 1、不出现末段跳变。
  double get _maxDragValue {
    final width = widget.spreadWidth;
    if (width <= 0) return 0;
    return math.max(0.0, 1 - _CoverPageTurn.dragDeadZone / width);
  }

  /// 松手时把拖动中额外补回的死区宽度折进进度：拖动平移量 =
  /// 进度 × 跨页宽 + 死区宽度（保证 1:1 跟手），松手后不再补死区，
  /// 若不同步抬高进度，收尾首帧会瞬间回跳一个死区宽度。
  /// [_maxDragValue] 已预留这份宽度，所以这里加完不会越过 1。
  void _foldDragDeadZone() {
    if (_sign == 0) return;
    final width = widget.spreadWidth;
    if (width <= 0) return;
    _controller.value =
        _controller.value + _CoverPageTurn.dragDeadZone / width;
  }

  /// 松手未过阈值（或手势被取消）：240 ms easeOutCubic 回弹到 0。
  void _springBack() {
    _settleTo(0, () {
      if (!mounted) return;
      setState(_resetRest);
    });
  }

  /// 收尾动画：把进度收到 [target]，到位后执行 [onDone]。
  void _settleTo(
    double target,
    VoidCallback onDone, {
    Duration duration = _CoverPageTurn.settleDuration,
  }) {
    _settling = true;
    _settleTarget = target;
    final token = ++_animToken;
    _controller
        .animateTo(target, duration: duration, curve: Curves.easeOutCubic)
        .whenComplete(() {
          if (!mounted || token != _animToken) return;
          onDone();
        });
  }

  /// 收尾途中被新手势接管：完成中的直接提交翻页，回弹中的直接归位。
  void _abortSettle() {
    final target = _settleTarget;
    _settling = false;
    if (target == 1 && _sign != 0 && _targetFor(_sign) != null) {
      _commit();
      return;
    }
    setState(_resetRest);
  }

  /// 收尾到位：把翻页交给父级，并记下新跨页的 key 以免重播自动动画。
  void _commit() {
    final sign = _sign;
    final target = _targetFor(sign);
    setState(() {
      _resetRest();
      _committedKey = target?.key;
    });
    if (sign != 0) widget.onCommit(sign);
  }

  /// 轻点自动翻页结束：移除滑出的旧页，回到静止。
  void _finishAutoPlay() {
    if (!mounted) return;
    setState(() {
      _exiting = null;
      _autoPlaying = false;
      _sign = 0;
      _settling = false;
      _settleTarget = 0;
      _controller.stop();
      _controller.value = 0;
    });
  }

  /// 回到静止：进度、方向、旧页与进行中的动画全部清空。
  void _resetRest() {
    _animToken++;
    _sign = 0;
    _exiting = null;
    _autoPlaying = false;
    _dragging = false;
    _settling = false;
    _settleTarget = 0;
    _controller.stop();
    _controller.value = 0;
  }

  @override
  void didUpdateWidget(covariant _CoverPageTurn oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.child.key == oldWidget.child.key) {
      // 同一跨页：菜单显隐等重建不重启过渡，也不打断进行中的拖动。
      return;
    }
    final committed =
        _committedKey != null && widget.child.key == _committedKey;
    _committedKey = null;
    if (committed) {
      // 跟手收尾已完成：直接落到新跨页，不再播 280 ms 自动动画。
      // 收尾途中又按下的新拖动（快速连翻）保留状态，画面继续跟着手指走。
      if (!_dragging) _resetRest();
      return;
    }
    if (widget.scope != oldWidget.scope) {
      // 换章或排版变化：直切，丢弃旧页与进行中的过渡。
      _resetRest();
      return;
    }
    // 同章内翻页（轻点、键盘或外部跳页）：旧跨页整页滑出，新跨页静止。
    _resetRest();
    _sign = widget.direction;
    _exiting = oldWidget.child;
    _autoPlaying = true;
    _settleTo(1, _finishAutoPlay, duration: _CoverPageTurn.duration);
  }

  @override
  Widget build(BuildContext context) {
    return RawGestureDetector(
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      gestures: <Type, GestureRecognizerFactory>{
        _CoverDragGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<_CoverDragGestureRecognizer>(
              _CoverDragGestureRecognizer.new,
              (_CoverDragGestureRecognizer instance) {
                instance
                  // 相对位移从按下点算起：页面与手指同步，越过触摸阈值也不跳变。
                  ..dragStartBehavior = DragStartBehavior.down
                  ..onStart = _handleDragStart
                  ..onUpdate = _handleDragUpdate
                  ..onCancel = _handleDragCancel
                  ..onEnd = (DragEndDetails details) =>
                      _handleDragEnd(details, cancelled: instance.cancelled);
              },
            ),
      },
      child: SizedBox(
        width: widget.viewportWidth,
        height: widget.pageHeight,
        child: Center(
          child: ClipRect(
            child: SizedBox(
              width: widget.spreadWidth,
              height: widget.pageHeight,
              child: AnimatedBuilder(
                animation: _controller,
                builder: (context, _) => _buildLayers(),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLayers() {
    final value = _controller.value;
    final sign = _sign;
    final autoPlaying = _autoPlaying && _exiting != null;
    // 拖动时平移量比进度多补回死区宽度：手指跟手仍是 1:1（平移量等于相对
    // 位移），只有阈值进度按扣掉死区的位移算。
    final extraShift = _dragging && sign != 0
        ? _CoverPageTurn.dragDeadZone
        : 0.0;
    final offset = -sign * (value * widget.spreadWidth + extraShift);
    // 当前方向是否有可预览的目标页：章首/章末这类边界页没有。
    final hasTarget = sign != 0 && _targetFor(sign) != null;

    // 上层：被拖走/滑出的页；下层：静止露出的页。
    Widget top = widget.child;
    Widget? underlay;
    if (autoPlaying) {
      underlay = widget.child;
      top = _exiting!;
    } else if (hasTarget && value > 0) {
      underlay = _targetFor(sign);
    }

    // 边界页（无目标页）只做阻力跟手：不画接缝与手柄，也不露空白纸面。
    final showSeam = sign != 0 && value > 0 && (autoPlaying || hasTarget);
    // 接近首尾时按剩余距离减淡接缝与手柄，不另播动画。
    final seamOpacity = showSeam
        ? math.min(1.0, 16.0 * math.min(value, 1 - value))
        : 0.0;
    // 接缝贴当前页的移动边缘：向前（当前页左移）取右边缘，向后取左边缘。
    final edge = sign > 0 ? offset + widget.spreadWidth : offset;

    return Stack(
      clipBehavior: Clip.none,
      children: <Widget>[
        if (underlay != null || showSeam)
          Positioned.fill(
            child: IgnorePointer(
              key: _CoverPageTurn.underlayKey,
              child: autoPlaying
                  // 自动翻页时下层就是当前跨页：保留读屏与焦点。
                  ? underlay ?? const SizedBox.shrink()
                  : ExcludeSemantics(
                      child: ExcludeFocus(
                        child:
                            underlay ?? ColoredBox(color: widget.paper),
                      ),
                    ),
            ),
          ),
        Positioned.fill(
          // 拖动时只有平移变化：外层重绘边界让整页内容复用已缓存图层。
          child: RepaintBoundary(
            child: Transform.translate(
              key: _CoverPageTurn.foregroundKey,
              offset: Offset(offset, 0),
              child: DecoratedBox(
                decoration: BoxDecoration(color: widget.paper),
                child: autoPlaying
                    // 滑出的旧页不接受触摸与读屏焦点。
                    ? ExcludeSemantics(child: ExcludeFocus(child: top))
                    : top,
              ),
            ),
          ),
        ),
        if (showSeam) ..._buildSeam(edge, sign, seamOpacity),
      ],
    );
  }

  /// 接缝：渐隐阴影、2 px 分界线与圆形手柄，全部贴当前页移动边缘。
  List<Widget> _buildSeam(double edge, int sign, double opacity) {
    final palette = widget.palette;
    final shadow = <Color>[
      palette.isDark ? const Color(0x99000000) : const Color(0x66111111),
      palette.isDark ? const Color(0x3D000000) : const Color(0x27111111),
      const Color(0x00000000),
    ];
    final diameter = math.max(
      _CoverPageTurn.gripMinDiameter,
      widget.spreadWidth * _CoverPageTurn.gripWidthRatio,
    );
    const shadowWidth = _CoverPageTurn.shadowWidth;
    return <Widget>[
      Positioned(
        key: _CoverPageTurn.shadowKey,
        left: sign > 0 ? edge : edge - shadowWidth,
        top: 0,
        bottom: 0,
        width: shadowWidth,
        child: IgnorePointer(
          child: Opacity(
            opacity: opacity,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: sign > 0
                      ? Alignment.centerLeft
                      : Alignment.centerRight,
                  end: sign > 0
                      ? Alignment.centerRight
                      : Alignment.centerLeft,
                  colors: shadow,
                  stops: const <double>[0, 0.42, 1],
                ),
              ),
            ),
          ),
        ),
      ),
      Positioned(
        left: edge - 1,
        top: 0,
        bottom: 0,
        width: 2,
        child: IgnorePointer(
          child: Opacity(
            opacity: opacity,
            child: ColoredBox(color: palette.accent),
          ),
        ),
      ),
      // 自动翻页时隐藏手柄，只留接缝阴影与分界线。
      if (!_autoPlaying)
        Positioned(
          key: _CoverPageTurn.handleKey,
          left: edge - diameter / 2,
          top: widget.pageHeight / 2 - diameter / 2,
          width: diameter,
          height: diameter,
          child: IgnorePointer(
            child: Opacity(
              opacity: opacity,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: palette.accent,
                  shape: BoxShape.circle,
                  border: Border.all(color: palette.background, width: 2),
                  boxShadow: const <BoxShadow>[
                    BoxShadow(
                      color: Color(0x401E392E),
                      offset: Offset(0, 3),
                      blurRadius: 10,
                    ),
                  ],
                ),
                child: Center(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(
                        Icons.chevron_left_rounded,
                        size: diameter * 0.38,
                        color: palette.onAccent,
                      ),
                      Icon(
                        Icons.chevron_right_rounded,
                        size: diameter * 0.38,
                        color: palette.onAccent,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
    ];
  }
}

/// 判定单页内容是否超出页框时的浮点噪声容忍（像素）。
const double _pageOverflowTolerance = 0.01;

/// 单页正文：按分页块顺序排版，样式与测量时完全一致（同一份完整 TextStyle、
/// 同一对齐方式、同一 locale，且都不做文本缩放）。
/// 一段着色区间（按 start 升序、互不重叠）：角色色只依赖 speakerId 是否非空。
class _TintRun {
  const _TintRun(this.start, this.end, this.color);

  final int start;
  final int end;
  final Color color;
}

/// 正文装饰：当前句高亮范围 [highlightStart, highlightEnd) 与对白角色色。
class _ReadingDecorations {
  const _ReadingDecorations({
    this.highlightStart,
    this.highlightEnd,
    required this.highlightColor,
    this.tintRuns = const <_TintRun>[],
  });

  final int? highlightStart;
  final int? highlightEnd;
  final Color highlightColor;

  /// 已解析好颜色的着色区间（按 start 升序），正文分块用单调指针查找。
  final List<_TintRun> tintRuns;

  bool get hasHighlight =>
      highlightStart != null &&
      highlightEnd != null &&
      highlightEnd! > highlightStart!;

  bool get hasTint => tintRuns.isNotEmpty;

  bool get isEmpty => !hasHighlight && !hasTint;
}

/// speakerId 不在名册时的稳定取色序号（同一 id 始终同色）。
int _stableSpeakerColorIndex(String speakerId) {
  var hash = 0;
  for (final unit in speakerId.codeUnits) {
    hash = (hash * 31 + unit) & 0x7fffffff;
  }
  return hash;
}

/// 把一段正文（[text] 的前 [prefixLength] 个字符为缩进前缀，不参与装饰）
/// 按当前句高亮与角色着色切成 spans。
///
/// 只给 span 设置 backgroundColor / color，不改字号、字重、行高与字族，
/// 因此排版度量与未装饰时完全一致。[startOffset] 是正文部分（去掉前缀后）
/// 在章节 normalizedContent 中的起始偏移。
List<InlineSpan> _decoratedSpans({
  required String text,
  required int prefixLength,
  required int startOffset,
  required _ReadingDecorations decorations,
  TextStyle? firstCharStyle,
  int firstCharLength = 0,
}) {
  final spans = <InlineSpan>[];
  final safePrefix = prefixLength.clamp(0, text.length);
  if (safePrefix > 0) {
    spans.add(TextSpan(text: text.substring(0, safePrefix)));
  }
  final body = text.substring(safePrefix);
  if (body.isEmpty) return spans;
  final bodyStart = startOffset;
  final bodyEnd = startOffset + body.length;
  final boundaries = <int>{0, body.length};
  void addBoundary(int offset) {
    if (offset > bodyStart && offset < bodyEnd) {
      boundaries.add(offset - bodyStart);
    }
  }

  if (decorations.hasHighlight) {
    addBoundary(decorations.highlightStart!);
    addBoundary(decorations.highlightEnd!);
  }
  if (decorations.hasTint) {
    for (final run in decorations.tintRuns) {
      if (run.end <= bodyStart) continue;
      if (run.start >= bodyEnd) break;
      addBoundary(run.start);
      addBoundary(run.end);
    }
  }
  if (firstCharStyle != null &&
      firstCharLength > 0 &&
      firstCharLength < body.length) {
    boundaries.add(firstCharLength);
  }
  final sorted = boundaries.toList()..sort();
  final tintRuns = decorations.tintRuns;
  var tintCursor = 0;
  for (var i = 0; i + 1 < sorted.length; i++) {
    final from = sorted[i];
    final to = sorted[i + 1];
    if (to <= from) continue;
    final chunk = body.substring(from, to);
    final absolute = bodyStart + from;
    Color? background;
    if (decorations.hasHighlight &&
        absolute >= decorations.highlightStart! &&
        absolute < decorations.highlightEnd!) {
      background = decorations.highlightColor;
    }
    Color? foreground;
    if (decorations.hasTint) {
      // 分块与着色区间都按起点递增：单调推进指针，O(n + m)。
      while (tintCursor < tintRuns.length &&
          tintRuns[tintCursor].end <= absolute) {
        tintCursor++;
      }
      if (tintCursor < tintRuns.length) {
        final run = tintRuns[tintCursor];
        if (absolute >= run.start && absolute < run.end) {
          foreground = run.color;
        }
      }
    }
    TextStyle? style;
    if (firstCharStyle != null && from == 0 && firstCharLength > 0) {
      style = firstCharStyle.copyWith(
        backgroundColor: background,
        color: foreground,
      );
    } else if (background != null || foreground != null) {
      style = TextStyle(backgroundColor: background, color: foreground);
    }
    spans.add(
      style == null
          ? TextSpan(text: chunk)
          : TextSpan(text: chunk, style: style),
    );
  }
  return spans;
}

class _PageContent extends StatelessWidget {
  const _PageContent({
    required this.slice,
    required this.settings,
    required this.ink,
    this.decorations,
  });

  final PageSlice slice;
  final ReaderSettings settings;
  final Color ink;

  /// 当前句高亮与角色着色；为空时保持原纯文本渲染（分页测量也不受影响）。
  final _ReadingDecorations? decorations;

  @override
  Widget build(BuildContext context) {
    final bodyStyle = readerBodyTextStyle(settings).copyWith(color: ink);
    final titleStyle = readerPageTitleStyle(settings).copyWith(color: ink);
    final paragraphGap = settings.paragraphGapPixels();
    final titleGap = readerTitleGap(settings);
    final align = readerTextAlignFor(settings.align);
    final locale = Localizations.maybeLocaleOf(context);
    final decorations = this.decorations;
    final indentPrefix = settings.firstLineIndent
        ? ReaderSettings.indentPrefix
        : '';

    final children = <Widget>[];
    // 分页给出的块高累加起来就是这一页应有的内容高度，用来校验实际页框。
    var contentHeight = 0.0;
    for (var i = 0; i < slice.blocks.length; i++) {
      final block = slice.blocks[i];
      final top = i > 0 && !block.isTitle && block.isParagraphStart
          ? paragraphGap
          : 0.0;
      final bottom = block.isTitle ? titleGap : 0.0;
      contentHeight += top + block.height + bottom;
      final Widget blockChild;
      if (block.isTitle || decorations == null || decorations.isEmpty) {
        blockChild = Text(
          block.text,
          style: block.isTitle ? titleStyle : bodyStyle,
          textAlign: block.isTitle ? TextAlign.start : align,
          locale: locale,
          softWrap: true,
        );
      } else {
        // 分页块首块含首行缩进前缀（不属于规范化正文偏移）；装饰只覆盖正文部分。
        final prefixLength =
            block.isParagraphStart &&
                indentPrefix.isNotEmpty &&
                block.text.startsWith(indentPrefix)
            ? indentPrefix.length
            : 0;
        blockChild = Text.rich(
          TextSpan(
            children: _decoratedSpans(
              text: block.text,
              prefixLength: prefixLength,
              startOffset: block.startOffset,
              decorations: decorations,
            ),
          ),
          style: bodyStyle,
          textAlign: align,
          locale: locale,
          softWrap: true,
        );
      }
      children.add(
        Padding(
          padding: EdgeInsets.only(top: top, bottom: bottom),
          child: Semantics(header: block.isTitle, child: blockChild),
        ),
      );
    }

    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: children,
    );

    return ClipRect(
      child: MediaQuery.withNoTextScaling(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final overflow = contentHeight - constraints.maxHeight;
            assert(
              overflow <= _pageOverflowTolerance,
              '单页内容高度 ${contentHeight.toStringAsFixed(2)} 超出页高 '
              '${constraints.maxHeight.toStringAsFixed(2)}：'
              '分页测量与渲染样式不一致，末行会被页底裁掉',
            );
            if (overflow > _pageOverflowTolerance) {
              // 兜底：整页等比缩小，而不是把末行默默裁掉。
              return FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.topLeft,
                child: SizedBox(width: constraints.maxWidth, child: content),
              );
            }
            return content;
          },
        ),
      ),
    );
  }
}

/// 章末导航卡片（滚动模式）。
class _ChapterEndCard extends StatelessWidget {
  const _ChapterEndCard({
    required this.palette,
    required this.label,
    required this.title,
    required this.icon,
    required this.onTap,
    this.trailingIcon = false,
  });

  final ReaderThemePalette palette;
  final String label;
  final String title;
  final IconData icon;
  final VoidCallback onTap;
  final bool trailingIcon;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: palette.surface,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 48),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: palette.divider),
          ),
          child: Row(
            children: <Widget>[
              if (!trailingIcon) ...<Widget>[
                Icon(icon, size: 20, color: palette.accent),
                const SizedBox(width: 4),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: trailingIcon
                      ? CrossAxisAlignment.end
                      : CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 1.0,
                        color: palette.accent,
                        fontFamilyFallback: kShelfSansFallback,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: trailingIcon ? TextAlign.end : TextAlign.start,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: palette.text,
                        fontFamilyFallback: kShelfSansFallback,
                      ),
                    ),
                  ],
                ),
              ),
              if (trailingIcon) ...<Widget>[
                const SizedBox(width: 4),
                Icon(icon, size: 20, color: palette.accent),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

ReaderThemePalette _paletteFor(ReaderSettings settings, ReaderPaper paper) {
  final colors = ModuPalette.forBrightness(paper.brightness);
  return ReaderThemePalette(
    id: settings.themeId,
    background: paper.background,
    surface: colors.surface,
    text: paper.ink,
    secondaryText: Color.lerp(paper.ink, paper.muted, 0.48)!,
    accent: colors.green,
    onAccent: colors.onGreen,
    divider: paper.muted.withValues(alpha: 0.26),
    swatch: paper.background,
    isDark: paper.brightness == Brightness.dark,
  );
}

/// 把 [OfflineVoiceStore] 适配为「语音服务」面板的离线包存储接口。
class _ReaderTtsOfflinePackStore implements TtsOfflinePackStore {
  _ReaderTtsOfflinePackStore(this._store);

  final OfflineVoiceStore _store;

  @override
  List<OfflineVoicePackView> get packs => <OfflineVoicePackView>[
    for (final pack in kOfflineVoicePacks)
      OfflineVoicePackView(
        id: pack.id,
        name: pack.label,
        description: pack.description,
        sizeMegabytes: (pack.sizeBytes ?? 0) / (1024 * 1024),
        voiceCount: pack.voiceCount,
      ),
  ];

  OfflineVoicePack? _packById(String packId) {
    for (final pack in kOfflineVoicePacks) {
      if (pack.id == packId) return pack;
    }
    return null;
  }

  @override
  Future<Set<String>> installedPackIds() async {
    final installed = <String>{};
    for (final pack in kOfflineVoicePacks) {
      try {
        final status = await _store.status(pack);
        if (status.installed) installed.add(pack.id);
      } catch (_) {}
    }
    return installed;
  }

  @override
  Future<void> downloadPack(
    String packId, {
    void Function(double? progress)? onProgress,
  }) async {
    final pack = _packById(packId);
    if (pack == null) throw StateError('未知离线语音包：$packId');
    await _store.download(
      pack,
      onProgress: (received, total) {
        onProgress?.call(total > 0 ? (received / total).clamp(0.0, 1.0) : null);
      },
    );
  }

  @override
  Future<void> deletePack(String packId) async {
    final pack = _packById(packId);
    if (pack == null) return;
    await _store.remove(pack);
  }
}
