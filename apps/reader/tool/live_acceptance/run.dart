// 真实联网验收 harness：书源 JSON 不入库，运行时由 --source 或
// LEGADO_ACCEPTANCE_SOURCE 提供；本文件只做编排、重试与断言汇总。
//
// 流程：explore 分类 → 选漫画分类 → exploreBooks → search → bookInfo → toc → content
// 输出：JSON 摘要（--out 写文件，否则打到 stdout）；过程日志打到 stderr。
//
// 用法见同目录 README.md。示例：
//   LEGADO_ACCEPTANCE_SOURCE=/path/to/source.json \
//     dart run tool/live_acceptance/run.dart --out /tmp/live_acceptance.json
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:legado_cross/core/engine/js_disk_cache.dart';
import 'package:legado_cross/core/engine/js_source_variable_store.dart';
import 'package:legado_cross/core/contracts/source_http_client.dart';
import 'package:legado_cross/core/engine/dart_io_source_http_client.dart';
import 'package:legado_cross/core/engine/in_memory_cookie_store.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/parser/parse_models.dart';
import 'package:legado_cross/core/parser/parser_exception.dart';
import 'package:legado_cross/core/services/app_services.dart';

import 'replay.dart';

/// 断言阈值（与 README.md 保持一致）。
const int kMinCategories = 55;
const int kMinExploreBooks = 1;
const int kMinSearchResults = 30;
const int kMinTocChapters = 100;

const String kDefaultKeyword = '绿帽';
const String kEnvSource = 'LEGADO_ACCEPTANCE_SOURCE';

/// 网络类错误判定：命中则可重试。
bool isNetworkError(Object e) {
  if (e is SocketException ||
      e is HandshakeException ||
      e is TlsException ||
      e is HttpException ||
      e is OSError ||
      e is TimeoutException) {
    return true;
  }
  final text = e.toString();
  const hints = <String>[
    'Connection reset',
    'Connection closed',
    'Connection refused',
    'Connection terminated',
    'Handshake',
    'SocketException',
    'HttpException',
    'TlsException',
    'Failed host lookup',
    'timed out',
    'TimeoutException',
    'OS Error',
    'ECONNRESET',
  ];
  for (final h in hints) {
    if (text.contains(h)) return true;
  }
  // 回放未命中 fixture 是确定性的快照缺失，重试不会自愈（必须先于
  // kind == http 判断，因为 _fetch 会把任意传输异常包成 http 错误）。
  if (e is ParserException && e.cause is ReplayMissException) return false;
  if (e is ParserException && e.kind == ParserErrorKind.http) return true;
  // exploreUrl 动态脚本内部 try/catch 吞掉宿主异常后返回 "[object Object]"，
  // 对外表现为 exploreUrl 不是合法 JSON；同样按可重试处理。
  if (e is ParserException && e.message.contains('[object Object]')) return true;
  return false;
}

/// 错误摘要：单行、可读、便于放进 JSON。
String describeError(Object e) {
  if (e is ParserException) {
    final buf = StringBuffer('ParserException(kind=${e.kind.name}');
    if (e.phase.isNotEmpty) buf.write(' phase=${e.phase}');
    final field = e.field;
    if (field != null && field.isNotEmpty) buf.write(' field=$field');
    final url = e.url;
    if (url != null && url.isNotEmpty) buf.write(' url=$url');
    if (e.statusCode != null) buf.write(' status=${e.statusCode}');
    buf.write('): ${e.message}');
    return buf.toString();
  }
  final text = e.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
  if (text.length <= 300) return '${e.runtimeType}: $text';
  return '${e.runtimeType}: ${text.substring(0, 300)}…';
}

/// 单步尝试结果。
class StepOutcome<T> {
  StepOutcome({
    required this.value,
    required this.attempts,
    required this.durationMs,
    required this.error,
  });

  final T? value;
  final int attempts;
  final int durationMs;
  final Object? error;

  bool get succeeded => value != null;
}

/// 执行一步：计时 + 网络重试（指数退避封顶 2s）+ 单次超时。
Future<StepOutcome<T>> attemptStep<T>(
  String label,
  Future<T> Function() action, {
  required int maxAttempts,
  required Duration perAttemptTimeout,
}) async {
  final sw = Stopwatch()..start();
  Object? lastError;
  var attempts = 0;
  for (var i = 1; i <= maxAttempts; i++) {
    attempts = i;
    try {
      final result = await action().timeout(perAttemptTimeout);
      sw.stop();
      stderr.writeln(
        '[step] $label 第 $i/$maxAttempts 次尝试成功（${sw.elapsedMilliseconds}ms）',
      );
      return StepOutcome<T>(
        value: result,
        attempts: attempts,
        durationMs: sw.elapsedMilliseconds,
        error: null,
      );
    } catch (e) {
      lastError = e;
      stderr.writeln(
        '[step] $label 第 $i/$maxAttempts 次尝试失败（${sw.elapsedMilliseconds}ms）：'
        '${describeError(e)}',
      );
      if (i < maxAttempts && isNetworkError(e)) {
        final backoffMs = (400 * i).clamp(400, 2000);
        stderr.writeln('[step] $label 判定为网络错误，${backoffMs}ms 后重试');
        await Future<void>.delayed(Duration(milliseconds: backoffMs));
        continue;
      }
      if (!isNetworkError(e)) {
        stderr.writeln('[step] $label 非网络错误，停止重试');
      }
      break;
    }
  }
  sw.stop();
  return StepOutcome<T>(
    value: null,
    attempts: attempts,
    durationMs: sw.elapsedMilliseconds,
    error: lastError,
  );
}

/// 一步的验收记录。
class StepRecord {
  StepRecord(this.step);

  final String step;
  bool ok = false;
  int attempts = 0;
  int durationMs = 0;
  String detail = '';
  Map<String, Object?> values = <String, Object?>{};
  String? error;

  Map<String, Object?> toJson() => <String, Object?>{
    'step': step,
    'ok': ok,
    'attempts': attempts,
    'durationMs': durationMs,
    'detail': detail,
    if (error != null) 'error': error,
    if (values.isNotEmpty) 'values': values,
  };
}

/// 解析到的命令行参数。
class CliArgs {
  CliArgs({
    required this.sourcePath,
    required this.keyword,
    required this.outPath,
    required this.dataDir,
    required this.maxAttempts,
    required this.timeoutMs,
    required this.help,
    this.recordPath,
    this.replayPath,
  });

  final String? sourcePath;
  final String keyword;
  final String? outPath;
  final String dataDir;
  final int maxAttempts;
  final int timeoutMs;
  final bool help;

  /// 录制模式：跑真实联网并把每个 URL 的响应写入该 fixture 文件。
  final String? recordPath;

  /// 回放模式：用该 fixture 离线跑同一套断言，不发起任何网络请求。
  final String? replayPath;
}

const String kUsage = '''
真实联网验收 harness（书源 JSON 不入库）

用法：
  dart run tool/live_acceptance/run.dart [选项]

选项：
  --source <path>       书源 JSON 文件路径（默认取环境变量 $kEnvSource）
  --keyword <word>      搜索关键词（默认 $kDefaultKeyword）
  --out <path>          JSON 摘要输出文件；省略则打印到 stdout
  --data-dir <dir>      JS 缓存与变量目录（默认系统临时目录下 legado_acceptance_data）
  --max-attempts <n>    每步总尝试次数（默认 10）
  --timeout-ms <n>      单次尝试超时毫秒（默认 90000）
  --record <fixture>    录制：跑真实联网并把每个 URL 的响应写入 fixture（已脱敏）
  --replay <fixture>    回放：用 fixture 离线跑同一套断言（不联网）
  --help                打印本帮助

退出码：0 = 全部断言通过；1 = 存在失败断言或参数/输入错误。
''';

CliArgs parseArgs(List<String> argv) {
  String? source;
  var keyword = kDefaultKeyword;
  String? out;
  var dataDir =
      '${Directory.systemTemp.path}${Platform.pathSeparator}legado_acceptance_data';
  var maxAttempts = 10;
  var timeoutMs = 90000;
  var help = false;
  String? record;
  String? replay;

  String nextValue(int i, String name) {
    if (i + 1 >= argv.length) {
      throw FormatException('选项 $name 缺少取值');
    }
    return argv[i + 1];
  }

  for (var i = 0; i < argv.length; i++) {
    final raw = argv[i];
    String name = raw;
    String? inlineValue;
    if (raw.startsWith('--') && raw.contains('=')) {
      final idx = raw.indexOf('=');
      name = raw.substring(0, idx);
      inlineValue = raw.substring(idx + 1);
    }
    String value(String opt) {
      if (inlineValue != null) return inlineValue;
      final v = nextValue(i, opt);
      i++;
      return v;
    }

    switch (name) {
      case '--source':
        source = value(name);
        break;
      case '--keyword':
        keyword = value(name);
        break;
      case '--out':
        out = value(name);
        break;
      case '--data-dir':
        dataDir = value(name);
        break;
      case '--max-attempts':
        maxAttempts = int.parse(value(name));
        break;
      case '--timeout-ms':
        timeoutMs = int.parse(value(name));
        break;
      case '--record':
        record = value(name);
        break;
      case '--replay':
        replay = value(name);
        break;
      case '--help':
      case '-h':
        help = true;
        break;
      default:
        throw FormatException('未知参数: $raw（用 --help 查看用法）');
    }
  }
  if (record != null && replay != null) {
    throw const FormatException('--record 与 --replay 互斥，不能同时指定');
  }
  return CliArgs(
    sourcePath: source,
    keyword: keyword,
    outPath: out,
    dataDir: dataDir,
    maxAttempts: maxAttempts,
    timeoutMs: timeoutMs,
    help: help,
    recordPath: record,
    replayPath: replay,
  );
}

String summarize(String text, [int max = 80]) {
  final compact = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (compact.length <= max) return compact;
  return '${compact.substring(0, max)}…';
}

/// 选漫画分类：优先标题含「秘密教学」，其次首个 /so/comic/ 链接，最后首个可用链接。
ExploreCategory? selectComicCategory(List<ExploreCategory> categories) {
  final links = categories
      .where((c) => !c.isGroupHeader && !c.isButton && c.url.trim().isNotEmpty)
      .toList();
  final secret = links.where((c) => c.title.contains('秘密教学')).toList();
  if (secret.isNotEmpty) return secret.first;
  final comic = links.where((c) => c.url.contains('/so/comic/')).toList();
  if (comic.isNotEmpty) return comic.first;
  return links.isEmpty ? null : links.first;
}

/// 选详情对象：优先 /comic_ls/10261，其次含 /comic，再次任意。
SearchBook? selectBook(Iterable<SearchBook> books) {
  final list = books.where((b) => b.bookUrl.trim().isNotEmpty).toList();
  if (list.isEmpty) return null;
  final preferred = list.where((b) => b.bookUrl.contains('/comic_ls/10261'));
  if (preferred.isNotEmpty) return preferred.first;
  final comics = list.where((b) => b.bookUrl.contains('/comic'));
  if (comics.isNotEmpty) return comics.first;
  return list.first;
}

/// CLI 入口：解析参数 → 跑验收 → 输出 JSON 摘要并按结果设置退出码。
Future<void> main(List<String> argv) async {
  CliArgs args;
  try {
    args = parseArgs(argv);
  } catch (e) {
    stderr.writeln('参数错误: $e');
    stderr.writeln(kUsage);
    exitCode = 1;
    return;
  }
  if (args.help) {
    stdout.writeln(kUsage);
    return;
  }

  final summary = await runAcceptance(args);
  await emitSummary(summary, args.outPath);
  exitCode = summary['ok'] == true ? 0 : 1;
}

/// 跑一次完整验收并返回 JSON 摘要（不写文件、不设退出码，便于测试直接调用）。
///
/// [httpClient] 为可选的传输注入：缺省按模式装配（回放用
/// [ReplaySourceHttpClient]，录制用包装真实客户端的
/// [RecordingSourceHttpClient]，普通模式用真实联网客户端）。注入的客户端
/// 由本函数通过 `services.close()` 关闭。
Future<Map<String, Object?>> runAcceptance(
  CliArgs args, {
  SourceHttpClient? httpClient,
}) async {
  final startedAt = DateTime.now();
  final steps = <StepRecord>[];
  final failures = <String>[];
  final values = <String, Object?>{};

  final sourcePath =
      (args.sourcePath ?? Platform.environment[kEnvSource] ?? '').trim();
  if (sourcePath.isEmpty) {
    final msg =
        '缺少书源路径：请用 --source <path> 或环境变量 $kEnvSource 提供书源 JSON';
    stderr.writeln(msg);
    failures.add(msg);
    final summary = <String, Object?>{
      'ok': false,
      'startedAt': startedAt.toIso8601String(),
      'finishedAt': DateTime.now().toIso8601String(),
      'durationMs': DateTime.now().difference(startedAt).inMilliseconds,
      'keyword': args.keyword,
      'sourcePath': sourcePath,
      'thresholds': <String, Object?>{
        'categories': '>= $kMinCategories',
        'exploreBooks': '>= $kMinExploreBooks',
        'search': '>= $kMinSearchResults',
        'toc': '>= $kMinTocChapters',
        'content.imageBlocks': '> 0',
        'bookInfo.nameAndCoverUrl': '非空',
      },
      'values': values,
      'steps': steps.map((s) => s.toJson()).toList(),
      'failures': failures,
    };
    return summary;
  }

  // 1) 读取书源 JSON（不入库，仅运行时读取）。
  final BookSource source;
  try {
    final raw = await File(sourcePath).readAsString();
    final decoded = jsonDecode(raw);
    if (decoded is! Map) {
      throw const FormatException('书源 JSON 顶层不是对象');
    }
    source = BookSource.fromJson(Map<String, dynamic>.from(decoded));
  } catch (e) {
    final msg = '读取书源失败（$sourcePath）：$e';
    stderr.writeln(msg);
    failures.add(msg);
    final summary = <String, Object?>{
      'ok': false,
      'startedAt': startedAt.toIso8601String(),
      'finishedAt': DateTime.now().toIso8601String(),
      'durationMs': DateTime.now().difference(startedAt).inMilliseconds,
      'keyword': args.keyword,
      'sourcePath': sourcePath,
      'values': values,
      'steps': steps.map((s) => s.toJson()).toList(),
      'failures': failures,
    };
    return summary;
  }
  values['sourceName'] = source.bookSourceName;
  values['sourceUrl'] = source.bookSourceUrl;
  values['sourceType'] = source.bookSourceType;
  stderr.writeln(
    '书源: name=${source.bookSourceName} url=${source.bookSourceUrl} '
    'type=${source.bookSourceType}',
  );

  // 1.5) 传输装配：回放读 fixture 离线跑；录制包一层记录器；否则真实联网。
  final replayPath = (args.replayPath ?? '').trim();
  final recordPath = (args.recordPath ?? '').trim();
  final bool isReplay = replayPath.isNotEmpty;
  values['mode'] = isReplay
      ? 'replay'
      : recordPath.isNotEmpty
      ? 'record'
      : 'live';
  ReplaySourceHttpClient? replayClient;
  RecordingSourceHttpClient? recorder;
  SourceHttpClient? injected;
  if (httpClient != null) {
    injected = httpClient;
  } else if (isReplay) {
    try {
      replayClient = await ReplaySourceHttpClient.fromFile(replayPath);
      injected = replayClient;
      values['replayFixture'] = replayPath;
      values['replayEntryCount'] = replayClient.entryCount;
      stderr.writeln(
        '回放模式: fixture=$replayPath 条目数=${replayClient.entryCount}（不联网）',
      );
    } catch (e) {
      final msg = '读取回放 fixture 失败（$replayPath）：$e';
      stderr.writeln(msg);
      failures.add(msg);
      final summary = <String, Object?>{
        'ok': false,
        'startedAt': startedAt.toIso8601String(),
        'finishedAt': DateTime.now().toIso8601String(),
        'durationMs': DateTime.now().difference(startedAt).inMilliseconds,
        'keyword': args.keyword,
        'sourcePath': sourcePath,
        'values': values,
        'steps': steps.map((s) => s.toJson()).toList(),
        'failures': failures,
      };
      return summary;
    }
  } else if (recordPath.isNotEmpty) {
    recorder = RecordingSourceHttpClient(
      DartIoSourceHttpClient(cookieStore: InMemoryCookieStore()),
    );
    injected = recorder;
    values['recordFixture'] = recordPath;
    stderr.writeln('录制模式: fixture=$recordPath（真实联网，响应落盘前脱敏）');
  }

  // 2) 装配默认服务（JS 缓存与变量落在临时目录，不写仓库）。
  final dataDir = Directory(args.dataDir);
  await dataDir.create(recursive: true);
  final cacheDir = Directory('${args.dataDir}${Platform.pathSeparator}js_cache');
  await cacheDir.create(recursive: true);
  final variablesFile =
      File('${args.dataDir}${Platform.pathSeparator}variables.json');
  final services = createDefaultAppServices(
    innerHttpClient: injected,
    diskCache: JsDiskCache(directory: cacheDir),
    variableStore: JsSourceVariableStore(
      save: (entries) async {
        await variablesFile.writeAsString(jsonEncode(entries));
      },
    ),
  );
  final parser = services.parser;
  final perAttemptTimeout = Duration(milliseconds: args.timeoutMs);

  // 3) explore：解析分类。
  final exploreStep = StepRecord('explore');
  steps.add(exploreStep);
  final exploreOutcome = await attemptStep<List<ExploreCategory>>(
    'explore.parseExploreUrlAsync',
    () => parser.parseExploreUrlAsync(source),
    maxAttempts: args.maxAttempts,
    perAttemptTimeout: perAttemptTimeout,
  );
  exploreStep.attempts = exploreOutcome.attempts;
  exploreStep.durationMs = exploreOutcome.durationMs;
  List<ExploreCategory> categories = const <ExploreCategory>[];
  if (exploreOutcome.succeeded) {
    categories = exploreOutcome.value!;
    final links = categories
        .where((c) => !c.isGroupHeader && !c.isButton && c.url.trim().isNotEmpty)
        .length;
    values['exploreCategories'] = categories.length;
    values['exploreLinkCategories'] = links;
    exploreStep.values = <String, Object?>{
      'categories': categories.length,
      'linkCategories': links,
    };
    exploreStep.ok = categories.length >= kMinCategories;
    exploreStep.detail =
        '分类总数 ${categories.length}（阈值 ≥$kMinCategories），链接分类 $links';
    if (!exploreStep.ok) {
      failures.add(
        'explore 分类数 ${categories.length} < $kMinCategories',
      );
    }
  } else {
    exploreStep.error = describeError(exploreOutcome.error!);
    exploreStep.detail = 'explore 失败：${exploreStep.error}';
    failures.add('explore 失败：${exploreStep.error}');
  }
  final selectedCategory = categories.isEmpty
      ? null
      : selectComicCategory(categories);
  if (selectedCategory != null) {
    values['selectedCategoryTitle'] = selectedCategory.title;
    values['selectedCategoryUrl'] = selectedCategory.url;
    stderr.writeln(
      '选定分类: title="${selectedCategory.title}" url="${selectedCategory.url}"',
    );
  }

  // 4) exploreBooks：拉取该分类第 1 页书单。
  final exploreBooksStep = StepRecord('exploreBooks');
  steps.add(exploreBooksStep);
  List<SearchBook> exploreBooksList = const <SearchBook>[];
  if (selectedCategory == null) {
    exploreBooksStep.detail = '跳过：explore 未取得可用分类';
    failures.add('exploreBooks 跳过：无可用分类');
  } else {
    final outcome = await attemptStep<List<SearchBook>>(
      'exploreBooks(page=1)',
      () => parser.exploreBooks(source, selectedCategory, page: 1),
      maxAttempts: args.maxAttempts,
      perAttemptTimeout: perAttemptTimeout,
    );
    exploreBooksStep.attempts = outcome.attempts;
    exploreBooksStep.durationMs = outcome.durationMs;
    if (outcome.succeeded) {
      exploreBooksList = outcome.value!;
      values['exploreBooks'] = exploreBooksList.length;
      exploreBooksStep.values = <String, Object?>{
        'books': exploreBooksList.length,
      };
      exploreBooksStep.ok = exploreBooksList.length >= kMinExploreBooks;
      exploreBooksStep.detail =
          '书单条数 ${exploreBooksList.length}（阈值 ≥$kMinExploreBooks）';
      if (exploreBooksList.isNotEmpty) {
        exploreBooksStep.values['firstBookName'] = exploreBooksList.first.name;
        exploreBooksStep.values['firstBookUrl'] = exploreBooksList.first.bookUrl;
      }
      if (!exploreBooksStep.ok) {
        failures.add('exploreBooks 书单数 ${exploreBooksList.length} < $kMinExploreBooks');
      }
    } else {
      exploreBooksStep.error = describeError(outcome.error!);
      exploreBooksStep.detail = 'exploreBooks 失败：${exploreBooksStep.error}';
      failures.add('exploreBooks 失败：${exploreBooksStep.error}');
    }
  }

  // 5) search：关键词搜索。
  final searchStep = StepRecord('search');
  steps.add(searchStep);
  List<SearchBook> searchResults = const <SearchBook>[];
  final searchOutcome = await attemptStep<List<SearchBook>>(
    'search("${args.keyword}")',
    () => parser.search(source, args.keyword, page: 1),
    maxAttempts: args.maxAttempts,
    perAttemptTimeout: perAttemptTimeout,
  );
  searchStep.attempts = searchOutcome.attempts;
  searchStep.durationMs = searchOutcome.durationMs;
  if (searchOutcome.succeeded) {
    searchResults = searchOutcome.value!;
    values['searchResults'] = searchResults.length;
    searchStep.values = <String, Object?>{
      'keyword': args.keyword,
      'results': searchResults.length,
    };
    searchStep.ok = searchResults.length >= kMinSearchResults;
    searchStep.detail =
        '搜索「${args.keyword}」结果 ${searchResults.length} 条（阈值 ≥$kMinSearchResults）';
    if (searchResults.isNotEmpty) {
      searchStep.values['firstBookName'] = searchResults.first.name;
      searchStep.values['firstBookUrl'] = searchResults.first.bookUrl;
    }
    if (!searchStep.ok) {
      failures.add('search 结果 ${searchResults.length} < $kMinSearchResults');
    }
  } else {
    searchStep.error = describeError(searchOutcome.error!);
    searchStep.detail = 'search 失败：${searchStep.error}';
    failures.add('search 失败：${searchStep.error}');
  }

  // 6) bookInfo：详情（优先用搜索结果的漫画书，否则用分类书单）。
  final bookInfoStep = StepRecord('bookInfo');
  steps.add(bookInfoStep);
  final pickedBook = selectBook(searchResults) ?? selectBook(exploreBooksList);
  BookInfo? bookInfo;
  if (pickedBook == null) {
    bookInfoStep.detail = '跳过：search / exploreBooks 均无可用书籍';
    failures.add('bookInfo 跳过：无可用书籍');
  } else {
    values['bookName'] = pickedBook.name;
    values['bookUrl'] = pickedBook.bookUrl;
    stderr.writeln(
      '选定详情对象: name="${pickedBook.name}" bookUrl="${pickedBook.bookUrl}"',
    );
    final bookSnapshot = <String, dynamic>{
      'name': pickedBook.name,
      'bookUrl': pickedBook.bookUrl,
      'tocUrl': '',
      'coverUrl': pickedBook.coverUrl,
      'getVariable': ([dynamic unused]) => null,
    };
    final outcome = await attemptStep<BookInfo>(
      'bookInfo(${summarize(pickedBook.bookUrl, 60)})',
      () => parser.bookInfo(
        source,
        pickedBook.bookUrl,
        fallbackName: pickedBook.name,
        book: bookSnapshot,
      ),
      maxAttempts: args.maxAttempts,
      perAttemptTimeout: perAttemptTimeout,
    );
    bookInfoStep.attempts = outcome.attempts;
    bookInfoStep.durationMs = outcome.durationMs;
    if (outcome.succeeded) {
      bookInfo = outcome.value!;
      final nameOk = bookInfo.name.trim().isNotEmpty;
      final coverOk = bookInfo.coverUrl.trim().isNotEmpty;
      values['bookInfoName'] = bookInfo.name;
      values['bookInfoCoverUrl'] = bookInfo.coverUrl;
      values['bookInfoTocUrl'] = bookInfo.tocUrl;
      bookInfoStep.values = <String, Object?>{
        'name': bookInfo.name,
        'coverUrl': bookInfo.coverUrl,
        'tocUrl': bookInfo.tocUrl,
        'author': bookInfo.author,
      };
      bookInfoStep.ok = nameOk && coverOk;
      bookInfoStep.detail =
          'name="${bookInfo.name}" coverUrl=${coverOk ? '非空' : '空'}'
          '${coverOk ? '' : '（要求非空）'}';
      if (!nameOk) failures.add('bookInfo.name 为空');
      if (!coverOk) failures.add('bookInfo.coverUrl 为空');
    } else {
      bookInfoStep.error = describeError(outcome.error!);
      bookInfoStep.detail = 'bookInfo 失败：${bookInfoStep.error}';
      failures.add('bookInfo 失败：${bookInfoStep.error}');
    }
  }

  // 7) toc：目录。
  final tocStep = StepRecord('toc');
  steps.add(tocStep);
  final tocUrl = (bookInfo != null && bookInfo.tocUrl.trim().isNotEmpty)
      ? bookInfo.tocUrl
      : (pickedBook?.bookUrl ?? '');
  TocResult? tocResult;
  if (tocUrl.trim().isEmpty) {
    tocStep.detail = '跳过：无可用 tocUrl';
    failures.add('toc 跳过：无可用 tocUrl');
  } else {
    final outcome = await attemptStep<TocResult>(
      'toc(${summarize(tocUrl, 60)})',
      () => parser.toc(source, tocUrl),
      maxAttempts: args.maxAttempts,
      perAttemptTimeout: perAttemptTimeout,
    );
    tocStep.attempts = outcome.attempts;
    tocStep.durationMs = outcome.durationMs;
    if (outcome.succeeded) {
      tocResult = outcome.value!;
      final count = tocResult.chapters.length;
      values['tocChapters'] = count;
      values['tocPages'] = tocResult.pages.length;
      values['tocIsComplete'] = tocResult.isComplete;
      tocStep.values = <String, Object?>{
        'chapters': count,
        'pages': tocResult.pages.length,
        'isComplete': tocResult.isComplete,
      };
      tocStep.ok = count >= kMinTocChapters;
      tocStep.detail = '章节数 $count（阈值 ≥$kMinTocChapters），页数 ${tocResult.pages.length}';
      if (count > 0) {
        tocStep.values['firstChapterTitle'] = tocResult.chapters.first.title;
      }
      if (!tocStep.ok) {
        failures.add('toc 章节数 $count < $kMinTocChapters');
      }
    } else {
      tocStep.error = describeError(outcome.error!);
      tocStep.detail = 'toc 失败：${tocStep.error}';
      failures.add('toc 失败：${tocStep.error}');
    }
  }

  // 8) content：正文（最多尝试前 3 章，取首个产生图片块的结果）。
  final contentStep = StepRecord('content');
  steps.add(contentStep);
  final chapters = tocResult?.chapters ?? const <Chapter>[];
  if (chapters.isEmpty) {
    contentStep.detail = '跳过：无章节可读';
    failures.add('content 跳过：无章节可读');
  } else {
    final maxChapters = chapters.length < 3 ? chapters.length : 3;
    var totalAttempts = 0;
    var totalDurationMs = 0;
    ContentResult? bestResult;
    String? lastErrorText;
    for (var i = 0; i < maxChapters; i++) {
      final chapter = chapters[i];
      final outcome = await attemptStep<ContentResult>(
        'content(chapter#$i "${summarize(chapter.title, 30)}")',
        () => parser.content(source, chapter.url),
        maxAttempts: args.maxAttempts,
        perAttemptTimeout: perAttemptTimeout,
      );
      totalAttempts += outcome.attempts;
      totalDurationMs += outcome.durationMs;
      if (outcome.succeeded) {
        final result = outcome.value!;
        final imageBlocks = result.blocks.where((b) => b.isImage).length;
        bestResult = result;
        values['contentChapterUrl'] = chapter.url;
        values['contentChapterTitle'] = result.title;
        values['contentImageBlocks'] = imageBlocks;
        values['contentBlocks'] = result.blocks.length;
        values['contentLength'] = result.content.length;
        values['contentPages'] = result.pages.length;
        contentStep.values = <String, Object?>{
          'chapterIndex': i,
          'chapterUrl': chapter.url,
          'title': result.title,
          'blocks': result.blocks.length,
          'imageBlocks': imageBlocks,
          'contentLength': result.content.length,
          'pages': result.pages.length,
          'resources': result.resources.length,
        };
        if (imageBlocks > 0) break;
        stderr.writeln('[step] content 第 $i 章无图片块，尝试下一章');
      } else {
        lastErrorText = describeError(outcome.error!);
        contentStep.values['chapterIndex'] = i;
        contentStep.values['chapterUrl'] = chapter.url;
      }
    }
    contentStep.attempts = totalAttempts;
    contentStep.durationMs = totalDurationMs;
    if (bestResult != null) {
      final imageBlocks = bestResult.blocks.where((b) => b.isImage).length;
      contentStep.ok = imageBlocks > 0;
      contentStep.detail =
          '图片块 $imageBlocks（阈值 > 0），总块数 ${bestResult.blocks.length}，'
          '正文长度 ${bestResult.content.length}';
      if (!contentStep.ok) {
        failures.add('content 图片块 $imageBlocks 未 > 0');
      }
    } else {
      contentStep.error = lastErrorText;
      contentStep.detail = 'content 失败：${lastErrorText ?? '未知错误'}';
      failures.add('content 失败：${lastErrorText ?? '未知错误'}');
    }
  }

  // 9) 收尾：HTTP 日志条数与资源释放。
  try {
    final logs = services.httpLogStore.list(limit: 200);
    values['httpLogCount'] = logs.length;
  } catch (e) {
    stderr.writeln('HTTP 日志读取失败: $e');
  }
  try {
    services.close();
  } catch (e) {
    stderr.writeln('services.close 异常: $e');
  }

  // 9.1) 录制落盘：把本次每个 URL 的（脱敏）响应写入 fixture，供回放复用。
  if (recorder != null && recordPath.isNotEmpty) {
    try {
      await recorder.writeFixture(recordPath, recordedAt: startedAt);
      values['recordedEntries'] = recorder.entries.length;
      stderr.writeln(
        '回放 fixture 已写入: $recordPath（${recorder.entries.length} 条，已脱敏）',
      );
    } catch (e) {
      final msg = '写入回放 fixture 失败（$recordPath）：$e';
      stderr.writeln(msg);
      failures.add(msg);
    }
  }
  // 9.2) 回放诊断：未命中的 URL 单独列出，便于补齐 fixture。
  if (replayClient != null) {
    values['replayRequests'] = replayClient.requestedUrls.length;
    if (replayClient.missedUrls.isNotEmpty) {
      values['replayMissedUrls'] = replayClient.missedUrls;
    }
  }

  final finishedAt = DateTime.now();
  final ok = failures.isEmpty && steps.every((s) => s.ok);
  final summary = <String, Object?>{
    'ok': ok,
    'startedAt': startedAt.toIso8601String(),
    'finishedAt': finishedAt.toIso8601String(),
    'durationMs': finishedAt.difference(startedAt).inMilliseconds,
    'keyword': args.keyword,
    'sourcePath': sourcePath,
    'thresholds': <String, Object?>{
      'categories': '>= $kMinCategories',
      'exploreBooks': '>= $kMinExploreBooks',
      'search': '>= $kMinSearchResults',
      'toc': '>= $kMinTocChapters',
      'content.imageBlocks': '> 0',
      'bookInfo.nameAndCoverUrl': '非空',
    },
    'values': values,
    'steps': steps.map((s) => s.toJson()).toList(),
    'failures': failures,
  };
  return summary;
}

/// 输出 JSON 摘要：有 --out 写文件，否则打印到 stdout。
Future<void> emitSummary(
  Map<String, Object?> summary,
  String? outPath,
) async {
  final text = const JsonEncoder.withIndent('  ').convert(summary);
  if (outPath != null && outPath.trim().isNotEmpty) {
    final file = File(outPath);
    await file.parent.create(recursive: true);
    await file.writeAsString('$text\n');
    stderr.writeln('JSON 摘要已写入: $outPath');
  } else {
    stdout.writeln(text);
  }
}
