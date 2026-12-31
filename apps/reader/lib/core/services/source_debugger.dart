import 'dart:async';

import 'http_log_sanitizer.dart';
import '../contracts/book_source_repository.dart';
import '../models/book_source.dart';
import '../parser/parser.dart';
import '../parser/verify_search_keywords.dart';

/// 调试通道占用提示（对应兼容规范第 3 节）。
const String debugChannelBusyMessage = '调试通道占用中，请稍后重试';

/// 调试通道已被占用时抛出。
class DebugChannelBusyException implements Exception {
  const DebugChannelBusyException();

  @override
  String toString() => debugChannelBusyMessage;
}

/// 调试 key 形态（对应 debugHelp.md）。
enum DebugKeyKind {
  /// 关键词搜索。
  search,

  /// `名称::发现URL` 发现。
  explore,

  /// 详情页 URL。
  bookInfo,

  /// `++目录URL` 目录。
  toc,

  /// `--正文URL` 正文。
  content,
}

/// 解析后的调试 key。
class ParsedDebugKey {
  const ParsedDebugKey({
    required this.kind,
    required this.value,
    this.exploreUrl,
  });

  final DebugKeyKind kind;

  /// 搜索关键词 / 发现分类名称 / 目标 URL。
  final String value;

  /// 发现 URL（仅 [DebugKeyKind.explore] 非空）。
  final String? exploreUrl;
}

/// 解析调试 key。
///
/// 形态优先级：`++` 目录 → `--` 正文 → `::` 发现 → http(s) URL 详情 → 关键词搜索。
ParsedDebugKey parseDebugKey(String rawKey) {
  final key = rawKey.trim();
  if (key.isEmpty) {
    throw const FormatException('调试 key 不能为空');
  }
  if (key.startsWith('++')) {
    final url = key.substring(2).trim();
    if (url.isEmpty) {
      throw const FormatException('目录调试 key 缺少 URL');
    }
    return ParsedDebugKey(kind: DebugKeyKind.toc, value: url);
  }
  if (key.startsWith('--')) {
    final url = key.substring(2).trim();
    if (url.isEmpty) {
      throw const FormatException('正文调试 key 缺少 URL');
    }
    return ParsedDebugKey(kind: DebugKeyKind.content, value: url);
  }
  final sep = key.indexOf('::');
  if (sep >= 0) {
    final name = key.substring(0, sep).trim();
    final url = key.substring(sep + 2).trim();
    if (url.isEmpty) {
      throw const FormatException('发现调试 key 缺少发现 URL');
    }
    return ParsedDebugKey(
      kind: DebugKeyKind.explore,
      value: name,
      exploreUrl: url,
    );
  }
  final lower = key.toLowerCase();
  if (lower.startsWith('http://') || lower.startsWith('https://')) {
    return ParsedDebugKey(kind: DebugKeyKind.bookInfo, value: key);
  }
  return ParsedDebugKey(kind: DebugKeyKind.search, value: key);
}

/// 调试事件：日志行或终态（1000 完成 / -1 错误）。
///
/// 中间 state 10/20/30/40 仅内部使用，不作为事件发出。
class DebugEvent {
  const DebugEvent.log(String this.text) : state = null, timedOut = false;

  const DebugEvent.state(int this.state, {this.timedOut = false}) : text = null;

  final String? text;
  final int? state;
  final bool timedOut;

  bool get isLog => text != null;

  bool get isTerminal =>
      state == SourceDebugger.stateDone || state == SourceDebugger.stateError;
}

/// 调试会话汇总结果（供 MCP 等非流式调用方使用）。
class DebugResult {
  const DebugResult({
    required this.logs,
    required this.state,
    this.timedOut = false,
  });

  final List<String> logs;

  /// 终态：1000 完成 / -1 错误。
  final int state;
  final bool timedOut;

  bool get isSuccess => state == SourceDebugger.stateDone;

  String get text => logs.join('\n');
}

/// 候选验证的单个阶段结果。
class VerificationStage {
  const VerificationStage({
    required this.stage,
    required this.ok,
    required this.message,
  });

  /// 阶段名：search / explore / bookInfo / toc / content（或 delete 草案占位）。
  final String stage;
  final bool ok;
  final String message;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'stage': stage,
    'ok': ok,
    'message': message,
  };

  factory VerificationStage.fromJson(Map<String, dynamic> json) {
    final stage = json['stage'];
    final ok = json['ok'];
    final message = json['message'];
    if (stage is! String || ok is! bool || message is! String) {
      throw const FormatException('VerificationStage 字段类型非法');
    }
    return VerificationStage(stage: stage, ok: ok, message: message);
  }
}

/// 候选书源验证快照（只读，不含任何持久化引用）。
class CandidateVerification {
  const CandidateVerification({
    required this.verified,
    required this.stages,
    required this.checkedAt,
  });

  final bool verified;
  final List<VerificationStage> stages;
  final DateTime checkedAt;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'verified': verified,
    'stages': <Map<String, dynamic>>[for (final s in stages) s.toJson()],
    'checkedAt': checkedAt.toIso8601String(),
  };

  factory CandidateVerification.fromJson(Map<String, dynamic> json) {
    final verified = json['verified'];
    final rawStages = json['stages'];
    final rawCheckedAt = json['checkedAt'];
    if (verified is! bool || rawStages is! List || rawCheckedAt is! String) {
      throw const FormatException('CandidateVerification 字段类型非法');
    }
    final checkedAt = DateTime.tryParse(rawCheckedAt);
    if (checkedAt == null) {
      throw const FormatException('CandidateVerification.checkedAt 不是合法时间');
    }
    final stages = <VerificationStage>[];
    for (final item in rawStages) {
      if (item is! Map) {
        throw const FormatException('CandidateVerification.stages 条目必须是对象');
      }
      stages.add(VerificationStage.fromJson(Map<String, dynamic>.from(item)));
    }
    return CandidateVerification(
      verified: verified,
      stages: List<VerificationStage>.unmodifiable(stages),
      checkedAt: checkedAt,
    );
  }
}

/// 候选验证被调用方取消时抛出（不产生验证结果，不改动任何状态）。
class VerificationCancelledException implements Exception {
  const VerificationCancelledException();

  @override
  String toString() => '候选验证已取消';
}

/// 书源调试服务：按 key 形态执行搜索 / 发现 / 详情 / 目录 / 正文解析，
/// 输出带耗时前缀的逐行日志，结束时给出终态（1000 / -1）。
///
/// 不绑定传输层：WS 可直接消费 [debug] 返回的事件流，MCP 可使用 [run] 收集文本。
/// 同一时间只允许一个调试会话，占用时 [debug] 抛出 [DebugChannelBusyException]。
class SourceDebugger {
  SourceDebugger({
    required this.repository,
    required this.parser,
    this.defaultTimeout = const Duration(seconds: 120),
  }) : assert(defaultTimeout > Duration.zero, 'defaultTimeout 必须大于 0');

  final BookSourceRepository repository;
  final SourceParser parser;

  /// 默认调试超时（对应 MCP `debug_source` 默认 120s）。
  final Duration defaultTimeout;

  /// 中间态（内部使用，不发送）。
  static const int stateSearch = 10;
  static const int stateExplore = 20;
  static const int stateBookInfo = 30;
  static const int stateToc = 40;

  /// 终态：解析完成。
  static const int stateDone = 1000;

  /// 终态：错误（含超时）。
  static const int stateError = -1;

  /// 候选验证阶段名（固定）。
  static const String verifyStageSearch = 'search';
  static const String verifyStageExplore = 'explore';
  static const String verifyStageBookInfo = 'bookInfo';
  static const String verifyStageToc = 'toc';
  static const String verifyStageContent = 'content';

  int? _activeSession;
  int _sessionCounter = 0;

  /// 当前是否有调试会话占用通道。
  bool get isBusy => _activeSession != null;

  /// 开始调试会话并返回事件流。
  ///
  /// 通道被占用时同步抛出 [DebugChannelBusyException]。
  /// 流中依次发出日志事件（带 `[+Nms] ` 耗时前缀），最后发出终态事件：
  /// - [stateDone]：解析完成；
  /// - [stateError]：解析失败或超时（超时前会附加超时提示日志，`timedOut = true`）。
  Stream<DebugEvent> debug({
    required String bookSourceUrl,
    required String key,
    Duration? timeout,
  }) {
    if (_activeSession != null) {
      throw const DebugChannelBusyException();
    }
    final session = ++_sessionCounter;
    _activeSession = session;
    final effectiveTimeout = timeout ?? defaultTimeout;
    final controller = StreamController<DebugEvent>();
    final stopwatch = Stopwatch()..start();
    var finished = false;
    Timer? timer;

    void release() {
      if (_activeSession == session) _activeSession = null;
    }

    void log(String message) {
      if (finished || controller.isClosed) return;
      controller.add(
        DebugEvent.log('[+${stopwatch.elapsedMilliseconds}ms] $message'),
      );
    }

    void finish(int state, {bool timedOut = false}) {
      if (finished) return;
      finished = true;
      timer?.cancel();
      release();
      if (!controller.isClosed) {
        controller.add(DebugEvent.state(state, timedOut: timedOut));
        controller.close();
      }
    }

    timer = Timer(effectiveTimeout, () {
      if (finished) return;
      log('[调试超时 ${effectiveTimeout.inSeconds}s，以上为已收到的部分日志]');
      finish(stateError, timedOut: true);
    });

    controller.onCancel = () {
      if (finished) return;
      finished = true;
      timer?.cancel();
      release();
    };

    unawaited(() async {
      try {
        await _execute(
          bookSourceUrl: bookSourceUrl,
          key: key,
          log: log,
          isActive: () => !finished,
        );
        finish(stateDone);
      } catch (error) {
        if (finished) return;
        log(_formatError(error));
        finish(stateError);
      }
    }());

    return controller.stream;
  }

  /// 运行调试会话并收集全部日志与终态（供 MCP 等非流式调用方使用）。
  Future<DebugResult> run({
    required String bookSourceUrl,
    required String key,
    Duration? timeout,
  }) async {
    final logs = <String>[];
    var state = stateError;
    var timedOut = false;
    final stream = debug(
      bookSourceUrl: bookSourceUrl,
      key: key,
      timeout: timeout,
    );
    await for (final event in stream) {
      final text = event.text;
      if (text != null) {
        logs.add(text);
        continue;
      }
      final eventState = event.state;
      if (eventState != null) {
        state = eventState;
        timedOut = event.timedOut;
      }
    }
    return DebugResult(logs: logs, state: state, timedOut: timedOut);
  }

  /// 对候选书源执行只读完整验证链：搜索（无结果且有探索规则时回落探索）
  /// → 详情 → 目录 → 首章正文。
  ///
  /// 不读写任何持久化：使用临时 [SourceParser] 复用当前规则引擎、HTTP 客户端与
  /// [SourceParser.rateLimiter] / [SourceParser.webView] 能力；
  /// [searchKeyword] 为空时从 [kVerifySearchKeywords] 随机取一个关键词
  /// （可用 [randomInt] 固定选词结果），并在搜索阶段文案记录实际关键词；
  /// 不修改 [debug]/[DebugResult] 行为，也不占用调试通道。
  /// 阶段失败/超时/异常均记录为 `ok=false` 并继续或跳过后续阶段，不向上抛出；
  /// [isCancelled] 提供时在每个阶段进入前检查，返回 true 则中止后续阶段并抛出
  /// [VerificationCancelledException]（不返回部分验证结果）；
  /// 仅 [maxPages] 等参数非法时抛 [ArgumentError]。
  Future<CandidateVerification> verifyCandidate(
    BookSource source, {
    Duration? timeout,
    int maxPages = 20,
    String searchKeyword = '',
    int? Function(int max)? randomInt,
    bool Function()? isCancelled,
  }) async {
    if (maxPages <= 0) {
      throw ArgumentError.value(maxPages, 'maxPages', '必须大于 0');
    }
    void checkCancelled() {
      if (isCancelled != null && isCancelled()) {
        throw const VerificationCancelledException();
      }
    }

    final trimmedKeyword = searchKeyword.trim();
    final keyword = trimmedKeyword.isEmpty
        ? pickVerifyKeyword(randomInt: randomInt)
        : trimmedKeyword;
    final effectiveTimeout = timeout ?? defaultTimeout;
    // 候选书源的调试与验证请求均由 candidateParser 经 SourceParser._buildRequest
    // 构造，书源级 enabledCookieJar 等请求配置随候选 BookSource 传入。
    // 共享当前 parser 的 webView 实例，确保候选验证与应用内解析发出相同能力。
    final candidateParser = SourceParser(
      ruleEngine: parser.ruleEngine,
      httpClient: parser.httpClient,
      rateLimiter: parser.rateLimiter,
      jsEvaluator: parser.jsEvaluator,
      webView: parser.webView,
      maxPages: maxPages,
      browserAwaitHost: parser.browserAwaitHost,
      cookieStore: parser.cookieStore,
      challengeRetryDelay: parser.challengeRetryDelay,
    );
    final stages = <VerificationStage>[];
    final stopwatch = Stopwatch()..start();

    Future<T> run<T>(Future<T> Function() action) {
      final remaining = effectiveTimeout - stopwatch.elapsed;
      if (remaining <= Duration.zero) {
        return Future<T>.error(TimeoutException('验证超时', effectiveTimeout));
      }
      return action().timeout(remaining);
    }

    SearchBook? book;

    // 1. 搜索
    checkCancelled();
    try {
      final books = await run(() => candidateParser.search(source, keyword));
      final valid = books.where((b) => b.bookUrl.trim().isNotEmpty).toList();
      if (valid.isEmpty) {
        stages.add(
          VerificationStage(
            stage: verifyStageSearch,
            ok: false,
            message: '搜索结果为空或缺少有效 bookUrl，搜索关键词：$keyword',
          ),
        );
      } else {
        book = valid.first;
        stages.add(
          VerificationStage(
            stage: verifyStageSearch,
            ok: true,
            message:
                '搜索到 ${valid.length} 条结果，选用《${valid.first.name}》，'
                '搜索关键词：$keyword',
          ),
        );
      }
    } catch (error) {
      stages.add(
        VerificationStage(
          stage: verifyStageSearch,
          ok: false,
          message:
              '${_describeVerifyError(error, effectiveTimeout)}'
              '，搜索关键词：$keyword',
        ),
      );
    }

    // 2. 探索回落：仅当搜索无有效结果且书源配置了探索规则时执行。
    checkCancelled();
    if (book == null && _hasExploreRule(source)) {
      try {
        final categories = await candidateParser.parseExploreUrlAsync(source);
        final category = categories.firstWhere(
          (c) => c.url.trim().isNotEmpty,
          orElse: () => categories.first,
        );
        final books = await run(
          () => candidateParser.exploreBooks(source, category, page: 1),
        );
        final valid = books.where((b) => b.bookUrl.trim().isNotEmpty).toList();
        if (valid.isEmpty) {
          stages.add(
            const VerificationStage(
              stage: verifyStageExplore,
              ok: false,
              message: '发现结果为空或缺少有效 bookUrl',
            ),
          );
        } else {
          book = valid.first;
          stages.add(
            VerificationStage(
              stage: verifyStageExplore,
              ok: true,
              message: '发现回落成功（${category.title}），选用《${book.name}》',
            ),
          );
        }
      } catch (error) {
        stages.add(
          VerificationStage(
            stage: verifyStageExplore,
            ok: false,
            message: _describeVerifyError(error, effectiveTimeout),
          ),
        );
      }
    }

    checkCancelled();
    final foundBook = book;
    if (foundBook == null) {
      stages.addAll(<VerificationStage>[
        _skippedStage(verifyStageBookInfo),
        _skippedStage(verifyStageToc),
        _skippedStage(verifyStageContent),
      ]);
      return CandidateVerification(
        verified: false,
        stages: List<VerificationStage>.unmodifiable(stages),
        checkedAt: DateTime.now(),
      );
    }

    // 3. 详情
    checkCancelled();
    BookInfo? info;
    try {
      final parsed = await run(
        () => candidateParser.bookInfo(source, foundBook.bookUrl),
      );
      info = parsed;
      stages.add(
        VerificationStage(
          stage: verifyStageBookInfo,
          ok: true,
          message: '详情解析成功：《${parsed.name}》',
        ),
      );
    } catch (error) {
      stages.add(
        VerificationStage(
          stage: verifyStageBookInfo,
          ok: false,
          message: _describeVerifyError(error, effectiveTimeout),
        ),
      );
    }

    checkCancelled();
    final foundInfo = info;
    if (foundInfo == null) {
      stages.addAll(<VerificationStage>[
        _skippedStage(verifyStageToc),
        _skippedStage(verifyStageContent),
      ]);
      return CandidateVerification(
        verified: false,
        stages: List<VerificationStage>.unmodifiable(stages),
        checkedAt: DateTime.now(),
      );
    }

    // 4. 目录
    checkCancelled();
    Chapter? chapter;
    try {
      final toc = await run(
        () => candidateParser.toc(source, foundInfo.tocUrl),
      );
      final chapters = toc.chapters;
      if (chapters.isEmpty) {
        stages.add(
          const VerificationStage(
            stage: verifyStageToc,
            ok: false,
            message: 'chapterList 为空',
          ),
        );
      } else {
        final validChapters = chapters
            .where((c) => c.url.trim().isNotEmpty)
            .toList();
        if (validChapters.isEmpty) {
          stages.add(
            const VerificationStage(
              stage: verifyStageToc,
              ok: false,
              message: '章节 url 为空',
            ),
          );
        } else {
          chapter = validChapters.firstWhere(
            (c) => !c.isVolume,
            orElse: () => validChapters.first,
          );
          stages.add(
            VerificationStage(
              stage: verifyStageToc,
              ok: true,
              message: '目录解析成功：共 ${chapters.length} 章，首章《${chapter.title}》',
            ),
          );
        }
      }
    } catch (error) {
      stages.add(
        VerificationStage(
          stage: verifyStageToc,
          ok: false,
          message: _describeVerifyError(error, effectiveTimeout),
        ),
      );
    }

    checkCancelled();
    final firstChapter = chapter;
    if (firstChapter == null) {
      stages.add(_skippedStage(verifyStageContent));
      return CandidateVerification(
        verified: false,
        stages: List<VerificationStage>.unmodifiable(stages),
        checkedAt: DateTime.now(),
      );
    }

    // 5. 首章正文
    checkCancelled();
    try {
      final content = await run(
        () => candidateParser.content(source, firstChapter.url),
      );
      final text = content.content.trim();
      if (text.isEmpty) {
        stages.add(
          const VerificationStage(
            stage: verifyStageContent,
            ok: false,
            message: '正文内容为空',
          ),
        );
      } else if (_looksLikeErrorText(text)) {
        stages.add(
          VerificationStage(
            stage: verifyStageContent,
            ok: false,
            message: '正文疑似错误文案: ${_preview(text, 80)}',
          ),
        );
      } else {
        stages.add(
          VerificationStage(
            stage: verifyStageContent,
            ok: true,
            message: '正文解析成功：${text.length} 字',
          ),
        );
      }
    } catch (error) {
      stages.add(
        VerificationStage(
          stage: verifyStageContent,
          ok: false,
          message: _describeVerifyError(error, effectiveTimeout),
        ),
      );
    }

    checkCancelled();
    final byStage = <String, VerificationStage>{
      for (final stage in stages) stage.stage: stage,
    };
    final verified =
        (byStage[verifyStageBookInfo]?.ok ?? false) &&
        (byStage[verifyStageToc]?.ok ?? false) &&
        (byStage[verifyStageContent]?.ok ?? false);
    return CandidateVerification(
      verified: verified,
      stages: List<VerificationStage>.unmodifiable(stages),
      checkedAt: DateTime.now(),
    );
  }

  // ---------------------------------------------------------------------------
  // 内部实现
  // ---------------------------------------------------------------------------

  Future<void> _execute({
    required String bookSourceUrl,
    required String key,
    required void Function(String message) log,
    required bool Function() isActive,
  }) async {
    final source = await repository.getByUrl(bookSourceUrl);
    if (!isActive()) return;
    if (source == null) {
      throw _DebugFailure('书源不存在: $bookSourceUrl');
    }
    log('书源: ${source.bookSourceName}（$bookSourceUrl）');
    final parsed = parseDebugKey(key);
    log('调试 key: $key（${_kindLabel(parsed.kind)}）');
    switch (parsed.kind) {
      case DebugKeyKind.search:
        await _debugSearch(source, parsed.value, log, isActive);
      case DebugKeyKind.explore:
        await _debugExplore(source, parsed, log, isActive);
      case DebugKeyKind.bookInfo:
        await _debugBookInfo(source, parsed.value, log, isActive);
      case DebugKeyKind.toc:
        await _debugToc(source, parsed.value, log, isActive);
      case DebugKeyKind.content:
        await _debugContent(source, parsed.value, log, isActive);
    }
  }

  Future<void> _debugSearch(
    BookSource source,
    String keyword,
    void Function(String message) log,
    bool Function() isActive,
  ) async {
    log('开始搜索: $keyword');
    final books = await parser.search(source, keyword);
    if (!isActive()) return;
    _logBooks(books, log);
  }

  Future<void> _debugExplore(
    BookSource source,
    ParsedDebugKey parsed,
    void Function(String message) log,
    bool Function() isActive,
  ) async {
    final category = ExploreCategory(
      title: parsed.value,
      url: parsed.exploreUrl!,
    );
    final name = category.title.isEmpty ? '(未命名)' : category.title;
    log('开始发现: $name -> ${category.url}');
    final books = await parser.exploreBooks(source, category, page: 1);
    if (!isActive()) return;
    _logBooks(books, log);
  }

  Future<void> _debugBookInfo(
    BookSource source,
    String url,
    void Function(String message) log,
    bool Function() isActive,
  ) async {
    log('开始解析详情页: $url');
    final info = await parser.bookInfo(source, url);
    if (!isActive()) return;
    log('书名: ${info.name}');
    log('作者: ${info.author}');
    if (info.kind.isNotEmpty) log('分类: ${info.kind}');
    if (info.lastChapter.isNotEmpty) log('最新章: ${info.lastChapter}');
    if (info.intro.isNotEmpty) log('简介: ${_preview(info.intro, 200)}');
    if (info.coverUrl.isNotEmpty) log('封面: ${info.coverUrl}');
    log('目录地址: ${info.tocUrl}');
    final toc = await parser.toc(source, info.tocUrl);
    if (!isActive()) return;
    _logToc(toc, log);
    final chapter = toc.chapters.firstWhere(
      (item) => !item.isVolume,
      orElse: () => toc.chapters.first,
    );
    await _debugContent(source, chapter.url, log, isActive);
  }

  Future<void> _debugToc(
    BookSource source,
    String url,
    void Function(String message) log,
    bool Function() isActive,
  ) async {
    log('开始解析目录: $url');
    final toc = await parser.toc(source, url);
    if (!isActive()) return;
    _logToc(toc, log);
  }

  Future<void> _debugContent(
    BookSource source,
    String url,
    void Function(String message) log,
    bool Function() isActive,
  ) async {
    log('开始解析正文: $url');
    final result = await parser.content(source, url);
    if (!isActive()) return;
    log('章节标题: ${result.title}');
    log('正文页数: ${result.pages.length}');
    log('正文字数: ${result.content.length}');
    log('正文预览: ${_preview(result.content, 200)}');
  }

  void _logBooks(List<SearchBook> books, void Function(String message) log) {
    log('结果数量: ${books.length}');
    for (var i = 0; i < books.length; i++) {
      final book = books[i];
      log('[${i + 1}] ${book.name} / ${book.author} / ${book.bookUrl}');
    }
  }

  void _logToc(TocResult toc, void Function(String message) log) {
    log('目录页数: ${toc.pages.length}');
    log('章节数量: ${toc.chapters.length}');
    if (toc.chapters.isEmpty) return;
    final first = toc.chapters.first;
    log('第一章: ${first.title} -> ${first.url}');
    if (toc.chapters.length > 1) {
      final last = toc.chapters.last;
      log('最后一章: ${last.title} -> ${last.url}');
    }
  }

  static String _kindLabel(DebugKeyKind kind) => switch (kind) {
    DebugKeyKind.search => '搜索',
    DebugKeyKind.explore => '发现',
    DebugKeyKind.bookInfo => '详情',
    DebugKeyKind.toc => '目录',
    DebugKeyKind.content => '正文',
  };

  static String _preview(String text, int maxChars) {
    final compact = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (compact.length <= maxChars) return compact;
    return '${compact.substring(0, maxChars)}…';
  }

  static String _formatError(Object error) {
    if (error is _DebugFailure) return error.message;
    if (error is FormatException) return '调试失败: ${error.message}';
    if (error is ParserException) {
      final diagnostic = error.diagnostic;
      final reasonCode = diagnostic?.reasonCode;
      final details = <String>[
        '阶段: ${error.phase}',
        if (error.field != null) '字段: ${error.field}',
        if (error.rule != null) '规则: ${error.rule}',
        if (error.url != null) 'URL: ${error.url}',
        if (error.statusCode != null) '状态码: ${error.statusCode}',
        if (diagnostic != null) '诊断码: ${diagnostic.code}',
        if (reasonCode != null && reasonCode.isNotEmpty) '原因: $reasonCode',
      ];
      return '调试失败: ${error.message}（${details.join('，')}）';
    }
    return '调试失败: $error';
  }
}

class _DebugFailure implements Exception {
  _DebugFailure(this.message);

  final String message;

  @override
  String toString() => message;
}

bool _hasExploreRule(BookSource source) {
  final exploreUrl = source.exploreUrl?.trim() ?? '';
  if (exploreUrl.isEmpty) return false;
  final bookList = source.ruleExplore.bookList?.trim() ?? '';
  return bookList.isNotEmpty;
}

VerificationStage _skippedStage(String stage) =>
    VerificationStage(stage: stage, ok: false, message: '前置阶段未通过，已跳过');

/// 校验错误文案：短文本命中常见错误提示时视为无效正文。
final RegExp _errorTextPattern = RegExp(
  r'(404|403|500|502|503|not\s*found|页面不存在|章节不存在|内容不存在|加载失败|请求失败|访问受限|无权访问|error)',
  caseSensitive: false,
);

bool _looksLikeErrorText(String text) {
  if (text.length > 120) return false;
  return _errorTextPattern.hasMatch(text);
}

String _sanitizeVerifyMessage(String message) {
  return HttpLogSanitizer.redactBody(message);
}

String _describeVerifyError(Object error, Duration timeout) {
  if (error is TimeoutException) {
    return '阶段超时（${timeout.inMilliseconds}ms）';
  }
  if (error is ParserException) {
    final diagnostic = error.diagnostic;
    final reasonCode = diagnostic?.reasonCode;
    final details = <String>[
      '阶段: ${error.phase}',
      if (error.field != null) '字段: ${error.field}',
      if (error.url != null) 'URL: ${error.url}',
      if (error.statusCode != null) '状态码: ${error.statusCode}',
      if (diagnostic != null) '诊断码: ${diagnostic.code}',
      if (reasonCode != null && reasonCode.isNotEmpty) '原因: $reasonCode',
    ];
    return _sanitizeVerifyMessage('${error.message}（${details.join('，')}）');
  }
  if (error is FormatException) {
    return _sanitizeVerifyMessage('格式错误: ${error.message}');
  }
  return _sanitizeVerifyMessage('$error');
}
