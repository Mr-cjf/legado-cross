import 'dart:async';
import 'dart:convert';

import 'package:legado_cross/core/services/source_diagnostic_context.dart';
import 'package:legado_cross/core/services/source_diagnostic_models.dart';
import 'package:legado_cross/core/services/source_operation_log.dart';

import '../contracts/rule_engine.dart';
import '../contracts/source_http_client.dart';
import '../contracts/source_web_view.dart';
import '../engine/source_rate_limiter.dart';
import '../engine/js_execution_context.dart';
import '../engine/js_evaluator.dart';
import '../engine/js_library_scope.dart';
import '../engine/js_reading_context.dart';
import '../engine/js_source_response.dart';
import '../engine/regex_rule.dart';
import '../models/book_source.dart';
import '../models/rules.dart';
import 'browser_await_target.dart';
import 'challenge_detector.dart';
import 'body_text_normalizer.dart';
import 'content_block_extractor.dart';
import 'content_blocks.dart';
import 'js_static.dart';
import 'literal_image_array_rule.dart';
import 'login_check_js.dart';
import 'offline_sample.dart';
import 'parse_models.dart';
import 'parser_exception.dart';
import 'source_dispatch.dart';
import 'url_utils.dart';

/// 书源解析层：以 [RuleEngine] 与 [SourceHttpClient] 契约为依赖，
/// 完成搜索、发现、详情、目录、正文的抓取与结构化解析。
///
/// 所有失败路径均抛出带定位信息（阶段 / 字段 / 规则 / URL / 状态码）的
/// [ParserException]，不静默返回空结果。
class SourceParser {
  SourceParser({
    required this.ruleEngine,
    required this.httpClient,
    this.rateLimiter,
    this.jsEvaluator,
    this.webView,
    this.maxPages = 20,
    this.browserAwaitHost,
    this.cookieStore,
    this.challengeRetryDelay = const Duration(milliseconds: 300),
  }) : assert(maxPages > 0, 'maxPages 必须大于 0');

  final RuleEngine ruleEngine;
  final SourceHttpClient httpClient;

  /// 书源级 `header` 为 `@js:` / `<js>` 脚本时使用的求值器；未注入时按
  /// 能力未接入报错，普通 JSON header 不受影响。
  final JsEvaluator? jsEvaluator;

  /// 书源级限速器（常驻实例）；未注入时请求行为保持不变。
  final SourceRateLimiter? rateLimiter;

  /// 书源 WebView 渲染能力（`ruleContent.webJs` 使用）。
  ///
  /// 仅当书源配置了非空 `ruleContent.webJs` 且本字段非空、平台声明支持时，
  /// 才把已通过现有传输层获取的页面 HTML 交给平台渲染；实现不另发请求。
  /// 未注入时保持原有的「能力未接入」诊断，未配置网页规则的普通书源不受影响。
  final SourceWebView? webView;

  /// 浏览器人机验证宿主（挑战页自动恢复闭环使用）。
  ///
  /// 未注入或平台声明不支持时，命中挑战页不弹窗，直接给出固定的
  /// `E_RISK_CONTROL` + `challenge` 诊断；实现不另发请求。
  final SourceBrowserAwaitHost? browserAwaitHost;

  /// 验证完成后回写 Cookie 的存储；为 null 时不回写。
  final CookieStore? cookieStore;

  /// 浏览器人机验证完成、重发验证后的等待时长（测试可注入
  /// `Duration.zero` 避免真实等待）。
  final Duration challengeRetryDelay;

  /// 目录 / 正文分页抓取的最大页数（含首页）。
  final int maxPages;

  // ---------------------------------------------------------------------------
  // 搜索
  // ---------------------------------------------------------------------------

  /// 按书源 `searchUrl` 搜索关键词 [key]，返回结构化书籍列表。
  Future<List<SearchBook>> search(
    BookSource source,
    String key, {
    int page = 1,
  }) async {
    final sample = OfflineSample.tryParse(source);
    if (sample != null) {
      return sample.search(source, key, page: page);
    }
    return _diagnoseStage<List<SearchBook>>(
      stage: SourceDiagnosticStages.search,
      action: () => _traceStage(
        stage: '搜索',
        field: 'ruleSearch.bookList',
        countOf: (books) => books.length,
        action: () => _search(source, key, page: page),
      ),
      onValue: (books) {
        final isEmpty = books.isEmpty;
        return (
          isEmpty
              ? SourceDiagnosticStatus.empty
              : SourceDiagnosticStatus.success,
          SourceDiagnosticParse(
            field: 'bookList',
            outcome: isEmpty
                ? RuleOutcome.noMatch.name
                : RuleOutcome.matched.name,
            count: books.length,
            empty: isEmpty,
          ),
        );
      },
    );
  }

  Future<List<SearchBook>> _search(
    BookSource source,
    String key, {
    int page = 1,
  }) async {
    const phase = 'search';
    final searchUrl = source.searchUrl;
    if (searchUrl == null || searchUrl.trim().isEmpty) {
      throw _ruleMissing(
        phase: phase,
        message: '书源未配置 searchUrl',
        field: 'searchUrl',
      );
    }
    final bookListRule = source.ruleSearch.bookList;
    if (bookListRule == null || bookListRule.trim().isEmpty) {
      throw _ruleMissing(
        phase: phase,
        message: '缺少规则字段 ruleSearch.bookList',
        field: 'ruleSearch.bookList',
      );
    }
    // 搜索关键词与页码写入 [RuleContext.variables]，供 JS 规则全局 `key` /
    // `page` 取值（Legado 语义）；同一份变量也传给书单解析。
    final variables = <String, Object?>{'key': key, 'page': page};
    final context = _sourceContext(
      source: source,
      pageUrl: source.bookSourceUrl,
      variables: variables,
    );
    final String url;
    if (isDynamicScriptUrlTemplate(searchUrl.trim())) {
      // 动态 searchUrl（`<js>` / `@js:` / `javascript:`）：脚本在运行时求值，
      // 结果交给 buildEvaluatedSearchUrl 走与静态地址相同的模板展开与收尾校验。
      url = await _evaluateDynamicSearchUrl(
        source: source,
        rawSearchUrl: searchUrl,
        context: context,
        key: key,
        page: page,
      );
    } else {
      final localFunctionValues = await _resolveSearchLocalFunctionValues(
        source: source,
        searchUrl: searchUrl,
        phase: phase,
        context: context,
      );
      try {
        url = buildSearchUrl(
          searchUrl: searchUrl,
          bookSourceUrl: source.bookSourceUrl,
          key: key,
          page: page,
          localFunctionValues: localFunctionValues,
        );
      } on DynamicUrlTemplateException catch (e) {
        throw ParserException(
          kind: ParserErrorKind.invalidFormat,
          phase: phase,
          message: e.reason,
          field: 'searchUrl',
        );
      }
    }
    final response = await _fetch(phase: phase, url: url, source: source);
    final pageUrl = _pageUrl(response, url);
    return _parseBookList(
      source: source,
      rule: source.ruleSearch,
      phase: phase,
      fieldPrefix: 'ruleSearch',
      pageUrl: pageUrl,
      body: response.body,
      applyCheckKeyWord: true,
      variables: variables,
    );
  }

  /// 解析搜索地址中 `jsLib` 零参函数模板（`{{name()}}`）的真实取值。
  ///
  /// 仅在书源配置了 `jsLib` 且 [searchUrl] 含零参函数占位符时调用
  /// [JsLibraryScope.evaluateFunctions]；每个库函数仍通过当前规则引擎的
  /// `@js:` 路径执行 [JsLibraryScope] 生成的受限访问表达式，不执行普通模板
  /// 表达式，也不访问网络。规则引擎支持共享执行预算时，本方法只创建一份
  /// 预算供同一模板的全部库函数借用（借用方不续期、不释放），并在结束时由
  /// 本方法释放；不支持时保持旧同步路径，库函数异步规划由 evaluateFunctions
  /// 固定拒绝。求值失败时保留并抛出诊断对应的解析异常。
  Future<Map<String, String>> _resolveSearchLocalFunctionValues({
    required BookSource source,
    required String searchUrl,
    required String phase,
    required RuleContext context,
  }) async {
    final jsLib = context.jsLib;
    // 与 buildSearchUrl 使用同一规范化结果：尾随选项内字符串之外的结构空白
    // （换行/制表/空格）不影响 `{{name()}}` 模板识别，也不应让整条模板被当作
    // 「含控制字符」而整体拒绝。
    final template = normalizeUrlOptionWhitespace(searchUrl) ?? searchUrl;
    if (jsLib == null || !_hasLibraryFunctionTemplate(template)) {
      return const <String, String>{};
    }
    final engine = ruleEngine;
    final executionEngine = engine is JsExecutionRuleEngine ? engine : null;
    ParserException? evaluationError;

    ParserException stoppedException(JsExecutionStopped error) {
      final diagnostic = JsDiagnostic(
        code: error.reason == JsStopReason.deadlineExceeded
            ? RuleDiagnosticCode.timeout
            : RuleDiagnosticCode.cancelled,
        message: '搜索地址本地函数模板求值已停止',
        capability: 'js',
        errorType: 'other',
      );
      return ParserException.fromDiagnostic(
        diagnostic: diagnostic,
        phase: phase,
        field: 'searchUrl',
        rule: searchUrl,
        url: source.bookSourceUrl,
        cause: error,
      );
    }

    JsExecutionContext? execution;
    try {
      execution = executionEngine?.beginJsExecution();
    } on JsExecutionStopped catch (error) {
      final wrapped = stoppedException(error);
      evaluationError ??= wrapped;
      throw wrapped;
    }
    try {
      final values = await JsLibraryScope.evaluateFunctions(
        jsLib,
        template,
        context: context,
        allowAsync: execution != null,
        evaluateRule: (script, borrowedExecution) async {
          try {
            final RuleResponse response;
            if (borrowedExecution != null && executionEngine != null) {
              response = await executionEngine.evaluateWithExecution(
                RuleRequest(
                  rule: '@js: $script',
                  content: null,
                  context: context,
                  execution: borrowedExecution,
                ),
              );
            } else {
              response = await engine.evaluate(
                RuleRequest(
                  rule: '@js: $script',
                  content: null,
                  context: context,
                ),
              );
            }
            return JsEvaluationResult(
              values: response.values,
              logs: response.logs,
              diagnostics: response.diagnostics,
            );
          } on ParserException catch (error) {
            evaluationError ??= error;
            rethrow;
          } catch (error) {
            final wrapped = ParserException(
              kind: ParserErrorKind.ruleEvaluation,
              phase: phase,
              message: '搜索地址本地函数模板求值失败',
              field: 'searchUrl',
              rule: searchUrl,
              url: source.bookSourceUrl,
              cause: error,
            );
            evaluationError ??= wrapped;
            throw wrapped;
          }
        },
        execution: execution,
      );
      final error = evaluationError;
      if (error != null) {
        throw error;
      }
      return values;
    } on JsLibraryEvaluationFailed catch (error) {
      final diagnostic = _dominantDiagnostic(error.diagnostics);
      final wrapped = diagnostic == null
          ? ParserException(
              kind: ParserErrorKind.ruleEvaluation,
              phase: phase,
              message: '搜索地址本地函数模板求值失败',
              field: 'searchUrl',
              rule: searchUrl,
              url: source.bookSourceUrl,
              cause: error,
            )
          : ParserException.fromDiagnostic(
              diagnostic: diagnostic,
              phase: phase,
              field: 'searchUrl',
              rule: searchUrl,
              url: source.bookSourceUrl,
              cause: error,
            );
      evaluationError ??= wrapped;
      throw wrapped;
    } on JsExecutionStopped catch (error) {
      final wrapped = stoppedException(error);
      evaluationError ??= wrapped;
      throw wrapped;
    } finally {
      execution?.dispose();
    }
  }

  /// 动态地址脚本（searchUrl / 发现分类地址）求值并取首个非空结果。
  ///
  /// 返回 `(evaluated, error)`：`evaluated` 非空表示脚本有可用输出（结果优先，
  /// 伴随的宿主诊断不否决结果，与 [parseExploreUrlAsync] 一致）；`evaluated`
  /// 为空时调用方应抛出 `error`（无诊断时为固定的 invalidFormat）。
  ///
  /// 求值直接使用 [jsEvaluator] 的既有预算（worker 默认 30s），不额外延长、
  /// 不在此处重试；脚本异常 / 超时按诊断码映射为 [ParserException] 上抛，不吞掉。
  /// 注意：外层 `searchParserRetryPolicy` 对超时仍按既有策略重试整次搜索，
  /// 动态地址脚本因此可能被重复执行（含 `java.ajax` 等副作用）；这里保持与
  /// 动态 exploreUrl 相同诊断码，不改写为不可重试错误，以免丢失超时诊断。
  Future<({String evaluated, ParserException? error})> _evaluateDynamicUrlScript({
    required String script,
    required RuleContext context,
    required String phase,
    required String field,
    required String ruleField,
    required String rawRule,
    required String sourceUrl,
    required String label,
  }) async {
    final evaluator = jsEvaluator;
    if (evaluator == null) {
      throw ParserException.fromDiagnostic(
        diagnostic: JsDiagnostic(
          code: RuleDiagnosticCode.capabilityUnsupported,
          message: '[js] 当前未接入 JS 引擎，动态$label暂不支持',
          capability: 'js',
          ruleField: ruleField,
        ),
        phase: phase,
        field: field,
        rule: rawRule,
        url: sourceUrl,
      );
    }
    if (script.isEmpty) {
      return (evaluated: '', error: null);
    }
    var evaluated = '';
    ParserException? error;
    try {
      final result = await evaluator.evaluate(script, context: context);
      final diagnostic = _dominantDiagnostic(result.diagnostics);
      if (diagnostic != null) {
        error = ParserException.fromDiagnostic(
          diagnostic: JsDiagnostic(
            code: diagnostic.code,
            message: diagnostic.message,
            capability: diagnostic.capability ?? 'js',
            className: diagnostic.className,
            member: diagnostic.member,
            ruleField: ruleField,
            errorType: diagnostic.errorType,
            reasonCode: diagnostic.reasonCode,
            scriptLine: diagnostic.scriptLine,
            scriptCol: diagnostic.scriptCol,
            elapsedMs: diagnostic.elapsedMs,
            jsStack: diagnostic.jsStack,
          ),
          phase: phase,
          field: field,
          rule: rawRule,
          url: sourceUrl,
        );
      }
      // 结果优先：即使伴随宿主诊断（`java.put` / `java.ajax` 被拒等）也继续
      // 取结果值——真实书源脚本常在触发宿主拒绝后仍返回合法地址。
      for (final value in result.values) {
        final candidate = value.trim();
        if (candidate.isNotEmpty) {
          evaluated = candidate;
          break;
        }
      }
    } on ParserException catch (e) {
      error = e;
    } catch (e) {
      error = ParserException(
        kind: ParserErrorKind.ruleEvaluation,
        phase: phase,
        message: '动态$label求值异常: $e',
        field: field,
        rule: rawRule,
        url: sourceUrl,
        cause: e,
      );
    }
    return (evaluated: evaluated, error: error);
  }

  /// 动态 searchUrl（`<js>` / `@js:` / `javascript:`）求值并构建搜索地址。
  ///
  /// 求值上下文带 `key` / `page` 变量与书源快照（`source` / `baseUrl`）；
  /// 脚本返回值交给 [buildEvaluatedSearchUrl] 做模板展开与收尾校验
  /// （JSON 请求对象或 URL 字符串，二者口径一致）。
  Future<String> _evaluateDynamicSearchUrl({
    required BookSource source,
    required String rawSearchUrl,
    required RuleContext context,
    required String key,
    required int page,
  }) async {
    const phase = 'search';
    const field = 'searchUrl';
    final result = await _evaluateDynamicUrlScript(
      script: _extractExploreJsScript(rawSearchUrl.trim()),
      context: context,
      phase: phase,
      field: field,
      ruleField: field,
      rawRule: rawSearchUrl,
      sourceUrl: source.bookSourceUrl,
      label: '搜索地址',
    );
    final evaluated = result.evaluated;
    final error = result.error;
    if (evaluated.isEmpty) {
      if (error != null) throw error;
      throw ParserException(
        kind: ParserErrorKind.invalidFormat,
        phase: phase,
        message: '搜索地址动态脚本未返回内容',
        field: field,
        rule: rawSearchUrl,
        url: source.bookSourceUrl,
      );
    }
    if (error != null) {
      // 有宿主诊断但仍拿到可用地址：诊断降级为操作日志，不否决结果。
      SourceOperationLog.mark(
        '$phase 脚本结果优先',
        code: error.diagnostic?.code,
        field: field,
      );
    }
    try {
      // 与静态 searchUrl 分支对齐：脚本求值结果里若仍含 `jsLib` 零参函数
      // 模板（`{{name()}}`），先按同一规则解析真实取值，再交给
      // buildEvaluatedSearchUrl 展开收尾；解析失败按本地函数求值诊断上抛。
      final localFunctionValues = await _resolveSearchLocalFunctionValues(
        source: source,
        searchUrl: evaluated,
        phase: phase,
        context: context,
      );
      return buildEvaluatedSearchUrl(
        evaluated: evaluated,
        bookSourceUrl: source.bookSourceUrl,
        key: key,
        page: page,
        localFunctionValues: localFunctionValues,
      );
    } on DynamicUrlTemplateException catch (e) {
      throw ParserException(
        kind: ParserErrorKind.invalidFormat,
        phase: phase,
        message: e.reason,
        field: field,
        rule: rawSearchUrl,
        url: source.bookSourceUrl,
      );
    }
  }

  /// 动态分类地址（`<js>` / `@js:` / `javascript:`）求值，返回脚本输出的地址文本。
  ///
  /// 上下文带 `page` 变量与书源快照（`source` / `baseUrl` = 书源地址）；结果
  /// 随后由 [ExploreCategory.pageUrl] 做与静态分类地址相同的白名单模板展开
  /// （`{{page}}` 等）与相对地址解析。
  Future<String> _evaluateDynamicExploreUrl({
    required BookSource source,
    required ExploreCategory category,
    required int page,
  }) async {
    const phase = 'explore';
    const field = 'exploreUrl.url';
    final raw = category.url;
    final result = await _evaluateDynamicUrlScript(
      script: _extractExploreJsScript(raw.trim()),
      context: _sourceContext(
        source: source,
        pageUrl: source.bookSourceUrl,
        variables: <String, Object?>{'page': page},
      ),
      phase: phase,
      field: field,
      ruleField: 'exploreUrl',
      rawRule: raw,
      sourceUrl: source.bookSourceUrl,
      label: '分类地址',
    );
    final evaluated = result.evaluated;
    final error = result.error;
    if (evaluated.isEmpty) {
      if (error != null) throw error;
      throw ParserException(
        kind: ParserErrorKind.invalidFormat,
        phase: phase,
        message: '分类地址动态脚本未返回内容',
        field: field,
        rule: raw,
        url: source.bookSourceUrl,
      );
    }
    if (error != null) {
      SourceOperationLog.mark(
        '$phase 脚本结果优先',
        code: error.diagnostic?.code,
        field: 'exploreUrl',
      );
    }
    return evaluated;
  }

  // ---------------------------------------------------------------------------
  // 发现（explore）
  // ---------------------------------------------------------------------------

  /// 解析书源的 `exploreUrl` JSON（`title` / `url` / `style` / `infoMap`）。
  List<ExploreCategory> parseExploreUrl(BookSource source) =>
      parseExploreCategories(source.exploreUrl);

  /// 解析书源 `exploreUrl`，动态发现脚本（`<js>` / `@js:` / `javascript:`）
  /// 走异步 JS 求值；非动态前缀时与同步 [parseExploreUrl] 等价。
  ///
  /// 动态前缀时先剥离包装执行脚本，把返回值 trim 后交给
  /// [parseExploreCategories] 解析（JSON 数组或旧式列表）。JS 求值失败
  /// （能力未接入 / 执行异常）或返回空字符串时回退同步静态提取（G/B/W
  /// 兼容）；回退也失败时抛出原 JS 错误的 [ParserException]，保住
  /// capability / 执行异常等诊断分类。
  Future<List<ExploreCategory>> parseExploreUrlAsync(
    BookSource source, {
    String phase = 'explore',
  }) async {
    final raw = source.exploreUrl;
    final trimmed = raw?.trim() ?? '';
    if (raw == null ||
        trimmed.isEmpty ||
        !startsWithDynamicScriptPrefix(trimmed)) {
      return parseExploreCategories(raw, phase: phase);
    }
    final script = _extractExploreJsScript(trimmed);
    String evaluated = '';
    ParserException? jsError;
    final evaluator = jsEvaluator;
    if (evaluator == null) {
      jsError = ParserException.fromDiagnostic(
        diagnostic: const JsDiagnostic(
          code: RuleDiagnosticCode.capabilityUnsupported,
          message: '[js] 当前未接入 JS 引擎，动态 exploreUrl 暂不支持',
          capability: 'js',
          ruleField: 'exploreUrl',
        ),
        phase: phase,
        field: 'exploreUrl',
        rule: raw,
      );
    } else if (script.isNotEmpty) {
      try {
        final result = await evaluator.evaluate(
          script,
          context: _sourceContext(
            source: source,
            pageUrl: source.bookSourceUrl,
          ),
        );
        final diagnostic = _dominantDiagnostic(result.diagnostics);
        if (diagnostic != null) {
          jsError = ParserException.fromDiagnostic(
            diagnostic: JsDiagnostic(
              code: diagnostic.code,
              message: diagnostic.message,
              capability: diagnostic.capability ?? 'js',
              className: diagnostic.className,
              member: diagnostic.member,
              ruleField: 'exploreUrl',
              errorType: diagnostic.errorType,
              reasonCode: diagnostic.reasonCode,
              scriptLine: diagnostic.scriptLine,
              scriptCol: diagnostic.scriptCol,
              elapsedMs: diagnostic.elapsedMs,
              jsStack: diagnostic.jsStack,
            ),
            phase: phase,
            field: 'exploreUrl',
            rule: raw,
          );
        }
        // 结果优先：即使伴随宿主诊断（`java.put` / `java.ajax` 被拒等）也继续
        // 取结果值——真实书源脚本常在触发宿主拒绝后仍返回合法分类 JSON。诊断
        // 不否决结果，只保留为回退失败时的错误来源（见下方 `jsError`）。
        for (final value in result.values) {
          final candidate = value.trim();
          if (candidate.isNotEmpty) {
            evaluated = candidate;
            break;
          }
        }
      } on ParserException catch (error) {
        jsError = error;
      } catch (error) {
        jsError = ParserException(
          kind: ParserErrorKind.ruleEvaluation,
          phase: phase,
          message: '动态 exploreUrl 求值异常: $error',
          field: 'exploreUrl',
          rule: raw,
          cause: error,
        );
      }
    }
    if (evaluated.isNotEmpty) {
      try {
        final categories = parseExploreCategories(evaluated, phase: phase);
        final diagnosticError = jsError;
        if (diagnosticError != null) {
          // 有宿主诊断但仍拿到可用分类：诊断降级为操作日志，不否决结果。
          SourceOperationLog.mark(
            '$phase 脚本结果优先',
            code: diagnosticError.diagnostic?.code,
            field: 'exploreUrl',
            count: categories.length,
          );
        }
        return categories;
      } on ParserException catch (parseError) {
        // 脚本正常执行但返回空分类数组（#588 戊戟武侠 `@js` 返回 `[]`）：不能
        // 报成「exploreUrl 未配置任何分类」，改报脚本返回空分类列表；错误码
        // 仍为 E_NO_MATCH（保留 noMatch 诊断）。
        final scriptReturnedEmpty =
            parseError.diagnostic?.code == RuleDiagnosticCode.noMatch &&
            _isExploreEmptyArrayJson(evaluated);
        // 脚本返回内容不是合法分类数据：仍尝试静态提取（G/B/W 兼容）。
        try {
          return parseExploreCategories(raw, phase: phase);
        } on ParserException {
          if (scriptReturnedEmpty && jsError == null) {
            throw _diagnosticException(
              diagnostics: const <JsDiagnostic>[],
              hasValues: false,
              phase: phase,
              field: 'exploreUrl',
              noMatchMessage: '@js 脚本返回空分类列表：脚本正常执行但未输出任何分类',
              rule: raw,
            );
          }
          throw jsError ?? parseError;
        }
      }
    }
    try {
      return parseExploreCategories(raw, phase: phase);
    } on ParserException catch (fallbackError) {
      throw jsError ?? fallbackError;
    }
  }

  /// 剥离动态 exploreUrl 的脚本包装：`<js>…</js>` 去头尾，`@js:` 与
  /// `javascript:` 去头（前缀识别大小写不敏感，切片保持原文）。
  static String _extractExploreJsScript(String text) {
    final lower = text.toLowerCase();
    if (lower.startsWith(jsPostProcessPrefix)) {
      return text.substring(jsPostProcessPrefix.length).trim();
    }
    if (lower.startsWith(jsProtocolPrefix)) {
      return text.substring(jsProtocolPrefix.length).trim();
    }
    if (lower.startsWith(jsTagOpen)) {
      var code = text.substring(jsTagOpen.length);
      final close = code.toLowerCase().lastIndexOf(jsTagClose);
      if (close >= 0) code = code.substring(0, close);
      return code.trim();
    }
    return text.trim();
  }

  /// 动态 exploreUrl 返回值是否是空分类数组（如 `[]` / 带尾逗号或裸换行的
  /// 空数组），用于把「脚本返回空」与「exploreUrl 未配置任何分类」区分开。
  static bool _isExploreEmptyArrayJson(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return false;
    Object? decoded;
    try {
      decoded = jsonDecode(trimmed);
    } catch (_) {
      try {
        decoded = jsonDecode(_sanitizeExploreJson(trimmed));
      } catch (_) {
        try {
          decoded = jsonDecode(_relaxExploreJsLiteral(trimmed));
        } catch (_) {
          return false;
        }
      }
    }
    return decoded is List && decoded.isEmpty;
  }

  /// 解析原始 exploreUrl：JSON 数组、旧式「标题::地址」逐行列表，或 JS 动态
  /// 发现脚本（只静态提取）。三者优先级为：动态脚本 → JSON → 旧式列表。
  ///
  /// 交接稿口径：
  /// - JSON 数组条目支持 `title` / `url` / `type` / `action` / `style` / `infoMap`；
  /// - 以 `<js>` / `@js:` / `javascript:` 开头的动态脚本仅做静态识别与
  ///   文本提取（[extractJsExploreEntries]），**不执行 JS**；提取不到任何条目
  ///   时抛 emptyResult；
  /// - 非 JSON 且非动态脚本的文本按旧式「标题::地址」逐行列表解析
  ///   （见 [_tryParseLegacyExploreList]），解析不到任何有效分类时仍按
  ///   invalidFormat 报错。
  List<ExploreCategory> parseExploreCategories(
    String? raw, {
    String phase = 'explore',
  }) {
    if (raw == null || raw.trim().isEmpty) {
      throw _ruleMissing(
        phase: phase,
        message: '书源未配置 exploreUrl',
        field: 'exploreUrl',
      );
    }
    final trimmed = raw.trim();
    if (startsWithDynamicScriptPrefix(trimmed)) {
      final categories = <ExploreCategory>[
        for (final entry in extractJsExploreEntries(trimmed))
          ExploreCategory(
            title: entry.title,
            url: entry.url,
            type: entry.type,
            action: entry.action,
            style: entry.style,
            layout: parseExploreLayout(entry.style),
          ),
      ];
      return _ensureExploreCategories(
        categories,
        raw: raw,
        phase: phase,
        noMatchMessage: '动态 exploreUrl 未静态提取到任何分类',
      );
    }
    Object? decoded;
    Object? decodeError;
    var decodeSucceeded = false;
    try {
      decoded = jsonDecode(raw);
      decodeSucceeded = true;
    } catch (e) {
      decodeError = e;
      // 真实书源里存在轻微畸形 JSON（数组 / 对象尾逗号、字符串内裸换行）：
      // 只做不会误伤合法数据的清洗后重试一次，仍失败才走旧式列表或报错。
      final sanitized = _sanitizeExploreJson(raw);
      if (sanitized != raw) {
        try {
          decoded = jsonDecode(sanitized);
          decodeSucceeded = true;
        } catch (_) {
          // 保留原文的首次错误文案，报错信息不因重试而改变。
        }
      }
      // 单引号字符串 / 无引号对象键等 JS 字面量写法（#464 晋江文学、#437
      // 友爱）：严格 JSON 与轻量清洗都失败后，再做一次「JS 字面量 → JSON」
      // 转换重试；转换结果仍交给 jsonDecode 判定。
      if (!decodeSucceeded) {
        final relaxed = _relaxExploreJsLiteral(raw);
        if (relaxed != raw) {
          try {
            decoded = jsonDecode(relaxed);
            decodeSucceeded = true;
          } catch (_) {
            // 保留原文的首次错误文案，报错信息不因重试而改变。
          }
        }
      }
    }
    if (!decodeSucceeded) {
      // 旧式书源把发现分类写成逐行「标题::地址」文本（部分源还会在同一行
      // 末尾再跟一段选项，如 `::aa`）。只在文本确实能解析出有效分类时采用
      // 该格式；否则仍按 JSON 报错，避免把任意文本当成地址。
      final legacy = _tryParseLegacyExploreList(raw);
      if (legacy != null) {
        return _ensureExploreCategories(
          legacy,
          raw: raw,
          phase: phase,
          noMatchMessage: '旧式 exploreUrl 列表未解析到任何有效分类',
        );
      }
      throw ParserException(
        kind: ParserErrorKind.invalidFormat,
        phase: phase,
        message: 'exploreUrl 不是合法 JSON: $decodeError',
        field: 'exploreUrl',
        rule: raw,
        cause: decodeError,
      );
    }
    if (decoded is! List) {
      throw ParserException(
        kind: ParserErrorKind.invalidFormat,
        phase: phase,
        message: 'exploreUrl 必须是 JSON 数组',
        field: 'exploreUrl',
        rule: raw,
      );
    }
    final categories = <ExploreCategory>[];
    ParserException? firstInvalid;
    var skipped = 0;
    for (var i = 0; i < decoded.length; i++) {
      final entry = decoded[i];
      // 源作者会用 `{"title":"","url":""}` 这类空占位项做区间分隔，也会混入
      // 非对象项：一律跳过，只有整份数据没有任何有效分类时才报错。
      if (entry is! Map) {
        skipped++;
        firstInvalid ??= ParserException(
          kind: ParserErrorKind.invalidFormat,
          phase: phase,
          message: 'exploreUrl 第 ${i + 1} 项不是 JSON 对象',
          field: 'exploreUrl[$i]',
        );
        continue;
      }
      final map = Map<String, dynamic>.from(entry);
      final title = (map['title'] as Object?)?.toString().trim() ?? '';
      final url = (map['url'] as Object?)?.toString().trim() ?? '';
      if (title.isEmpty && url.isEmpty) {
        skipped++;
        firstInvalid ??= ParserException(
          kind: ParserErrorKind.invalidFormat,
          phase: phase,
          message: 'exploreUrl 第 ${i + 1} 项缺少 title 与 url',
          field: 'exploreUrl[$i]',
        );
        continue;
      }
      final action = map['action']?.toString().trim() ?? '';
      categories.add(
        ExploreCategory(
          title: title,
          url: url,
          type: _parseExploreType(map['type'], title: title, url: url),
          action: action,
          style: map['style'],
          infoMap: map['infoMap'],
          layout: parseExploreLayout(map['style']),
          infoFields: parseExploreInfoFields(map['infoMap']),
        ),
      );
    }
    if (skipped > 0) {
      SourceOperationLog.mark(
        '$phase 跳过无效分类项',
        field: 'exploreUrl',
        count: skipped,
      );
    }
    if (categories.isEmpty && firstInvalid != null) {
      throw firstInvalid;
    }
    return _ensureExploreCategories(
      categories,
      raw: raw,
      phase: phase,
      noMatchMessage: 'exploreUrl 未配置任何分类',
    );
  }

  /// 对 `exploreUrl` 的轻微畸形 JSON 做容错清洗，供 [parseExploreCategories]
  /// 在严格 `jsonDecode` 失败后重试一次。
  ///
  /// 只处理真实书源里出现过、且不会误伤合法数据的两种问题：
  /// - **字符串内的裸换行**（`\n` / `\r`）：JSON 不允许串内裸控制字符，这里
  ///   按「折行续写」处理直接删掉——真实源把一条 URL 折成两行书写，若改成
  ///   转义保留换行，后续 `Uri.parse` 会把它编码成 `%0A` 而请求到错误地址；
  /// - **数组 / 对象尾部多余逗号**（`,]`、`,}`，允许中间有空白）。
  ///
  /// 刻意不处理 `//` 与 `/* */` 注释：`https://` 形式的 URL 会被误删。
  /// 串内其它裸控制字符（如制表符）按转义写回，保持数据不变。
  static String _sanitizeExploreJson(String input) {
    final buffer = StringBuffer();
    var inString = false;
    var escaped = false;
    for (var i = 0; i < input.length; i++) {
      final char = input[i];
      if (inString) {
        if (escaped) {
          buffer.write(char);
          escaped = false;
          continue;
        }
        if (char == '\\') {
          buffer.write(char);
          escaped = true;
          continue;
        }
        if (char == '"') {
          buffer.write(char);
          inString = false;
          continue;
        }
        if (char == '\n' || char == '\r') {
          continue; // 折行续写：删掉字符串内的裸换行
        }
        if (char == '\t') {
          buffer.write(r'\t');
          continue;
        }
        buffer.write(char);
        continue;
      }
      if (char == '"') {
        buffer.write(char);
        inString = true;
        continue;
      }
      if (char == ',') {
        var next = i + 1;
        while (next < input.length &&
            _isJsonWhitespace(input.codeUnitAt(next))) {
          next++;
        }
        if (next < input.length) {
          final lookahead = input[next];
          if (lookahead == ']' || lookahead == '}') {
            continue; // 丢弃尾部多余逗号
          }
        }
      }
      buffer.write(char);
    }
    return buffer.toString();
  }

  static bool _isJsonWhitespace(int codeUnit) =>
      codeUnit == 0x20 ||
      codeUnit == 0x09 ||
      codeUnit == 0x0A ||
      codeUnit == 0x0D;

  /// 把真实书源里常见的 JS 对象字面量写法转成合法 JSON，供严格
  /// `jsonDecode` 与 [_sanitizeExploreJson] 都失败后重试：
  /// - 单引号字符串转双引号（内部裸 `"` 转义、`\'` 还原为 `'`）；
  /// - 对象无引号键补双引号（标识符后紧跟 `:`）；
  /// - `:` 后值位置未加引号的裸字符串（如 `title: ༺ˇ»`ʚ女生ɞ´«ˇ༻"`，
  ///   #86 番茄小说）补双引号并转义内部 `"` / `\`；
  /// - 数组 / 对象尾逗号丢弃；
  /// - 字符串内裸换行按折行续写删掉、裸制表符转 `\t`。
  ///
  /// 双引号字符串与其它字符原样保留，字符串内的 `http://` 等 `//` 不会被
  /// 当作注释。结果不做语法校验，仍由 `jsonDecode` 判定：非法输入保持原文
  /// 报错文案不变。
  static String _relaxExploreJsLiteral(String input) {
    final buffer = StringBuffer();
    var i = 0;
    final length = input.length;
    var expectingValue = false;
    while (i < length) {
      final char = input[i];
      if (expectingValue) {
        if (_isJsonWhitespace(input.codeUnitAt(i))) {
          buffer.write(char);
          i++;
          continue;
        }
        expectingValue = false;
        if (_isBareExploreJsValueStart(input, i)) {
          final start = i;
          while (i < length) {
            final c = input[i];
            if (c == ',' || c == '}' || c == ']' || c == '\n' || c == '\r') {
              break;
            }
            i++;
          }
          final rawValue = input.substring(start, i).trim();
          buffer.write('"');
          for (var j = 0; j < rawValue.length; j++) {
            final c = rawValue[j];
            if (c == '"' || c == '\\') buffer.write('\\');
            buffer.write(c);
          }
          buffer.write('"');
          continue;
        }
      }
      if (char == '"' || char == "'") {
        final quote = char;
        buffer.write('"');
        i++;
        var escaped = false;
        while (i < length) {
          final c = input[i];
          if (escaped) {
            if (c == '\n' || c == '\r') {
              // JS 行续接：丢掉反斜杠与换行。
              escaped = false;
              i++;
              continue;
            }
            if (c == "'") {
              buffer.write("'");
            } else if (c == '"') {
              buffer.write(r'\"');
            } else {
              buffer.write('\\');
              buffer.write(c);
            }
            escaped = false;
            i++;
            continue;
          }
          if (c == '\\') {
            escaped = true;
            i++;
            continue;
          }
          if (c == quote) {
            buffer.write('"');
            i++;
            break;
          }
          if (c == '\n' || c == '\r') {
            i++; // 折行续写：删掉字符串内的裸换行
            continue;
          }
          if (c == '\t') {
            buffer.write(r'\t');
            i++;
            continue;
          }
          if (c == '"') {
            // 单引号串内的裸双引号在 JSON 中必须转义。
            buffer.write(r'\"');
            i++;
            continue;
          }
          buffer.write(c);
          i++;
        }
        continue;
      }
      if (_isJsIdentifierStart(input.codeUnitAt(i))) {
        final start = i;
        i++;
        while (i < length && _isJsIdentifierPart(input.codeUnitAt(i))) {
          i++;
        }
        final identifier = input.substring(start, i);
        var lookahead = i;
        while (lookahead < length &&
            _isJsonWhitespace(input.codeUnitAt(lookahead))) {
          lookahead++;
        }
        if (lookahead < length && input[lookahead] == ':') {
          buffer.write('"');
          buffer.write(identifier);
          buffer.write('"');
        } else if (identifier == 'undefined') {
          buffer.write('null');
        } else {
          buffer.write(identifier);
        }
        continue;
      }
      if (char == ':') {
        expectingValue = true;
      }
      if (char == ',') {
        var next = i + 1;
        while (next < length && _isJsonWhitespace(input.codeUnitAt(next))) {
          next++;
        }
        if (next < length && (input[next] == ']' || input[next] == '}')) {
          i++;
          continue; // 丢弃尾部多余逗号
        }
      }
      buffer.write(char);
      i++;
    }
    return buffer.toString();
  }

  static bool _isJsIdentifierStart(int codeUnit) =>
      (codeUnit >= 0x41 && codeUnit <= 0x5A) ||
      (codeUnit >= 0x61 && codeUnit <= 0x7A) ||
      codeUnit == 0x5F ||
      codeUnit == 0x24;

  static bool _isJsIdentifierPart(int codeUnit) =>
      _isJsIdentifierStart(codeUnit) || (codeUnit >= 0x30 && codeUnit <= 0x39);

  /// `:` 后值位置的第一个非空白字符是否应按「未加引号的裸字符串」处理。
  /// 只对明显不是 JSON 值的起始字符生效：字符串 / 对象 / 数组 / 数字 /
  /// `true` / `false` / `null` / `undefined` 交回原有逻辑处理。
  static bool _isBareExploreJsValueStart(String input, int index) {
    final char = input[index];
    if (char == '"' ||
        char == "'" ||
        char == '{' ||
        char == '[' ||
        char == '-' ||
        char == '+' ||
        char == '.' ||
        char == ',' ||
        char == '}' ||
        char == ']' ||
        char == ':') {
      return false;
    }
    final unit = input.codeUnitAt(index);
    if (unit >= 0x30 && unit <= 0x39) return false;
    if (_isJsIdentifierStart(unit)) {
      var end = index + 1;
      while (end < input.length && _isJsIdentifierPart(input.codeUnitAt(end))) {
        end++;
      }
      final identifier = input.substring(index, end);
      if (identifier == 'true' ||
          identifier == 'false' ||
          identifier == 'null' ||
          identifier == 'undefined') {
        return false;
      }
    }
    return true;
  }

  List<ExploreCategory> _ensureExploreCategories(
    List<ExploreCategory> categories, {
    required String raw,
    required String phase,
    required String noMatchMessage,
  }) {
    if (categories.isEmpty) {
      throw _diagnosticException(
        diagnostics: const <JsDiagnostic>[],
        hasValues: false,
        phase: phase,
        field: 'exploreUrl',
        noMatchMessage: noMatchMessage,
        rule: raw,
      );
    }
    return categories;
  }

  /// 旧式 `exploreUrl` 逐行「标题::地址」列表的解析上限。
  static const int _legacyExploreMaxEntries = 200;
  static const int _legacyExploreMaxTitleLength = 120;
  static const int _legacyExploreMaxUrlLength = 2048;

  /// 旧式行尾选项（如 `::aa`）的形态：短标识符，不含路径/查询/协议符号。
  static final RegExp _legacyExploreOptionPattern = RegExp(
    r'^[A-Za-z0-9_-]{1,8}$',
  );

  /// 按 CRLF / LF / CR 拆分旧式「标题::地址」列表。
  ///
  /// 规则：
  /// - 每行只在**首个** `::` 处拆分，地址内剩余冒号与查询串原样保留；
  /// - 行尾若跟明确支持的尾元数据 `::<短选项>`（旧式书源常见的排版标记），
  ///   且该 `::` 不在查询串/片段内，该选项不进入地址；查询串/片段中的 `::`
  ///   原样保留；
  /// - 地址必须是 http/https（无 userinfo）、协议相对（无 userinfo）、以
  ///   `/` `./` `../` `?` 开头或无前导斜杠的相对路径（如
  ///   `list/0/-{{page}}`，不含协议冒号）、以 `{{...}}` 开头的白名单模板
  ///   （不得含显式非 http(s) 协议或 userinfo），或已支持脚本语法的动态脚本
  ///   地址；其他协议（ftp:/file:/data: 等，即使含模板）、任意纯文本与含
  ///   控制字符的行一律丢弃；
  /// - 顺序与标题原样保留；条数与标题/地址长度设上限。
  ///
  /// 解析不到任何有效分类时返回 null（由调用方按原有 invalidFormat 报错）。
  static List<ExploreCategory>? _tryParseLegacyExploreList(String raw) {
    final categories = <ExploreCategory>[];
    for (final line in raw.split(RegExp(r'\r\n|\n|\r'))) {
      if (categories.length >= _legacyExploreMaxEntries) break;
      final trimmedLine = line.trim();
      if (trimmedLine.isEmpty) continue;
      if (_containsControlChar(trimmedLine)) continue;
      final sep = trimmedLine.indexOf('::');
      if (sep <= 0) continue;
      final title = trimmedLine.substring(0, sep).trim();
      if (title.isEmpty || title.length > _legacyExploreMaxTitleLength) {
        continue;
      }
      if (_containsControlChar(title)) continue;
      var candidate = trimmedLine.substring(sep + 2).trim();
      if (!startsWithDynamicScriptPrefix(candidate)) {
        final lastSep = candidate.lastIndexOf('::');
        if (lastSep > 0 && !_hasQueryOrFragmentBefore(candidate, lastSep)) {
          final tail = candidate.substring(lastSep + 2).trim();
          if (_legacyExploreOptionPattern.hasMatch(tail)) {
            candidate = candidate.substring(0, lastSep).trim();
          }
        }
        candidate = _stripLegacyExploreOptionObject(candidate);
      }
      if (!_isLegacyExploreUrl(candidate)) continue;
      categories.add(
        ExploreCategory(
          title: title,
          url: candidate,
          type: ExploreEntryType.link,
        ),
      );
    }
    return categories.isEmpty ? null : categories;
  }

  /// 剥离旧式地址尾部的 `,{...}` 选项对象（如 #81 轻小说机翻机器人
  /// `novel-list?page={{page-1}}&query=魔法$,{'webView': true}`）。
  /// 只认紧跟在 `,` 后的 `{`，且从 `{` 到行尾必须能解析成对象；
  /// 含逗号的普通 query 地址不会被误剥。
  static String _stripLegacyExploreOptionObject(String candidate) {
    var searchEnd = candidate.length;
    while (searchEnd > 0) {
      final comma = candidate.lastIndexOf(',', searchEnd - 1);
      if (comma <= 0) break;
      if (comma + 1 < candidate.length &&
          candidate.codeUnitAt(comma + 1) == 0x7B) {
        final tail = candidate.substring(comma + 1).trim();
        if (_isExploreOptionObject(tail)) {
          return candidate.substring(0, comma).trim();
        }
      }
      searchEnd = comma;
    }
    return candidate;
  }

  /// 旧式选项后缀是否是对象：宽松 JSON / JS 字面量均可解析。
  static bool _isExploreOptionObject(String text) {
    if (!text.startsWith('{') || !text.endsWith('}')) return false;
    Object? decoded;
    try {
      decoded = jsonDecode(text);
    } catch (_) {
      try {
        decoded = jsonDecode(_relaxExploreJsLiteral(text));
      } catch (_) {
        return false;
      }
    }
    return decoded is Map;
  }

  /// `::` 之前是否已进入查询串或片段（`?` / `#`）；用于保留其中的双冒号。
  static bool _hasQueryOrFragmentBefore(String value, int index) {
    final prefix = value.substring(0, index);
    return prefix.contains('?') || prefix.contains('#');
  }

  /// 地址文本中的显式协议前缀（如 `http:` / `file:`）。
  static final RegExp _legacyExploreSchemePattern = RegExp(
    r'^([A-Za-z][A-Za-z0-9+.-]*):',
  );

  /// 无前导斜杠相对地址的字符白名单（#465 汉化吧 `list/0/-{{page}}`、#419
  /// 黑岩 `web/all/-1/-1/-1/-1/0/{{page}}/100`）：只放行 ASCII 路径 / 查询
  /// 字符与 `{{...}}` 模板字符，不含协议冒号、空白与引号等，避免把任意文本
  /// 或 `javascript:` / `data:` 之类协议误当地址。
  static final RegExp _legacyExploreRelativePattern = RegExp(
    r'^[A-Za-z0-9._~%{}+/?=&#@!$,;()\[\]-]+$',
  );

  /// 旧式列表中的地址形态校验：只接受可抓取的 URL 形态或已支持语法的脚本地址。
  static bool _isLegacyExploreUrl(String value) {
    final url = value.trim();
    if (url.isEmpty) return false;
    if (url.length > _legacyExploreMaxUrlLength) return false;
    if (_containsControlChar(url)) return false;
    // 脚本地址独立按已支持脚本语法校验，允许脚本内的普通空格。
    if (startsWithDynamicScriptPrefix(url)) {
      return _isSupportedLegacyExploreScript(url);
    }
    if (url.contains(' ')) return false;
    final schemeMatch = _legacyExploreSchemePattern.firstMatch(url);
    if (schemeMatch != null) {
      final scheme = schemeMatch.group(1)!.toLowerCase();
      if (scheme != 'http' && scheme != 'https') return false;
      final afterScheme = url.substring(schemeMatch.end);
      if (!afterScheme.startsWith('//')) return false;
      return _isLegacyExploreAuthorityValid(afterScheme.substring(2));
    }
    if (url.startsWith('//')) {
      return _isLegacyExploreAuthorityValid(url.substring(2));
    }
    if (url.startsWith('/') ||
        url.startsWith('./') ||
        url.startsWith('../') ||
        url.startsWith('?')) {
      return true;
    }
    // 无前导斜杠的相对路径（如 `list/0/-{{page}}`）：相对 bookSourceUrl
    // 解析由调用方（`_exploreBooks` 的 resolveUrl）完成，这里只做形态校验。
    if (_legacyExploreRelativePattern.hasMatch(url)) return true;
    // 查询串 / 片段里带非 ASCII（如 `novel-list?page={{page-1}}&query=魔法$`）：
    // 路径段仍按 ASCII 白名单校验，查询串只拒绝空白 / 控制字符 / 引号等
    // 危险字符，避免把 `说明::请先登录后查看` 这类纯文本当地址。
    if (_isLegacyExploreRelativeQueryUrl(url)) return true;
    // 带模板地址也不放宽协议与 userinfo 规则：只接受以模板开头、无显式协议
    // 且 authority 不含 userinfo 的地址。
    if (url.startsWith('{{') && url.contains('}}') && !url.contains('://')) {
      return _isLegacyExploreAuthorityValid(url);
    }
    // 其他协议（ftp:、file:、data: 等）与任意纯文本一律拒绝。
    return false;
  }

  /// 动态脚本地址按已支持脚本语法（`<js>` / `@js:` / `javascript:`）校验：
  /// 前缀已由调用方确认，要求脚本代码非空。
  static bool _isSupportedLegacyExploreScript(String url) {
    final lower = url.toLowerCase();
    if (lower.startsWith(jsTagOpen)) {
      final close = lower.indexOf(jsTagClose);
      final code = close < 0
          ? url.substring(jsTagOpen.length)
          : url.substring(jsTagOpen.length, close);
      return code.trim().isNotEmpty;
    }
    if (lower.startsWith(jsPostProcessPrefix)) {
      return url.substring(jsPostProcessPrefix.length).trim().isNotEmpty;
    }
    if (lower.startsWith(jsProtocolPrefix)) {
      return url.substring(jsProtocolPrefix.length).trim().isNotEmpty;
    }
    return false;
  }

  /// 无前导斜杠的相对地址且查询串 / 片段含非 ASCII（真实源把中文关键词
  /// 直接写进 URL）：路径段仍须匹配 [_legacyExploreRelativePattern]，查询串
  /// / 片段只禁止空白、控制字符与引号 / 反引号 / 尖括号 / 反斜杠。
  static bool _isLegacyExploreRelativeQueryUrl(String url) {
    var queryIndex = -1;
    for (var i = 0; i < url.length; i++) {
      final unit = url.codeUnitAt(i);
      if (unit == 0x3F || unit == 0x23) {
        queryIndex = i;
        break;
      }
    }
    if (queryIndex <= 0) return false;
    if (!_legacyExploreRelativePattern.hasMatch(url.substring(0, queryIndex))) {
      return false;
    }
    for (var i = queryIndex; i < url.length; i++) {
      final unit = url.codeUnitAt(i);
      if (unit <= 0x20 ||
          unit == 0x7F ||
          unit == 0x22 ||
          unit == 0x27 ||
          unit == 0x60 ||
          unit == 0x3C ||
          unit == 0x3E ||
          unit == 0x5C ||
          unit == 0x3000 ||
          unit == 0xA0) {
        return false;
      }
    }
    return true;
  }

  /// 校验 `//` 之后的 authority 段：主机非空且不含 userinfo（含空 userinfo `@`）。
  static bool _isLegacyExploreAuthorityValid(String rest) {
    var end = rest.length;
    for (var i = 0; i < rest.length; i++) {
      final unit = rest.codeUnitAt(i);
      if (unit == 0x2f || unit == 0x3f || unit == 0x23) {
        end = i;
        break;
      }
    }
    final authority = rest.substring(0, end);
    if (authority.isEmpty || authority.startsWith(':')) return false;
    return !authority.contains('@');
  }

  static bool _containsControlChar(String value) {
    for (final unit in value.codeUnits) {
      if (unit < 0x20 || unit == 0x7f) return true;
    }
    return false;
  }

  static ExploreEntryType _parseExploreType(
    Object? rawType, {
    required String title,
    required String url,
  }) {
    final value = rawType?.toString().trim().toLowerCase() ?? '';
    switch (value) {
      case 'button':
        return ExploreEntryType.button;
      case 'title':
      case 'header':
      case 'group':
        return ExploreEntryType.title;
      case 'link':
      case 'url':
      case 'item':
        return ExploreEntryType.link;
    }
    if (url.isEmpty && title.isNotEmpty) return ExploreEntryType.title;
    return ExploreEntryType.link;
  }

  /// 将 exploreUrl 条目的 `style` 解释为结构化排版信息。
  ///
  /// 键名按 Android Flexbox 布局参数约定解释（**语义待验证**，规范未展开
  /// `style` 语义）；全部按 JSON 声明值原样保留，不按真机渲染结果反推。
  /// 未识别的键原样保存在 [ExploreLayout.extra]。
  static ExploreLayout parseExploreLayout(Object? style) {
    if (style is! Map) return ExploreLayout.none;
    double? readDouble(String key) {
      final value = style[key];
      if (value is num) return value.toDouble();
      if (value is String) return double.tryParse(value.trim());
      return null;
    }

    int? readInt(String key) {
      final value = style[key];
      if (value is int) return value;
      if (value is num) return value.round();
      if (value is String) return int.tryParse(value.trim());
      return null;
    }

    num? readNum(String key) {
      final value = style[key];
      if (value is num) return value;
      if (value is String) return num.tryParse(value.trim());
      return null;
    }

    bool? readBool(String key) {
      final value = style[key];
      if (value is bool) return value;
      if (value is String) {
        final normalized = value.trim().toLowerCase();
        if (normalized == 'true' || normalized == '1') return true;
        if (normalized == 'false' || normalized == '0') return false;
      }
      return null;
    }

    const knownKeys = <String>{
      'layout_flexGrow',
      'layout_flexShrink',
      'layout_flexBasisPercent',
      'layout_alignSelf',
      'layout_order',
      'layout_wrapBefore',
      'layout_minWidth',
      'layout_minHeight',
      'layout_maxWidth',
      'layout_maxHeight',
      'layout_marginLeft',
      'layout_marginTop',
      'layout_marginRight',
      'layout_marginBottom',
    };
    final extra = <String, dynamic>{};
    for (final entry in style.entries) {
      final key = entry.key.toString();
      if (!knownKeys.contains(key)) extra[key] = entry.value;
    }
    return ExploreLayout(
      flexGrow: readDouble('layout_flexGrow'),
      flexShrink: readDouble('layout_flexShrink'),
      flexBasisPercent: readDouble('layout_flexBasisPercent'),
      alignSelf: readNum('layout_alignSelf'),
      order: readInt('layout_order'),
      wrapBefore: readBool('layout_wrapBefore'),
      minWidth: readDouble('layout_minWidth'),
      minHeight: readDouble('layout_minHeight'),
      maxWidth: readDouble('layout_maxWidth'),
      maxHeight: readDouble('layout_maxHeight'),
      marginLeft: readDouble('layout_marginLeft'),
      marginTop: readDouble('layout_marginTop'),
      marginRight: readDouble('layout_marginRight'),
      marginBottom: readDouble('layout_marginBottom'),
      extra: extra,
    );
  }

  /// 将 exploreUrl 条目的 `infoMap` 解释为键值映射（**语义待验证**：
  /// 假设为字段名到规则/占位键的映射，仅保留标量值）。
  static Map<String, String> parseExploreInfoFields(Object? infoMap) {
    if (infoMap is! Map) return const <String, String>{};
    final result = <String, String>{};
    for (final entry in infoMap.entries) {
      final value = entry.value;
      if (value == null) continue;
      if (value is Map || value is List) continue;
      result[entry.key.toString()] = value.toString();
    }
    return result;
  }

  /// 抓取某个发现分类的第 [page] 页，按 `ruleExplore` 解析书籍列表。
  Future<List<SearchBook>> exploreBooks(
    BookSource source,
    ExploreCategory category, {
    int page = 1,
  }) async {
    final sample = OfflineSample.tryParse(source);
    if (sample != null) {
      return sample.exploreBooks(source, category, page: page);
    }
    return _traceStage(
      stage: '发现书单',
      field: 'ruleExplore.bookList',
      countOf: (books) => books.length,
      action: () => _exploreBooks(source, category, page: page),
    );
  }

  Future<List<SearchBook>> _exploreBooks(
    BookSource source,
    ExploreCategory category, {
    int page = 1,
  }) async {
    const phase = 'explore';
    if (category.url.trim().isEmpty) {
      throw _ruleMissing(
        phase: phase,
        message: '发现分类未配置 url',
        field: 'exploreUrl.url',
      );
    }
    // Legado BookList.analyzeBookList 语义：ruleExplore.bookList 为空时整条
    // 规则回退 ruleSearch（不是逐字段拼接）；两者都空才报 ruleMissing。
    final exploreBookList = source.ruleExplore.bookList?.trim() ?? '';
    final searchBookList = source.ruleSearch.bookList?.trim() ?? '';
    final BookListRule effectiveRule;
    final String effectiveFieldPrefix;
    if (exploreBookList.isNotEmpty) {
      effectiveRule = source.ruleExplore;
      effectiveFieldPrefix = 'ruleExplore';
    } else if (searchBookList.isNotEmpty) {
      effectiveRule = source.ruleSearch;
      effectiveFieldPrefix = 'ruleSearch';
    } else {
      throw _ruleMissing(
        phase: phase,
        message: '缺少规则字段 ruleExplore.bookList（已尝试回退 ruleSearch.bookList，同样为空）',
        field: 'ruleExplore.bookList',
      );
    }
    final String expandedUrl;
    try {
      if (category.isDynamicUrl) {
        // 动态分类地址：先由 JS 求值器执行脚本（上下文带 page 变量与书源
        // 快照），结果再按静态分类地址相同的白名单模板口径展开。
        final evaluatedDynamicUrl = await _evaluateDynamicExploreUrl(
          source: source,
          category: category,
          page: page,
        );
        expandedUrl = category.pageUrl(
          page,
          bookSourceUrl: source.bookSourceUrl,
          evaluatedDynamicUrl: evaluatedDynamicUrl,
        );
      } else {
        expandedUrl = category.pageUrl(
          page,
          bookSourceUrl: source.bookSourceUrl,
        );
      }
    } on DynamicUrlTemplateException catch (e) {
      throw ParserException(
        kind: ParserErrorKind.invalidFormat,
        phase: phase,
        message: e.reason,
        field: 'exploreUrl.url',
      );
    }
    final String url;
    try {
      url = resolveUrl(source.bookSourceUrl, expandedUrl);
    } catch (_) {
      throw ParserException(
        kind: ParserErrorKind.invalidFormat,
        phase: phase,
        message: '发现分类地址无法解析',
        field: 'exploreUrl.url',
      );
    }
    SourceOperationLog.mark('$phase 准备请求');
    final response = await _fetch(phase: phase, url: url, source: source);
    final pageUrl = _pageUrl(response, url);
    return _parseBookList(
      source: source,
      rule: effectiveRule,
      phase: phase,
      fieldPrefix: effectiveFieldPrefix,
      pageUrl: pageUrl,
      body: response.body,
      // Legado 语义：checkKeyWord 仅用于搜索校验；发现阶段即使整条回退
      // ruleSearch，也不执行该过滤（Icu 等发现源据此正常返回书单）。
      applyCheckKeyWord: false,
      // 发现阶段没有搜索关键词，仅页码进入 JS 全局 `page`。
      variables: <String, Object?>{'page': page},
    );
  }

  // ---------------------------------------------------------------------------
  // 详情
  // ---------------------------------------------------------------------------

  /// 抓取 [bookUrl] 页面并按 `ruleBookInfo` 解析书籍详情。
  ///
  /// 可选的 [book] 为调用方从真实解析产物构建的只读书籍上下文快照（如
  /// [buildJsBookBridge] 的返回值），原样透传进本阶段每个 [RuleContext]，
  /// 供 `{{book.name}}` / `{{book.coverUrl}}` 等规则读取。缺省为 null 时，
  /// 仅在 [fallbackName] 非空的情况下退化为最小 `{name: fallbackName}`
  /// 投影；否则保持 null，不伪造其他字段。
  ///
  /// 可选的 [fallbackName] 仅用于书源缺少 `ruleBookInfo.name`、提供了可用的
  /// `ruleBookInfo.tocUrl` 规则且调用方传入真实非空书名时：此时以
  /// [fallbackName] 的 trim 结果作为书名跳过 name 必取，仍按原规则从详情页
  /// 解析目录链接；其余情形（含 name 规则存在但未匹配）保持原有诊断。
  Future<BookInfo> bookInfo(
    BookSource source,
    String bookUrl, {
    String? fallbackName,
    Map<String, dynamic>? book,
  }) async {
    final sample = OfflineSample.tryParse(source);
    if (sample != null) {
      return sample.bookInfo(source, bookUrl);
    }
    return _diagnoseStage<BookInfo>(
      stage: SourceDiagnosticStages.bookInfo,
      action: () => _traceStage(
        stage: '详情',
        field: 'ruleBookInfo.name',
        countOf: (_) => 1,
        action: () => _bookInfo(
          source,
          bookUrl,
          fallbackName: fallbackName,
          book: book,
        ),
      ),
      onValue: (info) {
        final hasName = info.name.trim().isNotEmpty;
        final hasTocUrl = info.tocUrl.trim().isNotEmpty;
        final valid = hasName || hasTocUrl;
        return (
          valid
              ? SourceDiagnosticStatus.success
              : SourceDiagnosticStatus.empty,
          SourceDiagnosticParse(
            field: 'name',
            outcome: valid
                ? RuleOutcome.matched.name
                : RuleOutcome.noMatch.name,
            count: valid ? 1 : 0,
            empty: !valid,
          ),
        );
      },
    );
  }

  Future<BookInfo> _bookInfo(
    BookSource source,
    String bookUrl, {
    String? fallbackName,
    Map<String, dynamic>? book,
  }) async {
    const phase = 'bookInfo';
    if (bookUrl.trim().isEmpty) {
      throw _ruleMissing(phase: phase, message: '缺少书籍详情 URL', field: 'bookUrl');
    }
    final rule = source.ruleBookInfo;
    final hasNameRule = rule.name != null && rule.name!.trim().isNotEmpty;
    final hasTocRule = rule.tocUrl != null && rule.tocUrl!.trim().isNotEmpty;
    final resolvedFallbackName = fallbackName?.trim() ?? '';
    final useFallbackName =
        !hasNameRule && hasTocRule && resolvedFallbackName.isNotEmpty;
    if (!hasNameRule && !useFallbackName) {
      throw _ruleMissing(
        phase: phase,
        message: '缺少规则字段 ruleBookInfo.name',
        field: 'ruleBookInfo.name',
      );
    }
    final response = await _fetch(phase: phase, url: bookUrl, source: source);
    final pageUrl = _pageUrl(response, bookUrl);
    // 书籍上下文：调用方传入的只读快照优先；未提供时仅在 fallbackName
    // 非空的情况下退化为最小 `{name}` 投影，否则保持 null（旧行为）。
    final bookContext =
        book ??
        (resolvedFallbackName.isEmpty
            ? null
            : <String, dynamic>{'name': resolvedFallbackName});
    var context = _sourceContext(
      source: source,
      pageUrl: pageUrl,
      book: bookContext,
      // 详情页规则上下文：注入全局 `fromBookInfo` / `isFromBookInfo` 为 true。
      fromBookInfo: true,
    );
    Object? content = response.body;
    if (rule.init != null && rule.init!.trim().isNotEmpty) {
      final initResponse = await _eval(
        phase: phase,
        field: 'ruleBookInfo.init',
        rule: rule.init,
        content: content,
        context: context,
        mode: RuleResultMode.first,
      );
      final initValue = (initResponse.first ?? '').trim();
      if (initValue.isEmpty) {
        throw _responseException(
          initResponse,
          phase: phase,
          field: 'ruleBookInfo.init',
          noMatchMessage: 'init 规则未匹配到详情容器',
          rule: rule.init,
          url: pageUrl,
        );
      }
      content = initValue;
      context = context.withRootElementAttributes(true);
    }
    final name = useFallbackName
        ? resolvedFallbackName
        : await _requiredScalar(
            rule.name,
            'ruleBookInfo.name',
            phase,
            content,
            context,
            pageUrl,
          );
    final author = await _scalar(
      rule.author,
      'ruleBookInfo.author',
      phase,
      content,
      context,
    );
    final status = await _scalar(
      rule.status,
      'ruleBookInfo.status',
      phase,
      content,
      context,
    );
    final intro = await _scalar(
      rule.intro,
      'ruleBookInfo.intro',
      phase,
      content,
      context,
    );
    final kind = await _scalar(
      rule.kind,
      'ruleBookInfo.kind',
      phase,
      content,
      context,
    );
    final lastChapter = await _scalar(
      rule.lastChapter,
      'ruleBookInfo.lastChapter',
      phase,
      content,
      context,
    );
    final updateTime = await _scalar(
      rule.updateTime,
      'ruleBookInfo.updateTime',
      phase,
      content,
      context,
    );
    final coverRaw = await _scalar(
      rule.coverUrl,
      'ruleBookInfo.coverUrl',
      phase,
      content,
      context,
    );
    final tocUrl = await _bookInfoTocUrl(rule.tocUrl, content, context, phase);
    final wordCount = await _scalar(
      rule.wordCount,
      'ruleBookInfo.wordCount',
      phase,
      content,
      context,
    );
    final canReNameRaw = await _scalar(
      rule.canReName,
      'ruleBookInfo.canReName',
      phase,
      content,
      context,
    );
    final downloadResponse = await _evalOptional(
      phase: phase,
      field: 'ruleBookInfo.downloadUrls',
      rule: rule.downloadUrls,
      content: content,
      context: context,
      mode: RuleResultMode.all,
    );
    final downloadUrls = downloadResponse.values
        .map((v) => v.trim())
        .where((v) => v.isNotEmpty)
        .map((v) => resolveUrl(pageUrl, v))
        .toList(growable: false);
    return BookInfo(
      name: name,
      author: author,
      bookUrl: pageUrl,
      intro: intro,
      status: status,
      kind: kind,
      lastChapter: lastChapter,
      updateTime: updateTime,
      coverUrl: coverRaw.isEmpty ? '' : resolveUrl(pageUrl, coverRaw),
      tocUrl: tocUrl,
      wordCount: wordCount,
      canReName: _parseBool(canReNameRaw),
      downloadUrls: downloadUrls,
    );
  }

  Future<String> _bookInfoTocUrl(
    String? rule,
    Object? content,
    RuleContext context,
    String phase,
  ) async {
    final pageUrl = context.baseUrl;
    if (rule == null || rule.trim().isEmpty) return pageUrl;

    Future<String> evaluate(RuleContext urlContext) async {
      final response = await _evalOptional(
        phase: phase,
        field: 'ruleBookInfo.tocUrl',
        rule: rule,
        content: content,
        context: urlContext,
        throwOnFailure: true,
      );
      return (response.first ?? '').trim();
    }

    final extracted = await evaluate(context.withLegadoUrlExtractor());
    if (extracted.isNotEmpty) {
      return _isTocUrlReference(extracted, allowBarePath: true)
          ? resolveUrl(pageUrl, extracted)
          : pageUrl;
    }

    // 脚本和模板可能有副作用，仅执行一次。普通选择规则可兼容旧的文本取值。
    final lowerRule = rule.toLowerCase();
    if (lowerRule.contains('@js:') ||
        lowerRule.contains('<js>') ||
        rule.contains('{{') ||
        rule.contains(r'##$##')) {
      return pageUrl;
    }
    final legacy = await evaluate(context);
    return _isTocUrlReference(legacy) ? resolveUrl(pageUrl, legacy) : pageUrl;
  }

  static final _invalidTocUrlCharacters = RegExp(r'[\s<>\\\x00-\x1f\x7f]');
  static final _bareTocPath = RegExp(r"^[a-zA-Z0-9_~!$&'()*+,;=@%-]+$");
  static final _tocPathExtension = RegExp(r'\.[^./]+$');

  static bool _isTocUrlReference(String value, {bool allowBarePath = false}) {
    if (allowBarePath && isDynamicScriptUrlTemplate(value)) return true;
    final address = stripUrlOptions(value);
    if (address.isEmpty || _invalidTocUrlCharacters.hasMatch(address)) {
      return false;
    }
    final uri = Uri.tryParse(address);
    if (uri == null) return false;
    if (uri.hasScheme || uri.hasAuthority || address.startsWith('//')) {
      final scheme = uri.scheme;
      return (scheme.isEmpty || scheme == 'http' || scheme == 'https') &&
          uri.host.isNotEmpty;
    }
    // 回退提取的纯文本必须含有地址结构，避免将单词当作路径。
    return address == '.' ||
        address == '..' ||
        address.contains('/') ||
        uri.hasQuery ||
        uri.hasFragment ||
        _tocPathExtension.hasMatch(address) ||
        (allowBarePath && _bareTocPath.hasMatch(address));
  }

  // ---------------------------------------------------------------------------
  // 目录
  // ---------------------------------------------------------------------------

  /// 抓取 [tocUrl] 并按 `ruleToc` 解析章节列表，跟随 `nextTocUrl` 分页。
  ///
  /// [book] / [chapter] 为调用方从真实解析产物构建的只读上下文快照
  /// （如 [buildJsBookBridge] / [buildJsChapterBridge] 的返回值），原样
  /// 透传进每页的 [RuleContext]；解析器不伪造、不按 URL 推导，缺省为 null。
  Future<TocResult> toc(
    BookSource source,
    String tocUrl, {
    Map<String, dynamic>? book,
    Map<String, dynamic>? chapter,
  }) async {
    final sample = OfflineSample.tryParse(source);
    if (sample != null) {
      return sample.toc(source, tocUrl);
    }
    return _diagnoseStage<TocResult>(
      stage: SourceDiagnosticStages.toc,
      action: () => _traceStage(
        stage: '目录',
        field: 'ruleToc.chapterList',
        countOf: (result) => result.chapters.length,
        action: () => _toc(source, tocUrl, book: book, chapter: chapter),
      ),
      onValue: (result) {
        final isEmpty = result.chapters.isEmpty;
        return (
          isEmpty
              ? SourceDiagnosticStatus.empty
              : SourceDiagnosticStatus.success,
          SourceDiagnosticParse(
            field: 'chapterList',
            outcome: isEmpty
                ? RuleOutcome.noMatch.name
                : RuleOutcome.matched.name,
            count: result.chapters.length,
            empty: isEmpty,
            isComplete: result.isComplete,
          ),
        );
      },
    );
  }

  Future<TocResult> _toc(
    BookSource source,
    String tocUrl, {
    Map<String, dynamic>? book,
    Map<String, dynamic>? chapter,
  }) async {
    const phase = 'toc';
    if (tocUrl.trim().isEmpty) {
      throw _ruleMissing(phase: phase, message: '缺少目录 URL', field: 'tocUrl');
    }
    final rule = source.ruleToc;
    final diagnostics = <JsDiagnostic>[];
    // 目录阶段执行的 JS 钩子当前未接入 JS 引擎：仅在执行到本阶段时明确
    // 诊断，不因字段存在而中断整条流水线。
    _collectUnsupportedFieldDiagnostics(
      diagnostics,
      fields: <String, String?>{
        'ruleToc.preUpdateJs': rule.preUpdateJs,
        'ruleToc.formatJs': rule.formatJs,
      },
    );
    final chapters = <Chapter>[];
    final visited = <String>{};
    final pages = <String>[];
    var currentUrl = tocUrl;
    var pageCount = 0;
    var isComplete = true;
    while (true) {
      if (!visited.add(currentUrl)) break;
      final response = await _fetch(
        phase: phase,
        url: currentUrl,
        source: source,
      );
      final pageUrl = _pageUrl(response, currentUrl);
      pages.add(pageUrl);
      final context = _sourceContext(
        source: source,
        pageUrl: pageUrl,
        book: book,
        chapter: chapter,
        // 目录阶段标题取书籍只读快照的真实书名（未提供时保持 null）。
        title: _snapshotText(book?['name']),
        // 目录页规则输入内容即本页 HTML。
        src: response.body,
        // 目录全局 `chapters` 投影当前已解析章节（只公开 index/title/url）。
        chapters: buildJsChaptersBridge(chapters),
      );
      final List<String> items;
      try {
        items = await _tocItems(rule, phase, response.body, pageUrl, context);
      } on ParserException catch (error) {
        if (chapters.isEmpty ||
            error.field != 'ruleToc.chapterList' ||
            error.outcome != RuleOutcome.noMatch) {
          rethrow;
        }
        isComplete = false;
        diagnostics.add(
          JsDiagnostic(
            code: RuleDiagnosticCode.noMatch,
            message: '第 ${pages.length} 个目录页未匹配到章节，目录分页不完整',
            ruleField: error.field,
          ),
        );
        break;
      }
      final itemContext = context.withRootElementAttributes(true);
      for (final item in items) {
        final index = chapters.length;
        final title = await _itemField(
          rule.chapterName,
          'ruleToc.chapterName',
          phase,
          item,
          itemContext,
          pageUrl,
          index,
        );
        final urlRaw = await _itemField(
          rule.chapterUrl,
          'ruleToc.chapterUrl',
          phase,
          item,
          itemContext.withLegadoUrlExtractor(),
          pageUrl,
          index,
        );
        final isVolume = _parseBool(
          await _scalar(
            rule.isVolume,
            'ruleToc.isVolume',
            phase,
            item,
            itemContext,
          ),
        );
        final isVip = _parseBool(
          await _scalar(rule.isVip, 'ruleToc.isVip', phase, item, itemContext),
        );
        final isPay = _parseBool(
          await _scalar(rule.isPay, 'ruleToc.isPay', phase, item, itemContext),
        );
        final updateTime = await _scalar(
          rule.updateTime,
          'ruleToc.updateTime',
          phase,
          item,
          itemContext,
        );
        chapters.add(
          Chapter(
            index: index,
            title: title,
            url: resolveUrl(pageUrl, urlRaw),
            isVolume: isVolume,
            isVip: isVip,
            isPay: isPay,
            updateTime: updateTime,
          ),
        );
      }
      pageCount++;
      if (pageCount >= maxPages) break;
      final nextResponse = await _evalOptional(
        phase: phase,
        field: 'ruleToc.nextTocUrl',
        rule: rule.nextTocUrl,
        content: response.body,
        // 下一页目录规则可读取本页已解析的全部章节（含本页新增条目）。
        context: context.withHostGlobals(
          chapters: buildJsChaptersBridge(chapters),
        ),
        mode: RuleResultMode.all,
        throwOnFailure: true,
      );
      String? nextUrl;
      for (final raw in nextResponse.values) {
        final trimmed = raw.trim();
        if (trimmed.isEmpty) continue;
        final resolved = resolveUrl(pageUrl, trimmed);
        if (!visited.contains(resolved)) {
          nextUrl = resolved;
          break;
        }
      }
      if (nextUrl == null) break;
      currentUrl = nextUrl;
    }
    if (chapters.isEmpty) {
      throw _diagnosticException(
        diagnostics: const <JsDiagnostic>[],
        hasValues: false,
        phase: phase,
        field: 'ruleToc.chapterList',
        noMatchMessage: '目录未解析到任何章节',
        rule: rule.chapterList,
        url: pages.isEmpty ? tocUrl : pages.first,
      );
    }
    return TocResult(
      chapters: chapters,
      pages: pages,
      diagnostics: diagnostics,
      isComplete: isComplete,
    );
  }

  // ---------------------------------------------------------------------------
  // 正文
  // ---------------------------------------------------------------------------

  /// 抓取 [chapterUrl] 并按 `ruleContent` 解析正文，跟随 `nextContentUrl` 分页。
  ///
  /// [book] / [chapter] 为调用方从真实解析产物构建的只读上下文快照
  /// （如 [buildJsBookBridge] / [buildJsChapterBridge] 的返回值），原样
  /// 透传进每页的 [RuleContext]；解析器不伪造、不按 URL 推导，缺省为 null。
  Future<ContentResult> content(
    BookSource source,
    String chapterUrl, {
    Map<String, dynamic>? book,
    Map<String, dynamic>? chapter,
  }) async {
    final sample = OfflineSample.tryParse(source);
    if (sample != null) {
      return sample.content(source, chapterUrl);
    }
    return _diagnoseStage<ContentResult>(
      stage: SourceDiagnosticStages.content,
      action: () => _traceStage(
        stage: '正文',
        field: 'ruleContent.content',
        countOf: (result) => result.pages.length,
        action: () =>
            _content(source, chapterUrl, book: book, chapter: chapter),
      ),
      onValue: (result) {
        final textLength = result.content.trim().length;
        final hasBlocks = result.hasBlocks;
        final isEmpty = textLength == 0 && !hasBlocks;
        return (
          isEmpty
              ? SourceDiagnosticStatus.empty
              : SourceDiagnosticStatus.success,
          SourceDiagnosticParse(
            field: 'content',
            outcome: isEmpty
                ? RuleOutcome.noMatch.name
                : RuleOutcome.matched.name,
            count: hasBlocks ? result.blocks.length : textLength,
            empty: isEmpty,
          ),
        );
      },
    );
  }

  Future<ContentResult> _content(
    BookSource source,
    String chapterUrl, {
    Map<String, dynamic>? book,
    Map<String, dynamic>? chapter,
  }) async {
    const phase = 'content';
    if (chapterUrl.trim().isEmpty) {
      throw _ruleMissing(
        phase: phase,
        message: '缺少章节 URL',
        field: 'chapterUrl',
      );
    }
    final rule = source.ruleContent;
    if (rule.content == null || rule.content!.trim().isEmpty) {
      throw _ruleMissing(
        phase: phase,
        message: '缺少规则字段 ruleContent.content',
        field: 'ruleContent.content',
      );
    }
    final diagnostics = <JsDiagnostic>[];
    // 正文阶段依赖 JS / 加解密能力的字段当前未接入：仅在执行到本阶段时
    // 明确诊断，不因字段存在而中断整条流水线。`ruleContent.webJs` 由
    // [webView] 渲染路径处理（见 [_applyWebJs]），不在此处预先诊断。
    _collectUnsupportedFieldDiagnostics(
      diagnostics,
      fields: <String, String?>{
        'ruleContent.callBackJs': rule.callBackJs,
        'ruleContent.payAction': rule.payAction,
        'ruleContent.imageDecode': rule.imageDecode,
      },
    );
    final webJs = rule.webJs?.trim() ?? '';
    // webJs 仅在注入了平台渲染适配器且平台声明支持时执行；否则保持原有的
    // 「能力未接入」诊断（不中断正文解析，也不发起任何新请求）。
    final webJsRenderable = webJs.isNotEmpty && (webView?.isSupported ?? false);
    if (webJs.isNotEmpty && !webJsRenderable) {
      _collectUnsupportedFieldDiagnostics(
        diagnostics,
        fields: <String, String?>{'ruleContent.webJs': rule.webJs},
      );
    }
    // 正文规则含 `@js:` 后处理时只做静态提取：只按 `@js:` 之前的静态选择器
    // 取原始值（例如图片属性列表），不执行 JS，并给出能力未接入诊断。
    final contentAnalysis = analyzeRuleJs(
      rule.content,
      field: 'ruleContent.content',
    );
    final useStaticContentSelector =
        contentAnalysis.kind == JsRuleKind.postProcess &&
        contentAnalysis.selector.isNotEmpty;
    final staticContentRule = useStaticContentSelector
        ? contentAnalysis.selector
        : rule.content!.trim();
    if (useStaticContentSelector) {
      diagnostics.add(
        const JsDiagnostic(
          code: RuleDiagnosticCode.capabilityUnsupported,
          message:
              '能力未接入：ruleContent.content 的 @js 后处理暂不执行，'
              '仅按静态选择器提取图片/正文',
          capability: 'js',
          ruleField: 'ruleContent.content',
        ),
      );
    }
    final staticSelector = useStaticContentSelector
        ? contentAnalysis.selector
        : rule.content!.trim();
    final imageSourceHint = imageSourceKindHint(staticContentRule);
    final subSelector = rule.subContent?.trim() ?? '';
    final subImageSourceHint = imageSourceKindHint(subSelector);
    // `ruleContent.imageStyle` 的显示模式：仅在显式为 `FULL` 且提取的正文值
    // 确实含 `<img` 标签时，文字源也进入图文块路径（见下方页面循环）。
    final imageStyle = parseContentImageStyle(rule.imageStyle);
    final fullImageStyle = imageStyle?.mode == ContentImageMode.full;
    // 跨页共享：同一图片 URL 只输出一次，避免重复追加。
    final seenImageSrcs = <String>{};
    final chapterBlocks = <ContentBlock>[];
    final visited = <String>{};
    final pages = <String>[];
    final segments = <String>[];
    var title = '';
    // 目录快照里的章节标题作为 `title` 全局初值；正文首次解析出非空标题后
    // 覆盖，不按 URL 或章节序号伪造。
    var hostTitle = _snapshotText(chapter?['title']);
    var currentUrl = chapterUrl;
    var pageCount = 0;
    while (true) {
      if (!visited.add(currentUrl)) break;
      final response = await _fetch(
        phase: phase,
        url: currentUrl,
        source: source,
      );
      final pageUrl = _pageUrl(response, currentUrl);
      // 按实际响应证据分派内容类型：已确定的音频/视频/二进制文件当前
      // 没有对应渲染器，不能进入正文解析被当作小说文本显示。
      _ensureContentResponseSupported(
        source: source,
        response: response,
        pageUrl: pageUrl,
        phase: phase,
        rule: rule.content,
      );
      pages.add(pageUrl);
      // 页面级字段（title / nextContentUrl）使用渲染后的页面 HTML；正文类
      // 规则（content / subContent）使用脚本返回值优先的内容体。
      var pageHtml = response.body;
      String? webJsText;
      // 本页 webView 相关诊断（渲染失败与脚本结果退回），仅在空正文时随
      // 解析异常一起上报，避免被普通空匹配覆盖掉渲染失败原因。
      final pageWebViewDiagnostics = <JsDiagnostic>[];
      if (webJsRenderable) {
        final rendered = await _applyWebJs(
          script: webJs,
          html: response.body,
          pageUrl: pageUrl,
          diagnostics: pageWebViewDiagnostics,
        );
        if (rendered != null) {
          pageHtml = rendered.pageHtml;
          webJsText = rendered.scriptResult;
        }
      }
      diagnostics.addAll(pageWebViewDiagnostics);
      // 当前页上下文：`src` 取本页实际规则内容（渲染后的页面 HTML），
      // `title` 取章节快照标题；首次解析出的正文标题非空时再覆盖。
      var context = _sourceContext(
        source: source,
        pageUrl: pageUrl,
        book: book,
        chapter: chapter,
        title: hostTitle,
        src: pageHtml,
      );
      if (pageCount == 0) {
        title = await _scalar(
          rule.title,
          'ruleContent.title',
          phase,
          pageHtml,
          context,
        );
        if (title.isNotEmpty) {
          hostTitle = title;
          context = context.withHostGlobals(title: hostTitle);
        }
      }
      // 正文下一页地址：先按本页 HTML 解析 `nextContentUrl`，再把解析结果
      // 作为本页 `nextChapterUrl` 全局注入，供本页内容 / 子内容 / 替换规则
      // 读取；分页终止与页数上限语义保持原样。
      String? nextUrl;
      if (pageCount + 1 < maxPages) {
        final nextResponse = await _evalOptional(
          phase: phase,
          field: 'ruleContent.nextContentUrl',
          rule: rule.nextContentUrl,
          content: pageHtml,
          context: context,
          mode: RuleResultMode.first,
        );
        final nextRaw = (nextResponse.first ?? '').trim();
        if (nextRaw.isNotEmpty) {
          nextUrl = resolveUrl(pageUrl, nextRaw);
        }
      }
      if (nextUrl != null) {
        context = context.withHostGlobals(nextChapterUrl: nextUrl);
      }
      // webJs 脚本返回值即该页正文（与官方「网页渲染脚本返回正文」语义一致）：
      // 此时不再用 content 规则二次解析；无返回值时按渲染后的页面 HTML 走原规则。
      // 例外：返回值整段只是地址行（单条或逐行多条）时它不是正文文本——
      // 文本源退回按已渲染 DOM 的内容规则解析（E_WEBJS_URL_RESULT_FALLBACK）；
      // 图片源交给同一条静态图文块路径生成真实图片块，链接本身不计入正文。
      // 非 http(s) 的地址（`javascript:` / `file:` / `data:` 等）整段拒绝，
      // 既不当正文也不当图片；以上分支都不发起新的网络请求。
      final webJsUrlLines = webJsText == null
          ? const (urlOnly: false, httpUrls: <String>[], rejectedScheme: '')
          : _classifyWebJsUrlLines(webJsText);
      final webJsImageUrls = source.bookSourceType == bookSourceTypeImage
          ? webJsUrlLines.httpUrls
          : const <String>[];
      final webJsUrlFallback =
          webJsText != null &&
          source.bookSourceType != bookSourceTypeImage &&
          webJsUrlLines.urlOnly;
      if (webJsUrlFallback) {
        const fallbackDiagnostic = JsDiagnostic(
          code: RuleDiagnosticCode.noMatch,
          message:
              '网页渲染脚本只返回链接，已退回按已渲染 DOM 的内容规则解析'
              '（E_WEBJS_URL_RESULT_FALLBACK）',
          capability: 'webview',
          ruleField: 'ruleContent.webJs',
        );
        diagnostics.add(fallbackDiagnostic);
        pageWebViewDiagnostics.add(fallbackDiagnostic);
      }
      if (webJsUrlLines.rejectedScheme.isNotEmpty) {
        final rejectedDiagnostic = JsDiagnostic(
          code: RuleDiagnosticCode.noMatch,
          message:
              '网页渲染脚本返回的地址不是 http(s) 网络地址，已拒绝'
              '（E_WEBJS_URL_REJECTED）',
          capability: 'webview',
          ruleField: 'ruleContent.webJs',
        );
        diagnostics.add(rejectedDiagnostic);
        pageWebViewDiagnostics.add(rejectedDiagnostic);
      }
      // 脚本返回值接管本页时不再走 content 规则；但纯地址段不是正文文本，
      // 只由图片源转成图文块，文本源（或地址被拒绝时）退回规则解析。
      final webJsTakesPage = webJsText != null && !webJsUrlFallback;
      final useWebJsText =
          webJsTakesPage &&
          webJsImageUrls.isEmpty &&
          webJsUrlLines.rejectedScheme.isEmpty;
      final ({List<String> values, String text, List<JsDiagnostic> diagnostics})
      extraction;
      if (webJsTakesPage) {
        extraction = (
          values: const <String>[],
          text: '',
          diagnostics: const <JsDiagnostic>[],
        );
      } else {
        extraction = await _extractContent(
          rule,
          staticContentRule,
          phase,
          pageHtml,
          pageUrl,
          context,
          allowLiteralImageArray: source.bookSourceType == bookSourceTypeImage,
        );
      }
      diagnostics.addAll(extraction.diagnostics);
      var pageText = useWebJsText ? webJsText : extraction.text;
      final sub = await _evalOptional(
        phase: phase,
        field: 'ruleContent.subContent',
        rule: rule.subContent,
        content: pageHtml,
        context: context,
        mode: RuleResultMode.all,
      );
      final subValues = sub.values
          .map((v) => v.trim())
          .where((v) => v.isNotEmpty)
          .toList(growable: false);
      final subText = subValues.join('\n');
      if (subText.isNotEmpty) {
        pageText = pageText.isEmpty ? subText : '$pageText\n$subText';
      }
      final pageBlocks = <ContentBlock>[];
      // 仅图片型书源（bookSourceType == 2）启用图文块模式；文字源（含 type 0）
      // 即使 @html 内嵌表情或广告图，也沿用原有文本提取、清洗与替换路径。
      // 例外：`ruleContent.imageStyle` 显式为 `FULL` 且提取的正文值确实含
      // `<img` 标签时，文字源也走同一条图文块路径并保留图片块；提取值不含
      // 图片标签或未配置 imageStyle 的 type 0 行为保持不变。
      final contentHasImgTag = <String>[
        ...extraction.values,
        ...subValues,
      ].any(_hasImageTag);
      final useImageBlocks =
          source.bookSourceType == bookSourceTypeImage ||
          (fullImageStyle && contentHasImgTag);
      if (useImageBlocks &&
          (extraction.values.isNotEmpty ||
              subValues.isNotEmpty ||
              webJsImageUrls.isNotEmpty)) {
        final referer = imageRefererForPage(source.header, pageUrl);
        // webJs 脚本直接返回的图片地址（已确认全部是 http(s)）走同一条静态
        // 图文块路径生成真实图片块：不扫描 DOM、不额外发请求，链接不计正文。
        if (webJsImageUrls.isNotEmpty) {
          pageBlocks.addAll(
            buildPageContentBlocks(
              values: webJsImageUrls,
              pageUrl: pageUrl,
              referer: referer,
              selector: 'ruleContent.webJs',
              imageSourceHint: ContentBlockSources.attrJs,
              seenImageSrcs: seenImageSrcs,
            ),
          );
        }
        if (extraction.values.isNotEmpty) {
          pageBlocks.addAll(
            buildPageContentBlocks(
              values: extraction.values,
              pageUrl: pageUrl,
              referer: referer,
              selector: staticSelector,
              imageSourceHint: imageSourceHint,
              seenImageSrcs: seenImageSrcs,
            ),
          );
        }
        if (subValues.isNotEmpty) {
          pageBlocks.addAll(
            buildPageContentBlocks(
              values: subValues,
              pageUrl: pageUrl,
              referer: referer,
              selector: subSelector,
              imageSourceHint: subImageSourceHint,
              seenImageSrcs: seenImageSrcs,
            ),
          );
        }
      }
      if (pageText.isEmpty && pageBlocks.isEmpty) {
        if (pageCount == 0) {
          throw _diagnosticException(
            diagnostics: <JsDiagnostic>[
              ...extraction.diagnostics,
              ...pageWebViewDiagnostics,
            ],
            hasValues: false,
            phase: phase,
            field: 'ruleContent.content',
            noMatchMessage: '正文规则未匹配到内容',
            rule: rule.content,
            url: pageUrl,
          );
        }
        // 后续分页 HTTP 正常但正文无匹配：视为分页结束，保留已解析内容。
        pages.removeLast();
        break;
      }
      segments.add(pageText);
      chapterBlocks.addAll(pageBlocks);
      pageCount++;
      if (pageCount >= maxPages) break;
      if (nextUrl == null) break;
      if (visited.contains(nextUrl)) break;
      currentUrl = nextUrl;
    }
    // 识别到图片块时：blocks 承载有序图文流，content 保留清理后的文本部分
    // （纯图正文 content 可为空串）；纯文本正文 blocks 保持空列表，content
    // 维持原有文本语义。
    final hasImages =
        chapterBlocks.any((block) => block.isImage) &&
        (source.bookSourceType == bookSourceTypeImage || fullImageStyle);
    // 文本路径：按页规范化后再合并（内联 JSON 片段逐页提取 + 转义解码 +
    // HTML 清洗），再做 replaceRegex —— 顺序与 Legado 一致。对整章一次性
    // 提取只会拿到第一个 `content`，后续页正文会被丢弃。图文块路径的文本
    // 由 blocks 承载（块文本在 content_block_extractor 内同样规范化），
    // rawContentText 保持原样供 sourceRegex 提取资源。
    var rawContentText = hasImages
        ? segments.join('\n')
        : segments.map(_formatContentHtml).join('\n');
    final orderedPages = pages.isEmpty ? chapterUrl : pages.last;
    // `replaceRegex` 的脚本求值上下文：与规则求值同一套书源快照，页面
    // 地址取最后一页（与下方资源提取一致）。
    final replaceContext = _sourceContext(
      source: source,
      pageUrl: orderedPages,
      book: book,
      chapter: chapter,
      title: hostTitle,
      // 替换规则的上一步结果即整章原始正文文本。
      src: rawContentText,
    );
    if (rule.replaceRegex != null && rule.replaceRegex!.trim().isNotEmpty) {
      rawContentText = await _applyReplaceRegex(
        rawContentText,
        rule.replaceRegex!,
        phase: phase,
        field: 'ruleContent.replaceRegex',
        context: replaceContext,
      );
    }
    final List<ContentBlock> finalBlocks;
    final String contentText;
    if (hasImages) {
      finalBlocks = await _finalizeChapterBlocks(
        chapterBlocks,
        rule.replaceRegex,
        phase: phase,
        context: replaceContext,
      );
      contentText = finalBlocks
          .where((block) => block.isText)
          .map((block) => block.text)
          .join('\n');
    } else {
      finalBlocks = const <ContentBlock>[];
      contentText = rawContentText;
    }
    final resources = _extractResources(
      rawContentText,
      rule.sourceRegex,
      baseUrl: orderedPages,
      phase: phase,
      field: 'ruleContent.sourceRegex',
    );
    return ContentResult(
      title: title,
      content: contentText.trim(),
      pages: pages,
      resources: resources,
      imageStyle: imageStyle,
      diagnostics: diagnostics,
      blocks: finalBlocks,
    );
  }

  /// 章节正文响应的内容类型分派：只按实际响应证据判定，不按书源
  /// `bookSourceType` 或 URL 扩展名猜测。
  ///
  /// - 文本、图片（含图文 HTML、data URI 图片）与证据不足（unknown）保持
  ///   原有正文解析路径，不拦截；
  /// - 声明为非文本类型的书源若实际返回文本/图片同样放行，避免只凭书源
  ///   类型误拒；
  /// - 仅当响应已确定为音频、视频或二进制文件时，因当前没有对应渲染器，
  ///   抛出 `E_CAPABILITY_UNSUPPORTED`（capability=`media`）诊断，避免被
  ///   当作小说正文文本展示。
  static void _ensureContentResponseSupported({
    required BookSource source,
    required SourceResponse response,
    required String pageUrl,
    required String phase,
    required String? rule,
  }) {
    final decision = dispatchSourceResponse(
      source,
      url: pageUrl,
      contentType: response.contentType,
      bytes: response.bodyBytes,
      body: response.body,
    );
    final kind = decision.effectiveKind;
    final isUnsupportedMedia =
        kind == MediaContentKind.audio ||
        kind == MediaContentKind.video ||
        kind == MediaContentKind.file;
    if (!isUnsupportedMedia) return;
    final probe = decision.probe;
    final evidence = switch (probe?.evidenceSource) {
      MediaEvidenceSource.bytes => '字节签名',
      MediaEvidenceSource.contentType => 'Content-Type',
      MediaEvidenceSource.body => '正文形态',
      MediaEvidenceSource.dataUri => 'data URI',
      MediaEvidenceSource.urlOnly => '响应地址',
      MediaEvidenceSource.none => '响应证据',
      null => '响应证据',
    };
    final mime = probe?.mimeType;
    final mimeDetail = mime == null ? '' : '，MIME $mime';
    final format = switch (kind) {
      MediaContentKind.audio => '音频',
      MediaContentKind.video => '视频',
      MediaContentKind.file => '二进制文件',
      _ => '不可支持内容',
    };
    throw ParserException.fromDiagnostic(
      diagnostic: JsDiagnostic(
        code: RuleDiagnosticCode.capabilityUnsupported,
        message:
            '不可支持的内容格式：章节响应为$format'
            '（依据：$evidence$mimeDetail）。${decision.reason}，'
            '当前没有对应的渲染器，不能作为小说正文显示',
        capability: 'media',
        ruleField: 'ruleContent.content',
      ),
      phase: phase,
      field: 'ruleContent.content',
      rule: rule,
      url: pageUrl,
    );
  }

  /// 在已获取的响应 HTML 上执行 `ruleContent.webJs`。
  ///
  /// 仅把现有传输层拿到的 [html] 交给 [webView] 渲染，不发起任何网络请求；
  /// 渲染成功时返回渲染后的页面 HTML 与脚本返回值（空白返回值按无返回处理）。
  /// 渲染失败只追加 [diagnostics] 并返回 null，由调用方回退到未渲染的原始
  /// 响应 HTML 继续原有规则路径，不中断正文解析；诊断文案不包含 HTML、脚本、
  /// URL 或平台原始异常文本。
  Future<({String pageHtml, String? scriptResult})?> _applyWebJs({
    required String script,
    required String html,
    required String pageUrl,
    required List<JsDiagnostic> diagnostics,
  }) async {
    final adapter = webView;
    if (adapter == null || !adapter.isSupported) return null;
    if (!_isHttpBaseUrl(pageUrl)) {
      diagnostics.add(
        const JsDiagnostic(
          code: RuleDiagnosticCode.capabilityUnsupported,
          message: '网页渲染跳过：页面基准地址不是 http(s)，无法作为渲染 baseUrl',
          capability: 'webview',
          ruleField: 'ruleContent.webJs',
        ),
      );
      return null;
    }
    final SourceWebViewResult result;
    try {
      result = await adapter.render(
        SourceWebViewRequest(html: html, baseUrl: pageUrl, script: script),
      );
    } on SourceWebViewException catch (error) {
      diagnostics.add(_webViewDiagnostic(error));
      return null;
    } catch (_) {
      diagnostics.add(
        const JsDiagnostic(
          code: RuleDiagnosticCode.capabilityUnsupported,
          message: '网页渲染失败：平台渲染异常（E_WEBVIEW_RENDER_FAILED）',
          capability: 'webview',
          ruleField: 'ruleContent.webJs',
        ),
      );
      return null;
    }
    final scriptResult = result.result;
    final trimmed = scriptResult?.trim() ?? '';
    return (
      pageHtml: result.html,
      scriptResult: trimmed.isEmpty ? null : scriptResult,
    );
  }

  static bool _isHttpBaseUrl(String value) {
    final uri = Uri.tryParse(value.trim());
    if (uri == null) return false;
    final scheme = uri.scheme.toLowerCase();
    return (scheme == 'http' || scheme == 'https') && uri.host.isNotEmpty;
  }

  static final RegExp _webJsUrlLineSeparator = RegExp(r'\s+');

  /// 把 webJs 脚本返回值按「纯地址段」分类（不发起任何请求）。
  ///
  /// - [urlOnly]：整段只由单 token 行组成，且每行都是带 scheme 的绝对地址
  ///   （单条或逐行多条），说明返回的是地址列表而不是正文；
  /// - [httpUrls]：整段都是 http(s) 地址时按行序给出（[urlOnly] 为 true）；
  /// - [rejectedScheme]：出现非 http(s) 的地址 scheme（如 `javascript:` /
  ///   `file:` / `data:`）时记录首个 scheme（小写，不含地址本身），整段拒绝，
  ///   既不计入正文也不生成图片块。
  ///
  /// 含空白分隔的其它内容、相对地址或 HTML 片段时 [urlOnly] 为 false，
  /// 由调用方沿用原有文本语义。
  static ({bool urlOnly, List<String> httpUrls, String rejectedScheme})
  _classifyWebJsUrlLines(String text) {
    const notUrls = (urlOnly: false, httpUrls: <String>[], rejectedScheme: '');
    final lines = text
        .split('\n')
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList(growable: false);
    if (lines.isEmpty) return notUrls;
    final urls = <String>[];
    var rejectedScheme = '';
    for (final line in lines) {
      final tokens = line
          .split(_webJsUrlLineSeparator)
          .where((token) => token.isNotEmpty)
          .toList(growable: false);
      if (tokens.length != 1) return notUrls;
      final token = tokens.single;
      final uri = Uri.tryParse(token);
      final scheme = uri?.scheme.toLowerCase() ?? '';
      if (scheme.isEmpty) return notUrls;
      if (scheme != 'http' && scheme != 'https') {
        if (rejectedScheme.isEmpty) rejectedScheme = scheme;
        continue;
      }
      if (uri!.host.isEmpty) return notUrls;
      urls.add(token);
    }
    if (rejectedScheme.isNotEmpty) {
      // 混合非网络地址时整段拒绝：语义不明，且危险地址绝不进入正文/图片块。
      return (
        urlOnly: true,
        httpUrls: const <String>[],
        rejectedScheme: rejectedScheme,
      );
    }
    return (
      urlOnly: true,
      httpUrls: List<String>.unmodifiable(urls),
      rejectedScheme: '',
    );
  }

  /// 把平台渲染的脱敏错误码映射为结构化诊断（按错误码判别，不匹配文案）。
  static JsDiagnostic _webViewDiagnostic(
    SourceWebViewException error, {
    String ruleField = 'ruleContent.webJs',
  }) {
    final code = switch (error.code) {
      SourceWebViewErrorCode.timeout => RuleDiagnosticCode.timeout,
      SourceWebViewErrorCode.payloadTooLarge =>
        RuleDiagnosticCode.resourceLimit,
      SourceWebViewErrorCode.renderFailed ||
      SourceWebViewErrorCode.invalidResponse ||
      SourceWebViewErrorCode.invalidRequest => RuleDiagnosticCode.jsException,
      _ => RuleDiagnosticCode.capabilityUnsupported,
    };
    return JsDiagnostic(
      code: code,
      message: '网页渲染失败：${error.message}（${error.code}）',
      capability: 'webview',
      ruleField: ruleField,
    );
  }

  /// 章节图文块收尾：按 `replaceRegex` 清理文本块、丢弃空文本块、合并相邻
  /// 文本块；图片块原样保留（去重已在逐页构建时完成）。
  Future<List<ContentBlock>> _finalizeChapterBlocks(
    List<ContentBlock> blocks,
    String? replaceRegex, {
    required String phase,
    required RuleContext context,
  }) async {
    final pattern = replaceRegex?.trim() ?? '';
    final result = <ContentBlock>[];
    for (final block in blocks) {
      if (!block.isText) {
        result.add(block);
        continue;
      }
      // 块文本在 buildPageContentBlocks / _normalizeBlockText 里已单次规范化
      // （JSON 字符串转义与 `\uXXXX`）；这里不再重复解码：`decodeJsonStringEscapes`
      // 非幂等，`\\n` 二次解码会从字面 `\n` 变成真换行。
      var text = block.text;
      if (pattern.isNotEmpty) {
        text = await _applyReplaceRegex(
          text,
          replaceRegex!,
          phase: phase,
          field: 'ruleContent.replaceRegex',
          context: context,
        );
      }
      text = text.trim();
      if (text.isEmpty) continue;
      if (result.isNotEmpty && result.last.isText) {
        result[result.length - 1] = ContentBlock(
          type: ContentBlock.typeText,
          text: '${result.last.text}\n$text',
        );
      } else {
        result.add(ContentBlock(type: ContentBlock.typeText, text: text));
      }
    }
    return List<ContentBlock>.unmodifiable(result);
  }

  /// 将 `ruleContent.imageStyle` 解析为结构化显示模式（**语义待验证**：
  /// 规范仅列出字段名，未展开取值定义；假设为单个风格标识）。
  static ContentImageStyle? parseContentImageStyle(String? raw) {
    final trimmed = raw?.trim() ?? '';
    if (trimmed.isEmpty) return null;
    final token = trimmed.split(RegExp(r'[\s,;]+')).first.toUpperCase();
    final mode = switch (token) {
      'FULL' => ContentImageMode.full,
      'TEXT' => ContentImageMode.text,
      'NONE' || 'HIDDEN' || 'OFF' => ContentImageMode.hidden,
      _ => ContentImageMode.unknown,
    };
    return ContentImageStyle(raw: trimmed, mode: mode);
  }

  // ---------------------------------------------------------------------------
  // 段评（review）
  // ---------------------------------------------------------------------------

  /// 抓取 [reviewUrl] 并按 `ruleReview` 解析段评列表。
  ///
  /// 语义假设（**语义待验证**，规范只列出 `ruleReview` 字段名）：整页作为
  /// 评论集合容器，`contentRule` 以 `all` 模式提取全部评论文本，`avatarRule`
  /// 与 `postTimeRule` 同样以 `all` 模式提取并按出现顺序与评论文本逐条配对。
  /// 未展开语义的 `summary*` / `reviewDetail*` / `detail*` / `reply*` 系列
  /// 以及 JS 类字段不执行，按字段给出 [RuleDiagnosticCode.capabilityUnsupported]
  /// 诊断；写操作 URL 字段（投票、发布、引用、删除）只保留在配置模型中，
  /// 本读取入口不发起写请求。
  Future<ReviewResult> review(BookSource source, String reviewUrl) async {
    const phase = 'review';
    final rule = source.ruleReview;
    final diagnostics = <JsDiagnostic>[];
    if (!rule.enabled) {
      // 书源明确关闭段评：不静默跳过，返回可判别原因与诊断。
      diagnostics.add(
        const JsDiagnostic(
          code: RuleDiagnosticCode.noMatch,
          message: '书源已关闭段评（ruleReview.enabled=false），未抓取段评页',
          ruleField: 'ruleReview.enabled',
        ),
      );
      return ReviewResult(diagnostics: diagnostics, skipped: true);
    }
    if (reviewUrl.trim().isEmpty) {
      throw _ruleMissing(phase: phase, message: '缺少段评 URL', field: 'reviewUrl');
    }
    if (rule.contentRule == null || rule.contentRule!.trim().isEmpty) {
      throw _ruleMissing(
        phase: phase,
        message: '缺少规则字段 ruleReview.contentRule',
        field: 'ruleReview.contentRule',
      );
    }
    _collectReviewUnsupportedDiagnostics(rule, diagnostics);
    final response = await _fetch(phase: phase, url: reviewUrl, source: source);
    final pageUrl = _pageUrl(response, reviewUrl);
    final context = _sourceContext(source: source, pageUrl: pageUrl);
    final contentResponse = await _eval(
      phase: phase,
      field: 'ruleReview.contentRule',
      rule: rule.contentRule,
      content: response.body,
      context: context,
      mode: RuleResultMode.all,
    );
    final contents = contentResponse.values
        .map((v) => v.trim())
        .where((v) => v.isNotEmpty)
        .toList(growable: false);
    if (contents.isEmpty) {
      throw _responseException(
        contentResponse,
        phase: phase,
        field: 'ruleReview.contentRule',
        noMatchMessage: '段评规则未匹配到任何评论内容',
        rule: rule.contentRule,
        url: pageUrl,
      );
    }
    final avatarResponse = await _evalOptional(
      phase: phase,
      field: 'ruleReview.avatarRule',
      rule: rule.avatarRule,
      content: response.body,
      context: context,
      mode: RuleResultMode.all,
    );
    final postTimeResponse = await _evalOptional(
      phase: phase,
      field: 'ruleReview.postTimeRule',
      rule: rule.postTimeRule,
      content: response.body,
      context: context,
      mode: RuleResultMode.all,
    );
    final avatars = avatarResponse.values.map((v) => v.trim()).toList();
    final postTimes = postTimeResponse.values.map((v) => v.trim()).toList();
    final items = <ReviewItem>[];
    for (var i = 0; i < contents.length; i++) {
      final avatarRaw = i < avatars.length ? avatars[i] : '';
      final postTime = i < postTimes.length ? postTimes[i] : '';
      items.add(
        ReviewItem(
          content: contents[i],
          avatarUrl: avatarRaw.isEmpty ? '' : resolveUrl(pageUrl, avatarRaw),
          postTime: postTime,
        ),
      );
    }
    return ReviewResult(
      items: items,
      pages: <String>[pageUrl],
      diagnostics: diagnostics,
    );
  }

  /// 正文批量规则的有效上限：`maxBatchSize` 缺省或越界时收敛到
  /// `[1, ContentRule.maxBatchSizeLimit]`。
  static int effectiveMaxBatchSize(ContentRule rule) {
    final raw = rule.maxBatchSize;
    if (raw == null) return ContentRule.maxBatchSizeLimit;
    if (raw < 1) return 1;
    if (raw > ContentRule.maxBatchSizeLimit) {
      return ContentRule.maxBatchSizeLimit;
    }
    return raw;
  }

  // ---------------------------------------------------------------------------
  // 内部实现
  // ---------------------------------------------------------------------------

  /// 使用期诊断埋点：对单个阶段计时，并在成功 / 空结果 / 失败时写入一条
  /// 阶段诊断记录。
  ///
  /// 仅当 [SourceDiagnosticContext.current] 存在时记录；上下文缺省时直接执行
  /// 原动作，零行为变化。任何采集异常（含构造解析摘要或存储失败）都被吞掉，
  /// 绝不影响解析结果与异常传播；解析摘要只携带受控字段短名、计数、状态与
  /// 白名单错误码，不写规则原文、正文、Cookie 或原始异常文本。
  Future<T> _diagnoseStage<T>({
    required String stage,
    required Future<T> Function() action,
    required (SourceDiagnosticStatus, SourceDiagnosticParse) Function(T value)
        onValue,
  }) async {
    final ctx = SourceDiagnosticContext.current;
    if (ctx == null) return action();
    final stopwatch = Stopwatch()..start();
    try {
      final value = await action();
      stopwatch.stop();
      _guardRecord(() {
        final (status, parse) = onValue(value);
        ctx.recordStage(
          stage: stage,
          status: status,
          durationMs: stopwatch.elapsedMilliseconds,
          parse: parse,
        );
      });
      return value;
    } on ParserException catch (error) {
      stopwatch.stop();
      _guardRecord(() {
        ctx.recordStage(
          stage: stage,
          status: SourceDiagnosticStatus.failure,
          durationMs: stopwatch.elapsedMilliseconds,
          parse: _failureDiagnosticParse(error),
        );
      });
      rethrow;
    }
  }

  /// 吞掉诊断采集过程的任何异常，保证解析主流程行为不变。
  static void _guardRecord(void Function() body) {
    try {
      body();
    } catch (_) {
      // 诊断采集失败不影响解析结果。
    }
  }

  /// 失败阶段的解析摘要：错误码优先取结构化诊断码，否则回落到
  /// [ParserErrorKind]，均经白名单校验后写入；安全文案只由错误码 / 原因码
  /// 映射得到，不携带原始异常文本。
  static SourceDiagnosticParse _failureDiagnosticParse(ParserException error) {
    final diagnostic = error.diagnostic;
    final errorCode = SourceDiagnosticSanitizer.sanitizeErrorCode(
      diagnostic?.code ?? error.kind.name,
    );
    final reasonCode = SourceDiagnosticSanitizer.sanitizeReasonCode(
      diagnostic?.reasonCode,
    );
    return SourceDiagnosticParse(
      field: SourceDiagnosticSanitizer.sanitizeField(
        _shortDiagnosticField(error.field),
      ),
      outcome: error.outcome.name,
      errorCode: errorCode,
      reasonCode: reasonCode,
      safeMessage: SourceDiagnosticSanitizer.safeMessage(
        errorCode,
        reasonCode: reasonCode,
      ),
    );
  }

  /// 解析层字段路径（如 `ruleToc.chapterList`）只取末段短名，再交给白名单校验。
  static String? _shortDiagnosticField(String? field) {
    if (field == null) return null;
    final segments = field.split('.');
    return segments.isEmpty ? null : segments.last;
  }

  /// 记录单个解析阶段的开始、真实匹配数量或失败错误码。
  ///
  /// `stage` 取阶段名、`field` 取受控规则字段路径；只记录数量与受控错误码，
  /// 不记录规则原文、结果内容、标题、地址或凭据，也不吞异常或改变解析行为。
  ///
  /// 日志里的字段名与诊断码都经过白名单校验：`ParserException` 上的
  /// `field` / `diagnostic.code` 可能来自动态键（如 `ruleReview.$key`），
  /// 未验证的值不得写入日志，一律替换为固定安全归类（[RuleOutcome]），
  /// 且不对异常做任何 `toString()`；异常仍原样上抛。
  static Future<T> _traceStage<T>({
    required String stage,
    required String field,
    required int Function(T value) countOf,
    required Future<T> Function() action,
  }) async {
    final stageField = _traceField(field);
    SourceOperationLog.mark(stage, field: stageField);
    try {
      final value = await action();
      SourceOperationLog.mark(stage, field: stageField, count: countOf(value));
      return value;
    } on ParserException catch (error) {
      final rawField = error.field;
      SourceOperationLog.mark(
        stage,
        code: _traceCode(error),
        // 异常字段只有通过同一白名单 / 固定形态校验时才记录，
        // 否则回落到受控调用字段，绝不透传任意字符串。
        field: _isKnownTraceField(rawField) ? rawField!.trim() : stageField,
        count: error.outcome == RuleOutcome.noMatch ? 0 : null,
        error: error,
      );
      rethrow;
    }
  }

  /// 诊断日志允许出现的已知诊断码：只取 [RuleDiagnosticCode] 的固定枚举值。
  static const Set<String> _knownTraceCodes = <String>{
    RuleDiagnosticCode.capabilityUnsupported,
    RuleDiagnosticCode.classUnsupported,
    RuleDiagnosticCode.memberUnsupported,
    RuleDiagnosticCode.overloadNotFound,
    RuleDiagnosticCode.permissionDenied,
    RuleDiagnosticCode.jsException,
    RuleDiagnosticCode.http,
    RuleDiagnosticCode.riskControl,
    RuleDiagnosticCode.crypto,
    RuleDiagnosticCode.storage,
    RuleDiagnosticCode.resourceLimit,
    RuleDiagnosticCode.timeout,
    RuleDiagnosticCode.budgetExceeded,
    RuleDiagnosticCode.hostTimeout,
    RuleDiagnosticCode.cancelled,
    RuleDiagnosticCode.ruleMissing,
    RuleDiagnosticCode.noMatch,
  };

  /// 诊断日志允许出现的已知规则字段名：受控调用字段与常用规则字段。
  static const Set<String> _knownTraceFields = <String>{
    'bookUrl',
    'chapterUrl',
    'tocUrl',
    'exploreUrl.url',
    'header',
    'bodyJs',
    'webView',
    'concurrentRate',
    'ruleSearch.bookList',
    'ruleExplore.bookList',
    'ruleBookInfo.name',
    'ruleBookInfo.init',
    'ruleToc.chapterList',
    'ruleContent.content',
    'ruleContent.contentBatch',
    'ruleContent.replaceRegex',
    'ruleContent.webJs',
    'ruleReview.enabled',
  };

  /// 未知诊断码的固定安全归类。
  static const String _unknownTraceCode = 'E_UNKNOWN';

  /// 未知规则字段的固定安全归类。
  static const String _unknownTraceField = '规则字段';

  /// 静态规则模型的已知字段键，按 `rule<分组>` 分组枚举。字段清单与
  /// `core/models/rules.dart` 的固定 schema 一一对应（[BookListRule] 由
  /// `ruleSearch` / `ruleExplore` 共用）。不在集合内的键一律视为未知。
  static const Map<String, Set<String>> _traceRuleFieldsByGroup =
      <String, Set<String>>{
        'ruleSearch': <String>{
          'checkKeyWord',
          'bookList',
          'name',
          'author',
          'intro',
          'kind',
          'lastChapter',
          'updateTime',
          'bookUrl',
          'coverUrl',
          'wordCount',
        },
        'ruleExplore': <String>{
          'checkKeyWord',
          'bookList',
          'name',
          'author',
          'intro',
          'kind',
          'lastChapter',
          'updateTime',
          'bookUrl',
          'coverUrl',
          'wordCount',
        },
        'ruleBookInfo': <String>{
          'init',
          'name',
          'author',
          'intro',
          'status',
          'kind',
          'lastChapter',
          'updateTime',
          'coverUrl',
          'tocUrl',
          'wordCount',
          'canReName',
          'downloadUrls',
        },
        'ruleToc': <String>{
          'preUpdateJs',
          'chapterList',
          'chapterName',
          'chapterUrl',
          'formatJs',
          'isVolume',
          'isVip',
          'isPay',
          'updateTime',
          'nextTocUrl',
        },
        'ruleContent': <String>{
          'content',
          'subContent',
          'title',
          'nextContentUrl',
          'webJs',
          'sourceRegex',
          'replaceRegex',
          'imageStyle',
          'imageDecode',
          'payAction',
          'callBackJs',
          'contentBatch',
          'maxBatchSize',
        },
        'ruleReview': <String>{
          'reviewUrl',
          'avatarRule',
          'contentRule',
          'postTimeRule',
          'reviewQuoteUrl',
          'voteUpUrl',
          'voteDownUrl',
          'postReviewUrl',
          'postQuoteUrl',
          'deleteUrl',
          'enabled',
        },
      };

  /// 诊断日志允许出现的完整字段白名单：固定短名（URL / 请求选项）、
  /// [_knownTraceFields] 已收录的字段，以及按静态模型枚举的全部
  /// `rule<分组>.<字段>` 全限定键。
  ///
  /// 只做精确匹配，没有任何后缀通配；任何脚本片段、引号、括号、空白或
  /// 其它任意字符串都无法命中，因此不会进入可复制的日志行。
  static final Set<String> _traceFieldAllowlist = <String>{
    ..._knownTraceFields,
    'searchUrl',
    'exploreUrl',
    'bookUrl',
    'tocUrl',
    'chapterUrl',
    'reviewUrl',
    'header',
    'bodyJs',
    'webView',
    'concurrentRate',
    for (final entry in _traceRuleFieldsByGroup.entries)
      for (final field in entry.value) '${entry.key}.$field',
  };

  /// 字段名是否属于已知固定字段（精确白名单或固定形态）。
  static bool _isKnownTraceField(String? raw) {
    if (raw == null) return false;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return false;
    return _traceFieldAllowlist.contains(trimmed);
  }

  /// 只记录已知诊断码；未知码归类，绝不透传任意字符串。
  static String _traceCode(ParserException error) {
    final code = error.diagnostic?.code;
    if (code != null && _knownTraceCodes.contains(code)) return code;
    return _unknownTraceCode;
  }

  /// 只记录已知规则字段名；未知字段名归类，绝不透传任意字符串。
  static String _traceField(String? raw) =>
      _isKnownTraceField(raw) ? raw!.trim() : _unknownTraceField;

  /// 诊断字段名（`ruleField` / `capability`）的固定安全形态：
  /// 只放行字段白名单（[_traceFieldAllowlist]）内的已知键。
  ///
  /// 来源可以是书源 JSON 的动态键（如 `ruleReview.<任意键>`），因此含脚本
  /// 片段、标点、空白或注入文本的键一律归类为 [fallback]，绝不原样外泄。
  /// 把动态规则字段名收敛为固定安全标签，正常固定键保持原样。
  static String _safeRuleField(String? raw, {String fallback = '规则字段'}) {
    final trimmed = raw?.trim() ?? '';
    if (trimmed.isEmpty) return fallback;
    return _isKnownTraceField(trimmed) ? trimmed : fallback;
  }

  Future<({SourceRequest request, String? bodyJs, bool webView})>
  _buildRequest({
    required String phase,
    required String url,
    required BookSource source,
  }) async {
    final split = splitUrlOptions(url, phase: phase);
    assertNoUnsupportedUrlTemplates(split.url, phase: phase);
    final options = parseUrlRequestOptions(
      split.options,
      phase: phase,
      url: split.url,
    );
    final bodyJs = _readBodyJsOption(
      split.options,
      phase: phase,
      url: split.url,
    );
    final headers = mergeRequestHeaders(
      sourceHeaders: await _resolveSourceHeaders(
        raw: source.header,
        phase: phase,
        url: split.url,
        source: source,
      ),
      requestHeaders: options.headers,
    );
    return (
      request: SourceRequest(
        url: split.url,
        method: options.method ?? SourceRequest.defaultMethod,
        headers: headers,
        body: options.body,
        charset: options.charset,
        timeout: options.timeout ?? SourceRequest.defaultTimeout,
        followRedirects:
            options.followRedirects ?? SourceRequest.defaultFollowRedirects,
        proxy: options.proxy,
        dnsIp: options.dnsIp,
        enabledCookieJar: source.enabledCookieJar,
      ),
      bodyJs: bodyJs,
      webView: options.webView ?? false,
    );
  }

  /// 从 URL 尾随选项的原始 map 中读取 `bodyJs`（响应体二次处理脚本）。
  ///
  /// 官方 `UrlOption` 把空白 `bodyJs` 归一化为 null，因此空字符串或纯空白
  /// 按未配置处理，不报错也不执行脚本；非字符串值仍按 invalidFormat 报错。
  static String? _readBodyJsOption(
    Map<String, dynamic> rawOptions, {
    required String phase,
    required String url,
  }) {
    if (!rawOptions.containsKey('bodyJs')) return null;
    final value = rawOptions['bodyJs'];
    if (value is! String) {
      throw ParserException(
        kind: ParserErrorKind.invalidFormat,
        phase: phase,
        message: 'URL 选项 bodyJs 必须是字符串',
        field: 'bodyJs',
        url: url,
      );
    }
    if (value.trim().isEmpty) return null;
    return value;
  }

  /// 解析书源 `header`：普通 JSON 文本走 [parseSourceHeaders]；
  /// `@js:` / `<js>` 脚本先经 [jsEvaluator] 求值，再把结果按 JSON 对象解析。
  Future<Map<String, String>> _resolveSourceHeaders({
    required String? raw,
    required String phase,
    required String url,
    required BookSource source,
  }) async {
    final text = raw?.trim() ?? '';
    if (!text.startsWith('@js:') && !text.startsWith('<js>')) {
      return parseSourceHeaders(raw, phase: phase);
    }
    final script = _extractHeaderJsScript(text);
    final evaluator = jsEvaluator;
    if (evaluator == null) {
      throw ParserException.fromDiagnostic(
        diagnostic: const JsDiagnostic(
          code: RuleDiagnosticCode.capabilityUnsupported,
          message: '[js] 当前未接入 JS 引擎，header @js 暂不支持',
          capability: 'js',
          ruleField: 'header',
        ),
        phase: phase,
        field: 'header',
        rule: raw,
        url: url,
      );
    }
    final result = await evaluator.evaluate(
      script,
      context: _sourceContext(source: source, pageUrl: url),
    );
    for (final diagnostic in result.diagnostics) {
      if (!diagnostic.isError) continue;
      throw ParserException.fromDiagnostic(
        diagnostic: JsDiagnostic(
          code: diagnostic.code,
          message: diagnostic.message,
          capability: diagnostic.capability ?? 'js',
          className: diagnostic.className,
          member: diagnostic.member,
          ruleField: 'header',
          errorType: diagnostic.errorType,
          reasonCode: diagnostic.reasonCode,
          scriptLine: diagnostic.scriptLine,
          scriptCol: diagnostic.scriptCol,
          elapsedMs: diagnostic.elapsedMs,
          jsStack: diagnostic.jsStack,
        ),
        phase: phase,
        field: 'header',
        rule: raw,
        url: url,
      );
    }
    final values = result.values
        .map((v) => v.trim())
        .where((v) => v.isNotEmpty)
        .toList(growable: false);
    if (values.isEmpty) {
      throw ParserException(
        kind: ParserErrorKind.invalidFormat,
        phase: phase,
        message: '书源 header 的 JS 脚本未返回 JSON 对象',
        field: 'header',
        rule: raw,
        url: url,
      );
    }
    try {
      return parseSourceHeaders(values.first, phase: phase);
    } on ParserException catch (e) {
      throw ParserException(
        kind: e.kind,
        phase: e.phase,
        message: e.message,
        field: 'header',
        rule: raw,
        url: url,
        cause: e,
      );
    }
  }

  /// 从 `@js:` 前缀或 `<js>...</js>` 包裹的 header 文本中提取脚本。
  static String _extractHeaderJsScript(String text) {
    if (text.startsWith('@js:')) return text.substring(4).trim();
    final close = text.lastIndexOf('</js>');
    if (close > 0) return text.substring(4, close).trim();
    return text.substring(4).trim();
  }

  Future<SourceResponse> _fetch({
    required String phase,
    required String url,
    required BookSource source,
  }) async {
    final built = await _buildRequest(phase: phase, url: url, source: source);
    SourceOperationLog.mark('$phase 请求构建完成');
    final request = built.request;
    final SourceResponse response;
    try {
      response = await _sendRequest(
        phase: phase,
        request: request,
        source: source,
      );
    } on ParserException {
      rethrow;
    } catch (e) {
      throw ParserException.fromDiagnostic(
        diagnostic: JsDiagnostic(
          code: RuleDiagnosticCode.http,
          message: 'HTTP 请求异常: $e',
        ),
        phase: phase,
        url: request.url,
        cause: e,
      );
    }
    final finalUrl = _pageUrl(response, request.url);
    // 书源 `loginCheckJs`：在 HTTP 状态判定之前、bodyJs / webView 处理之前
    // 执行一次登录检查——非 2xx 响应（如 401 未登录页）同样交给脚本，
    // 脚本可以改写正文 / 状态码或换成 `java.connect` 的新响应；检查后再
    // 按回写后的状态码判定 HTTP 成功与否。脚本未注入、执行失败或信封
    // 非法时降级为原响应并产出固定诊断（[loginCheckFailedCode]），不静默。
    final loginCheck = await _applyLoginCheckJs(
      script: source.loginCheckJs,
      response: response,
      phase: phase,
      url: finalUrl,
      source: source,
    );
    if (source.loginCheckJs != null &&
        source.loginCheckJs!.trim().isNotEmpty) {
      SourceOperationLog.mark('$phase 登录检查');
    }
    final loginCheckDiagnostic = loginCheck.diagnostic;
    if (loginCheckDiagnostic != null) {
      SourceOperationLog.mark(
        '登录检查',
        code: loginCheckDiagnostic.code,
        field: 'loginCheckJs',
      );
    }
    var checkedResponse = loginCheck.response;
    var checkedUrl = _pageUrl(checkedResponse, request.url);
    // 挑战页（人机验证 / 反爬挑战）识别：在 `loginCheckJs` 处理之后、非 2xx
    // 判定之前插入。命中后按固定分支表决定「不弹窗直接拦截」或「弹窗验证 →
    // 回写 Cookie → 用同一 SourceRequest 只重发一次」；未命中时完全走原路径。
    if (detectChallenge(checkedResponse).isChallenge) {
      checkedResponse = await _recoverFromChallenge(
        phase: phase,
        request: request,
        source: source,
        response: checkedResponse,
        url: checkedUrl,
        loginCheckDiagnostic: loginCheckDiagnostic,
      );
      checkedUrl = _pageUrl(checkedResponse, request.url);
    }
    if (!checkedResponse.isSuccess) {
      // 只按 HTTP 状态码判定风控：403 / 429 归为风控诊断码，其它非 2xx
      // 保持 E_HTTP；不解析响应正文、不读自定义响应头，也不改变请求行为。
      final risk = RuleDiagnosticCode.isRiskControlStatus(
        checkedResponse.statusCode,
      );
      throw ParserException.fromDiagnostic(
        diagnostic: JsDiagnostic(
          code: risk ? RuleDiagnosticCode.riskControl : RuleDiagnosticCode.http,
          message: 'HTTP 状态码 ${checkedResponse.statusCode}',
          // 登录检查已降级时把固定失败码作为细分原因保留，便于排查
          // 「脚本没能修正未登录响应」与普通 HTTP 失败的区别；无登录检查
          // 原因时，风控状态记录风控原因码。
          reasonCode:
              loginCheckDiagnostic?.code ??
              (risk ? RuleDiagnosticCode.riskControlReason : null),
        ),
        phase: phase,
        url: checkedUrl,
        statusCode: checkedResponse.statusCode,
      );
    }
    final bodyJs = built.bodyJs;
    final SourceResponse httpResponse;
    if (bodyJs == null) {
      if (checkedResponse.body.trim().isEmpty) {
        throw ParserException.fromDiagnostic(
          diagnostic: const JsDiagnostic(
            code: RuleDiagnosticCode.noMatch,
            message: '响应正文为空',
          ),
          phase: phase,
          url: checkedUrl,
          statusCode: checkedResponse.statusCode,
        );
      }
      httpResponse = checkedResponse;
    } else {
      // 配置了 bodyJs 时即便原始响应 body 为空/空白也执行脚本，
      // 与官方 AnalyzeUrl 普通 HTTP 分支只判断 bodyJs != null 一致。
      final body = await _applyBodyJs(
        script: bodyJs,
        response: checkedResponse,
        phase: phase,
        url: checkedUrl,
        source: source,
      );
      SourceOperationLog.mark('$phase 响应脚本');
      httpResponse = SourceResponse(
        url: checkedResponse.url,
        statusCode: checkedResponse.statusCode,
        body: body,
        headers: checkedResponse.headers,
        setCookieHeaders: checkedResponse.setCookieHeaders,
        contentType: checkedResponse.contentType,
        charset: checkedResponse.charset,
        bodyBytes: checkedResponse.bodyBytes,
        duration: checkedResponse.duration,
      );
    }
    // URL 选项 `webView:true`：把本次传输层已获取的 HTML 交给平台离屏渲染，
    // 渲染后的 DOM 交后续规则解析（不另发请求）。`webView:false` 或未配置
    // 时原样返回，严格保留普通行为。
    if (!built.webView) return httpResponse;
    return _applyWebViewOption(
      response: httpResponse,
      phase: phase,
      requestUrl: request.url,
    );
  }

  /// 挑战页自动恢复闭环：弹窗等待人机验证 → 回写 Cookie → 用同一
  /// [SourceRequest] 只重发一次。
  ///
  /// 决策分支（决策完备，任一「不能自动」的路径都直接抛固定诊断，不弹窗、
  /// 不多发请求）：
  /// - `loginCheckDiagnostic != null`：登录检查脚本已降级，跳过自动验证，
  ///   避免「用户取消脚本弹窗 → 立刻再弹」；
  /// - 未注入 [browserAwaitHost] 或平台声明不支持：不弹窗；
  /// - 目标地址未通过同源 / 公网校验：不弹窗；
  /// - 否则弹窗等待验证并回写 Cookie，随后用同一 `SourceRequest` 重发一次；
  ///   第二次仍挑战或非 2xx 直接拦截，不进入第二次恢复。
  ///
  /// 所有失败路径都只抛 `E_RISK_CONTROL` +
  /// [RuleDiagnosticCode.riskControlChallengeReason] 的固定中文文案；
  /// `statusCode` 记首次响应的状态码；不携带 Cookie 值、响应正文或页面标题
  /// 原文。平台异常一律不外传原文；[SourceWebViewException] 也全部映射为
  /// `E_RISK_CONTROL`，绝不降级成 `E_CAPABILITY_UNSUPPORTED`。
  Future<SourceResponse> _recoverFromChallenge({
    required String phase,
    required SourceRequest request,
    required BookSource source,
    required SourceResponse response,
    required String url,
    required JsDiagnostic? loginCheckDiagnostic,
  }) async {
    final firstStatusCode = response.statusCode;

    if (loginCheckDiagnostic != null) {
      throw _challengeBlocked(
        phase: phase,
        url: url,
        statusCode: firstStatusCode,
        message: '站点要求人机验证，当前请求被拦截',
      );
    }
    final host = browserAwaitHost;
    if (host == null || !host.supportsBrowserAwait) {
      throw _challengeBlocked(
        phase: phase,
        url: url,
        statusCode: firstStatusCode,
        message: '当前平台暂不支持自动人机验证，请稍后重试',
      );
    }
    final sourceUri = Uri.tryParse(stripUrlOptions(source.bookSourceUrl));
    final target = sourceUri == null
        ? null
        : resolveBrowserAwaitUrl(raw: url, sourceUri: sourceUri);
    if (target == null || !isPublicBrowserAwaitHost(target)) {
      throw _challengeBlocked(
        phase: phase,
        url: url,
        statusCode: firstStatusCode,
        message: '当前平台暂不支持自动人机验证，请稍后重试',
      );
    }
    final store = cookieStore;
    final targetUrl = target.toString();
    final SourceBrowserAwaitResult awaitResult;
    try {
      awaitResult = await host.openBrowserAwait(
        SourceBrowserAwaitRequest(
          url: targetUrl,
          // 固定窗口标题，不携带挑战页标题原文。
          title: '人机验证',
          timeout: SourceWebViewLimits.maxTimeout,
          userAgent: pickAwaitUserAgent(request.headers),
          preloadCookieHeader: store?.getCookieHeader(targetUrl),
        ),
      );
    } on SourceWebViewException catch (error) {
      throw _challengeBlocked(
        phase: phase,
        url: url,
        statusCode: firstStatusCode,
        message: _challengeAwaitErrorMessage(error.code),
      );
    } catch (_) {
      // 平台原始异常文本一律不外传。
      throw _challengeBlocked(
        phase: phase,
        url: url,
        statusCode: firstStatusCode,
        message: '人机验证失败，书源请求被站点拦截',
      );
    }
    final cookieHeader = awaitResult.cookieHeader;
    if (store != null && cookieHeader != null && cookieHeader.trim().isNotEmpty) {
      // Cookie 值不回传脚本、不进日志，只写入 CookieStore。
      store.saveFromResponse(
        targetUrl,
        browserAwaitCookieLines(cookieHeader, target),
      );
    }
    await Future<void>.delayed(challengeRetryDelay);
    // 用同一 `SourceRequest`（_buildRequest 结果）重发一次：不重新
    // _buildRequest、限速器照常，且只有这一次重发。
    final SourceResponse retried;
    try {
      retried = await _sendRequest(
        phase: phase,
        request: request,
        source: source,
      );
    } on ParserException {
      rethrow;
    } catch (e) {
      throw ParserException.fromDiagnostic(
        diagnostic: JsDiagnostic(
          code: RuleDiagnosticCode.http,
          message: 'HTTP 请求异常: $e',
        ),
        phase: phase,
        url: request.url,
        cause: e,
      );
    }
    // 第二次仍挑战或非 2xx：固定文案拦截，不再次进入恢复，绝不循环。
    if (detectChallenge(retried).isChallenge || !retried.isSuccess) {
      throw _challengeBlocked(
        phase: phase,
        url: _pageUrl(retried, request.url),
        statusCode: firstStatusCode,
        message: '完成人机验证后仍被站点拦截',
      );
    }
    return retried;
  }

  /// 构造挑战页拦截的固定诊断异常（`E_RISK_CONTROL` + `challenge`）。
  ///
  /// 只携带固定中文文案与首次响应状态码，不包含 Cookie 值、响应正文或标题原文。
  static ParserException _challengeBlocked({
    required String phase,
    required String url,
    required int statusCode,
    required String message,
  }) {
    return ParserException.fromDiagnostic(
      diagnostic: JsDiagnostic(
        code: RuleDiagnosticCode.riskControl,
        message: message,
        reasonCode: RuleDiagnosticCode.riskControlChallengeReason,
      ),
      phase: phase,
      url: url,
      statusCode: statusCode,
    );
  }

  /// 把 [SourceWebViewException] 错误码映射为固定中文文案（按码判别，不匹配
  /// 平台文案）；所有错误码都保持 `E_RISK_CONTROL`，绝不降级为能力不支持。
  static String _challengeAwaitErrorMessage(String code) {
    switch (code) {
      case SourceWebViewErrorCode.browserCancelled:
        return '人机验证已取消，书源请求被站点拦截';
      case SourceWebViewErrorCode.browserTimeout:
      case SourceWebViewErrorCode.timeout:
        return '人机验证超时，请稍后重试';
      case SourceWebViewErrorCode.browserUnavailable:
      case SourceWebViewErrorCode.capabilityUnavailable:
        return '当前平台暂不支持自动人机验证，请稍后重试';
      default:
        return '人机验证失败，书源请求被站点拦截';
    }
  }

  /// 执行书源 `loginCheckJs`：在 HTTP 状态判定之前、bodyJs 之前运行一次
  /// 登录检查脚本，并把脚本对响应的修改回写到后续解析。
  ///
  /// 脚本以 Legado 形态拿到响应对象：全局 `result` 为 `{body, url}`，
  /// 并附带 `statusCode` / `headers`（公开白名单过滤后）/ `message`；脚本内的
  /// `result.body()` / `result.url()` / `result.headers()` 由
  /// [buildLoginCheckJsScript] 改写为属性访问，`result.code()` /
  /// `result.isSuccessful()` / `result.message()` 改写为状态码读取与辅助函数；
  /// 脚本可以用字符串返回替换正文，也可以把 `result` 换成新响应对象
  /// （如 `java.connect(url)` 的返回值）。
  /// 包裹脚本以 JSON 信封回传修改（见 [decodeLoginCheckJsOutcome]）。
  ///
  /// 未配置脚本时原样返回、不产生诊断；脚本合法执行且未修改响应
  /// （`kind: original`）同样不产生诊断。未注入 JS 引擎、脚本执行失败、
  /// 无结果或信封非法时一律降级返回原响应，并附一条固定诊断
  /// （[loginCheckFailedCode]），不静默、不中断解析；诊断文案为固定文本，
  /// 不含脚本、响应正文、URL 或凭据。
  Future<({SourceResponse response, JsDiagnostic? diagnostic})>
  _applyLoginCheckJs({
    required String? script,
    required SourceResponse response,
    required String phase,
    required String url,
    required BookSource source,
  }) async {
    if (script == null || script.trim().isEmpty) {
      return (response: response, diagnostic: null);
    }
    final evaluator = jsEvaluator;
    if (evaluator == null) {
      return (
        response: response,
        diagnostic: _loginCheckFailedDiagnostic(
          message: '[js] 当前未接入 JS 引擎，loginCheckJs 已跳过，沿用原响应',
        ),
      );
    }
    final JsEvaluationResult result;
    try {
      result = await evaluator.evaluate(
        buildLoginCheckJsScript(
          script: script,
          url: url,
          statusCode: response.statusCode,
          // 响应头与 `java.connect` 共用公开白名单：敏感头与自定义私有头
          // 不进入脚本可见的 `result.headers`。
          headers: JsSourceResponse.sanitizePublicHeaders(response.headers),
        ),
        content: response.body,
        context: _sourceContext(source: source, pageUrl: url),
      );
    } catch (_) {
      // 登录检查失败只降级，不中断解析，但必须留下固定诊断。
      return (
        response: response,
        diagnostic: _loginCheckFailedDiagnostic(
          message: 'loginCheckJs 执行失败，已沿用原响应',
        ),
      );
    }
    final outcome = decodeLoginCheckJsOutcome(result.values);
    if (outcome == null) {
      return (
        response: response,
        diagnostic: _loginCheckFailedDiagnostic(
          message: 'loginCheckJs 未产出合法结果信封，已沿用原响应',
        ),
      );
    }
    if (outcome.isEmpty) return (response: response, diagnostic: null);
    return (
      response: _loginCheckedResponse(response, outcome),
      diagnostic: null,
    );
  }

  /// `loginCheckJs` 降级时使用的固定诊断。
  ///
  /// 只携带固定错误码与固定文案：不含脚本原文、响应正文、URL 或凭据。
  static JsDiagnostic _loginCheckFailedDiagnostic({required String message}) {
    return JsDiagnostic(
      code: loginCheckFailedCode,
      message: message,
      capability: 'js',
      ruleField: 'loginCheckJs',
    );
  }

  /// 按 `loginCheckJs` 信封构造回写后的响应。
  ///
  /// 只替换信封给出的字段；`duration` 沿用原响应。
  /// 新响应不再携带原始响应字节与 `Set-Cookie` 行：正文已被脚本改写，
  /// 旧的二进制视图与 Cookie 行不再对应新正文。
  SourceResponse _loginCheckedResponse(
    SourceResponse response,
    LoginCheckJsOutcome outcome,
  ) {
    return SourceResponse(
      url: outcome.url ?? response.url,
      statusCode: outcome.statusCode ?? response.statusCode,
      body: outcome.body ?? response.body,
      headers: _mergeLoginCheckedHeaders(response.headers, outcome.headers),
      contentType: outcome.contentType ?? response.contentType,
      charset: outcome.charset ?? response.charset,
      duration: response.duration,
    );
  }

  /// 合并脚本回写的响应头。
  ///
  /// 脚本只能看到公开白名单响应头，因此回写时保留原响应中脚本不可见的
  /// 头（如 `set-cookie`、`authorization` 等凭据头），公开头以脚本结果为准。
  /// 脚本未回写响应头时原样沿用。
  Map<String, String> _mergeLoginCheckedHeaders(
    Map<String, String> original,
    Map<String, String>? rewritten,
  ) {
    if (rewritten == null) return original;
    final merged = <String, String>{};
    original.forEach((name, value) {
      if (!jsResponsePublicHeaderNames.contains(name.trim().toLowerCase())) {
        merged[name] = value;
      }
    });
    merged.addAll(rewritten);
    return merged;
  }

  /// 执行 URL 选项 `bodyJs`：在 HTTP 成功响应解码之后、交给规则解析之前，
  /// 以响应文本作为 JS 全局 `result` 执行脚本，取第一条字符串结果作为后续
  /// 解析用的响应体。请求本身的 body 不受影响。
  ///
  /// 与官方 `AnalyzeUrl` 普通 HTTP 分支一致：只要配置了非空 `bodyJs` 就调用
  /// `evalJS(bodyJs, response.body)` 并把返回值写回响应体，即使原始响应为空
  /// 或脚本返回空字符串也照常回填，由后续规则自行判定命中与否。
  /// 未注入求值器、脚本执行报错或未产出字符串结果时抛 [ParserException]。
  Future<String> _applyBodyJs({
    required String script,
    required SourceResponse response,
    required String phase,
    required String url,
    required BookSource source,
  }) async {
    final evaluator = jsEvaluator;
    if (evaluator == null) {
      throw ParserException.fromDiagnostic(
        diagnostic: const JsDiagnostic(
          code: RuleDiagnosticCode.capabilityUnsupported,
          message: '[js] 当前未接入 JS 引擎，bodyJs 暂不支持',
          capability: 'js',
          ruleField: 'bodyJs',
        ),
        phase: phase,
        field: 'bodyJs',
        rule: script,
        url: url,
      );
    }
    final JsEvaluationResult result;
    try {
      result = await evaluator.evaluate(
        script,
        content: response.body,
        context: _sourceContext(source: source, pageUrl: url),
      );
    } on ParserException {
      rethrow;
    } catch (e) {
      throw ParserException(
        kind: ParserErrorKind.ruleEvaluation,
        phase: phase,
        message: 'bodyJs 求值异常: $e',
        field: 'bodyJs',
        rule: script,
        url: url,
        cause: e,
      );
    }
    final diagnostic = _dominantDiagnostic(result.diagnostics);
    if (diagnostic != null) {
      throw ParserException.fromDiagnostic(
        diagnostic: JsDiagnostic(
          code: diagnostic.code,
          message: diagnostic.message,
          capability: diagnostic.capability ?? 'js',
          className: diagnostic.className,
          member: diagnostic.member,
          ruleField: 'bodyJs',
          errorType: diagnostic.errorType,
          reasonCode: diagnostic.reasonCode,
          scriptLine: diagnostic.scriptLine,
          scriptCol: diagnostic.scriptCol,
          elapsedMs: diagnostic.elapsedMs,
          jsStack: diagnostic.jsStack,
        ),
        phase: phase,
        field: 'bodyJs',
        rule: script,
        url: url,
      );
    }
    if (result.values.isEmpty) {
      throw ParserException.fromDiagnostic(
        diagnostic: const JsDiagnostic(
          code: RuleDiagnosticCode.noMatch,
          message: 'bodyJs 脚本未返回字符串结果',
          ruleField: 'bodyJs',
        ),
        phase: phase,
        field: 'bodyJs',
        rule: script,
        url: url,
      );
    }
    final body = result.values.first;
    // 脚本返回空字符串时同样作为响应体交给后续规则，不在此处报 emptyResult。
    return body;
  }

  /// 发送请求：注入 [rateLimiter] 时先按书源 `concurrentRate` 获取限速许可。
  ///
  /// 现有调用路径没有取消信号可传递（HTTP 客户端的取消不暴露为 signal），
  /// 因此只把请求超时作为等待许可的 `acquireTimeout`；等待被取消/超时的
  /// 异常会转换为带对应诊断的 [ParserException]。
  Future<SourceResponse> _sendRequest({
    required String phase,
    required SourceRequest request,
    required BookSource source,
  }) async {
    final limiter = rateLimiter;
    if (limiter == null) return httpClient.send(request);
    var acquired = false;
    final waitWatch = Stopwatch()..start();
    try {
      final response = await limiter.run<SourceResponse>(
        source.bookSourceUrl,
        source.concurrentRate,
        () {
          acquired = true;
          final waited = waitWatch.elapsedMilliseconds;
          if (waited > 200) {
            SourceOperationLog.mark('$phase 限速等待', count: waited);
          }
          return httpClient.send(request);
        },
        acquireTimeout: request.timeout,
      );
      return response;
    } on SourceRateCancelledException catch (e) {
      throw ParserException.fromDiagnostic(
        diagnostic: JsDiagnostic(
          code: RuleDiagnosticCode.cancelled,
          message: '等待书源限速许可被取消: ${e.message}',
          ruleField: 'concurrentRate',
        ),
        phase: phase,
        field: 'concurrentRate',
        url: request.url,
        cause: e,
      );
    } on TimeoutException catch (e) {
      if (acquired) rethrow;
      throw ParserException.fromDiagnostic(
        diagnostic: JsDiagnostic(
          code: RuleDiagnosticCode.timeout,
          message: '等待书源限速许可超时: ${e.message}',
          ruleField: 'concurrentRate',
        ),
        phase: phase,
        field: 'concurrentRate',
        url: request.url,
        cause: e,
      );
    }
  }

  /// 执行 URL 选项 `webView:true`：把现有传输层已获取的 HTML 交给平台
  /// [webView] 离屏渲染，返回渲染后的页面 DOM 供后续规则解析。
  ///
  /// 只复用本次 HTTP 响应 body，不另发第二个 HTTP 请求，也不执行额外脚本。
  /// 平台能力不可用、基准地址非 http(s)、渲染失败或平台异常都抛出带诊断的
  /// [ParserException]，不返回未渲染 HTML、不冒充渲染成功；诊断文案不含
  /// HTML、URL 或平台原始异常文本。
  Future<SourceResponse> _applyWebViewOption({
    required SourceResponse response,
    required String phase,
    required String requestUrl,
  }) async {
    final pageUrl = _pageUrl(response, requestUrl);
    final adapter = webView;
    if (adapter == null || !adapter.isSupported) {
      throw ParserException.fromDiagnostic(
        diagnostic: const JsDiagnostic(
          code: RuleDiagnosticCode.capabilityUnsupported,
          message:
              '网页渲染不可用：平台未提供 WebView 能力，URL 选项 webView=true '
              '无法执行（${SourceWebViewErrorCode.capabilityUnavailable}）',
          capability: 'webview',
          ruleField: 'webView',
        ),
        phase: phase,
        field: 'webView',
        url: pageUrl,
      );
    }
    if (!_isHttpBaseUrl(pageUrl)) {
      throw ParserException.fromDiagnostic(
        diagnostic: const JsDiagnostic(
          code: RuleDiagnosticCode.capabilityUnsupported,
          message:
              '网页渲染失败：页面基准地址不是 http(s)，无法作为渲染 baseUrl'
              '（${SourceWebViewErrorCode.invalidRequest}）',
          capability: 'webview',
          ruleField: 'webView',
        ),
        phase: phase,
        field: 'webView',
        url: pageUrl,
      );
    }
    final SourceWebViewResult result;
    try {
      result = await adapter.render(
        SourceWebViewRequest(html: response.body, baseUrl: pageUrl),
      );
    } on SourceWebViewException catch (error) {
      throw ParserException.fromDiagnostic(
        diagnostic: _webViewDiagnostic(error, ruleField: 'webView'),
        phase: phase,
        field: 'webView',
        url: pageUrl,
      );
    } catch (_) {
      throw ParserException.fromDiagnostic(
        diagnostic: const JsDiagnostic(
          code: RuleDiagnosticCode.capabilityUnsupported,
          message:
              '网页渲染失败：平台渲染异常'
              '（${SourceWebViewErrorCode.renderFailed}）',
          capability: 'webview',
          ruleField: 'webView',
        ),
        phase: phase,
        field: 'webView',
        url: pageUrl,
      );
    }
    return SourceResponse(
      url: response.url,
      statusCode: response.statusCode,
      body: result.html,
      headers: response.headers,
      setCookieHeaders: response.setCookieHeaders,
      contentType: response.contentType,
      charset: response.charset,
      bodyBytes: response.bodyBytes,
      duration: response.duration,
    );
  }

  String _pageUrl(SourceResponse response, String requestUrl) {
    final resolved = response.url.trim();
    return resolved.isEmpty ? stripUrlOptions(requestUrl) : resolved;
  }

  /// 书源 header 中允许进入 [RuleContext.sourceHeaders] 快照的公开配置项。
  ///
  /// Cookie / Authorization / Proxy-Authorization / Referer 等可能携带凭据
  /// 或会话信息的请求头不在白名单内，不写入规则求值上下文。
  static const Set<String> _publicSourceHeaderNames = <String>{
    'user-agent',
    'accept',
    'accept-language',
    'accept-encoding',
    'content-type',
    'content-language',
    'cache-control',
    'pragma',
  };

  /// 书源快照：`variable` 持久字段文本；未配置或空白时为 null。
  ///
  /// 该字段在 [BookSource] 中未被显式建模，作为未知字段原样保留在
  /// [BookSource.extra] 中，因此这里只读取真实持久字段，绝不使用单次规则
  /// 求值的临时 `variables`。
  String? _sourceVariableSnapshot(BookSource source) {
    final raw = source.extra['variable'];
    if (raw is String && raw.trim().isNotEmpty) return raw;
    return null;
  }

  /// 书源快照：内联库脚本 `jsLib`；未配置或纯空白时为 null。
  ///
  /// 只读取书源自身持久字段的原文，不 trim、不补默认值，也不使用其他
  /// 脚本字段（`mainJs` / `loginJs` 等）替代。
  String? _sourceJsLibSnapshot(BookSource source) {
    final raw = source.jsLib;
    if (raw != null && raw.trim().isNotEmpty) return raw;
    return null;
  }

  /// 书源快照：书源持久字段 `loginUrl`（登录地址 / 登录脚本文本）。
  ///
  /// 只读取书源自身持久字段的原文，不 trim、不补默认值，也不使用其他字段
  /// 替代；未配置或纯空白时为 null。
  String? _sourceLoginUrlSnapshot(BookSource source) {
    final raw = source.loginUrl;
    if (raw != null && raw.trim().isNotEmpty) return raw;
    return null;
  }

  /// 书源快照：书源名称（`bookSourceName`）；未配置或空白时为 null。
  ///
  /// 供 JS 规则按 Legado 语义读取 `source.getTag()`；只读取书源自身持久
  /// 字段的原文，不 trim、不补默认值，也不使用其它字段替代。
  String? _sourceNameSnapshot(BookSource source) {
    final raw = source.bookSourceName;
    if (raw.trim().isNotEmpty) return raw;
    return null;
  }

  /// 书级变量分区键：`<内部 sourceKey>|<bookUrl>`；无书籍或缺书地址时为 null。
  ///
  /// 供 JS 桥 `book.putVariable` / `book.variableMap` 定位当前书的分区：同一
  /// 书源下不同书各有分区，与书源级 `sourceKey` 分区互不替代。
  String? _bookKeySnapshot(BookSource source, Map<String, dynamic>? book) {
    final bookUrl = _snapshotText(book?['bookUrl']);
    if (bookUrl == null) return null;
    return '${source.sourceKey}|$bookUrl';
  }

  /// 书级变量快照：`book` 投影里的 `variable` JSON 文本。
  ///
  /// 书籍模型暂未持久 `variable` 列，投影缺失时为 null（读方回退到
  /// `JsBookVariableStore` 的覆盖分区）；真实空串由存储侧按空映射处理，
  /// 这里不 trim、不补默认值。
  String? _bookVariableSnapshot(Map<String, dynamic>? book) {
    final raw = book?['variable'];
    if (raw is String && raw.trim().isNotEmpty) return raw;
    return null;
  }

  /// 书源快照：`header` 中的公开请求头配置（见 [_publicSourceHeaderNames]）。
  ///
  /// `@js:` / `<js>` 形式的 header 需要求值，且已在请求阶段解析，这里不重复
  /// 求值也不引入新的失败路径；非法 JSON 同样降级为空映射。
  Map<String, String> _sourceHeaderSnapshot(String? raw) {
    final text = raw?.trim() ?? '';
    if (text.isEmpty) return const <String, String>{};
    if (text.startsWith('@js:') || text.startsWith('<js>')) {
      return const <String, String>{};
    }
    final Map<String, String> parsed;
    try {
      parsed = parseSourceHeaders(raw, phase: 'sourceSnapshot');
    } on Object {
      return const <String, String>{};
    }
    final filtered = <String, String>{};
    for (final entry in parsed.entries) {
      if (_publicSourceHeaderNames.contains(entry.key.toLowerCase())) {
        filtered[entry.key] = entry.value;
      }
    }
    if (filtered.isEmpty) return const <String, String>{};
    return Map<String, String>.unmodifiable(filtered);
  }

  /// 构造带书源快照的 [RuleContext]：页面地址仍为 [pageUrl]。
  ///
  /// `sourceKey` 必须是 [BookSource.sourceKey]（仓库内部唯一键），不能使用
  /// `bookSourceUrl`：同址异名书源的内部键各不相同，若用地址会让 `cache.*`
  /// 分区与 `sourceKey` 全局在兄弟书源之间串数据。真实地址仍通过 `sourceUrl`
  /// 传给 `source.getKey()` / `source.bookSourceUrl`，两者互不替代。
  RuleContext _sourceContext({
    required BookSource source,
    required String pageUrl,
    Map<String, dynamic>? book,
    Map<String, dynamic>? chapter,
    Map<String, Object?> variables = const <String, Object?>{},
    String? title,
    String? src,
    String? nextChapterUrl,
    List<Map<String, dynamic>> chapters = const <Map<String, dynamic>>[],
    bool fromBookInfo = false,
  }) => RuleContext(
    baseUrl: pageUrl,
    sourceKey: source.sourceKey,
    // 当前阶段变量（搜索 / 发现的 `key` / `page`）：JS 全局同名取值来源。
    variables: variables,
    sourceUrl: source.bookSourceUrl,
    sourceVariable: _sourceVariableSnapshot(source),
    sourceHeaders: _sourceHeaderSnapshot(source.header),
    // 书源级 Cookie 开关：桥接层据此决定是否保存响应 Set-Cookie。
    sourceEnabledCookieJar: source.enabledCookieJar,
    // 书源登录地址 / 登录脚本文本：JS 规则按 Legado 语义读取 source.loginUrl。
    sourceLoginUrl: _sourceLoginUrlSnapshot(source),
    // 书源名称：JS 规则按 Legado 语义读取 source.getTag()。
    sourceName: _sourceNameSnapshot(source),
    // 登录请求头 / 登录信息：书源模型无对应持久字段，快照为 null；求值器
    // 从登录态存储覆盖注入（source.getLoginHeader / getLoginInfo）。
    sourceLoginHeader: null,
    sourceLoginInfo: null,
    // 只读书籍 / 章节快照：由调用方从真实解析产物传入，缺省为 null，
    // 不按 URL 推导伪造。
    book: book,
    // 书级变量分区键与初始变量文本：由书桥投影推导，缺失为 null。
    bookKey: _bookKeySnapshot(source, book),
    bookVariable: _bookVariableSnapshot(book),
    chapter: chapter,
    // Legado 正文 / 目录隐式全局：只在当前阶段有真实数据时传值，缺失保持
    // null / 空列表（求值器注入空串 / 空数组），不按 URL 或字段名伪造。
    title: title,
    src: src,
    nextChapterUrl: nextChapterUrl,
    chapters: chapters,
    // 详情页规则上下文标记：供 JS 全局 `fromBookInfo` / `isFromBookInfo` 读取。
    fromBookInfo: fromBookInfo,
    // 当前书源内联库脚本 `jsLib`；未配置或空白时为 null。
    jsLib: _sourceJsLibSnapshot(source),
  );

  /// 从只读快照取非空字符串字段（如 `book.name` / `chapter.title`）。
  static String? _snapshotText(Object? raw) {
    if (raw is! String) return null;
    final trimmed = raw.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  Future<List<SearchBook>> _parseBookList({
    required BookSource source,
    required BookListRule rule,
    required String phase,
    required String fieldPrefix,
    required String pageUrl,
    required String body,
    required bool applyCheckKeyWord,
    Map<String, Object?> variables = const <String, Object?>{},
  }) async {
    SourceOperationLog.mark('$phase 书单解析 开始');
    final context = _sourceContext(
      source: source,
      pageUrl: pageUrl,
      variables: variables,
    );
    final listResponse = await _eval(
      phase: phase,
      field: '$fieldPrefix.bookList',
      rule: rule.bookList,
      content: body,
      context: context,
      mode: RuleResultMode.all,
    );
    final items = listResponse.values
        .where((v) => v.trim().isNotEmpty)
        .toList(growable: false);
    SourceOperationLog.mark('$phase 书单条目', count: items.length);
    if (items.isEmpty) {
      throw _responseException(
        listResponse,
        phase: phase,
        field: '$fieldPrefix.bookList',
        noMatchMessage: 'bookList 未匹配到任何条目',
        rule: rule.bookList,
        url: pageUrl,
      );
    }
    final books = <SearchBook>[];
    final itemContext = context.withRootElementAttributes(true);
    // 发现列表常混有分隔、导航等非书籍容器：条目字段「正常无匹配」时跳过该
    // 空项并继续解析后续真实条目；配置缺失、脚本错误、资源上限等仍直接透出。
    // 整页无有效条目时优先上报已取到书名的地址跳过诊断，否则以首条书名诊断
    // 失败，不伪造书名或地址。
    //
    // 每个条目处理完让出一次事件循环：整页数十条目的同步求值会把主 isolate
    // 连续占住数百毫秒，期间界面无法响应（网络请求期间也要求可操作）。
    ParserException? firstSkippedNameEntry;
    ParserException? firstSkippedBookUrlEntry;
    for (var i = 0; i < items.length; i++) {
      final item = items[i];
      final String name;
      try {
        name = await _itemField(
          rule.name,
          '$fieldPrefix.name',
          phase,
          item,
          itemContext,
          pageUrl,
          i,
        );
      } on ParserException catch (error) {
        if (phase != 'explore' || error.outcome != RuleOutcome.noMatch) rethrow;
        // 发现列表可能混有分隔等非书籍元素。整页无书名时保留首条错误。
        firstSkippedNameEntry ??= error;
        await Future<void>.delayed(Duration.zero);
        continue;
      }
      final author = await _scalar(
        rule.author,
        '$fieldPrefix.author',
        phase,
        item,
        itemContext,
      );
      final intro = await _scalar(
        rule.intro,
        '$fieldPrefix.intro',
        phase,
        item,
        itemContext,
      );
      final kind = await _scalar(
        rule.kind,
        '$fieldPrefix.kind',
        phase,
        item,
        itemContext,
      );
      final lastChapter = await _scalar(
        rule.lastChapter,
        '$fieldPrefix.lastChapter',
        phase,
        item,
        itemContext,
      );
      final updateTime = await _scalar(
        rule.updateTime,
        '$fieldPrefix.updateTime',
        phase,
        item,
        itemContext,
      );
      final String bookUrlRaw;
      try {
        bookUrlRaw = await _itemField(
          rule.bookUrl,
          '$fieldPrefix.bookUrl',
          phase,
          item,
          itemContext,
          pageUrl,
          i,
        );
      } on ParserException catch (error) {
        // 有书名却取不到地址的空项同样跳过；整页无有效条目时优先上报本项
        // 诊断，否则回落到首条书名诊断，不伪造地址。
        if (phase != 'explore' || error.outcome != RuleOutcome.noMatch) rethrow;
        firstSkippedBookUrlEntry ??= error;
        await Future<void>.delayed(Duration.zero);
        continue;
      }
      final coverRaw = await _scalar(
        rule.coverUrl,
        '$fieldPrefix.coverUrl',
        phase,
        item,
        itemContext,
      );
      final wordCount = await _scalar(
        rule.wordCount,
        '$fieldPrefix.wordCount',
        phase,
        item,
        itemContext,
      );
      books.add(
        SearchBook(
          name: name,
          author: author,
          bookUrl: resolveUrl(pageUrl, bookUrlRaw),
          intro: intro,
          kind: kind,
          lastChapter: lastChapter,
          updateTime: updateTime,
          coverUrl: coverRaw.isEmpty ? '' : resolveUrl(pageUrl, coverRaw),
          wordCount: wordCount,
          origin: source.sourceKey,
          originName: source.bookSourceName,
        ),
      );
      await Future<void>.delayed(Duration.zero);
    }
    SourceOperationLog.mark('$phase 字段解析', count: books.length);
    if (books.isEmpty) {
      final skippedEntry = firstSkippedBookUrlEntry ?? firstSkippedNameEntry;
      if (skippedEntry != null) throw skippedEntry;
    }
    final checkKeyWord = rule.checkKeyWord?.trim() ?? '';
    if (applyCheckKeyWord && checkKeyWord.isNotEmpty) {
      final matched = books
          .where(
            (b) =>
                b.name.contains(checkKeyWord) ||
                b.author.contains(checkKeyWord),
          )
          .toList(growable: false);
      if (matched.isEmpty) {
        throw _diagnosticException(
          diagnostics: const <JsDiagnostic>[],
          hasValues: false,
          phase: phase,
          field: '$fieldPrefix.checkKeyWord',
          noMatchMessage: '搜索结果未通过 checkKeyWord 校验: $checkKeyWord',
          rule: rule.checkKeyWord,
          url: pageUrl,
        );
      }
      return matched;
    }
    return books;
  }

  Future<List<String>> _tocItems(
    TocRule rule,
    String phase,
    String body,
    String pageUrl,
    RuleContext context,
  ) async {
    if (rule.chapterList == null || rule.chapterList!.trim().isEmpty) {
      // 未配置 chapterList 时整页作为唯一章节容器（Legado 兼容行为）。
      return <String>[body];
    }
    final response = await _eval(
      phase: phase,
      field: 'ruleToc.chapterList',
      rule: rule.chapterList,
      content: body,
      context: context,
      mode: RuleResultMode.all,
    );
    final items = response.values
        .where((v) => v.trim().isNotEmpty)
        .toList(growable: false);
    if (items.isEmpty) {
      throw _responseException(
        response,
        phase: phase,
        field: 'ruleToc.chapterList',
        noMatchMessage: 'chapterList 未匹配到任何章节',
        rule: rule.chapterList,
        url: pageUrl,
      );
    }
    return items;
  }

  Future<({List<String> values, String text, List<JsDiagnostic> diagnostics})>
  _extractContent(
    ContentRule rule,
    String contentRule,
    String phase,
    String body,
    String pageUrl,
    RuleContext context, {
    bool allowLiteralImageArray = false,
  }) async {
    // 图片源的 `@js:` 正文规则若静态识别出「按字面量键读页面内联 JSON
    // 字符串数组、并拼 <img> 输出」的明确意图，则改用受限字面量数组提取：
    // 不执行脚本，也不把页面其它脚本里的图片当正文。
    final literalImageArrayRule = allowLiteralImageArray
        ? LiteralImageArrayRule.tryParse(contentRule)
        : null;
    if (literalImageArrayRule != null) {
      final extraction = literalImageArrayRule.extract(body);
      final diagnostics = <JsDiagnostic>[];
      if (extraction.error.isNotEmpty) {
        diagnostics.add(
          JsDiagnostic(
            code: extraction.limitExceeded
                ? RuleDiagnosticCode.resourceLimit
                : RuleDiagnosticCode.noMatch,
            message: extraction.error,
            ruleField: 'ruleContent.content',
          ),
        );
      } else if (extraction.rejected > 0) {
        diagnostics.add(
          JsDiagnostic(
            code: RuleDiagnosticCode.noMatch,
            message: '字面量图片数组丢弃了 ${extraction.rejected} 条非法条目',
            ruleField: 'ruleContent.content',
          ),
        );
      }
      return (
        values: extraction.values,
        text: extraction.values.join('\n'),
        diagnostics: diagnostics,
      );
    }
    final primary = await _eval(
      phase: phase,
      field: 'ruleContent.content',
      rule: contentRule,
      content: body,
      context: context,
      mode: RuleResultMode.all,
    );
    var values = primary.values
        .map((v) => v.trim())
        .where((v) => v.isNotEmpty)
        .toList(growable: false);
    final diagnostics = <JsDiagnostic>[...primary.diagnostics];
    if (values.isEmpty &&
        rule.contentBatch != null &&
        rule.contentBatch!.trim().isNotEmpty) {
      final batch = await _eval(
        phase: phase,
        field: 'ruleContent.contentBatch',
        rule: rule.contentBatch,
        content: body,
        context: context,
        mode: RuleResultMode.all,
      );
      diagnostics.addAll(batch.diagnostics);
      final batchValues = batch.values
          .map((v) => v.trim())
          .where((v) => v.isNotEmpty)
          .toList(growable: false);
      final maxBatch = effectiveMaxBatchSize(rule);
      values = batchValues.length > maxBatch
          ? batchValues.sublist(0, maxBatch)
          : batchValues;
    }
    return (values: values, text: values.join('\n'), diagnostics: diagnostics);
  }

  /// 单页正文文本规范化：内联 JSON 片段提取 + 转义解码 + HTML 清洗，
  /// 规则统一收敛在 [normalizeBodyText]（与图文块文本、旧缓存兜底共用）。
  static String _formatContentHtml(String text) => normalizeBodyText(text);

  /// 是否含 `<img` 标签（大小写不敏感；`<image` 等标签名不同的不算）。
  static final RegExp _imageTagPattern = RegExp(
    r'<img\b',
    caseSensitive: false,
  );

  static bool _hasImageTag(String value) => _imageTagPattern.hasMatch(value);

  /// 执行 `ruleContent.replaceRegex`（Legado `ContentRule.replaceRegex`）。
  ///
  /// 复用 [RegexRule.applyReplaceRule]：支持 `@js:` / `<js>...</js>`、
  /// `##pattern##replacement`、`##pattern##`、`/pattern/flags` 与裸正则。
  /// 脚本以当前正文为 JS 全局 `result`，返回的字符串即替换后的正文；
  /// 未注入求值器、脚本执行失败（含产出错误诊断）或结果不可用时保留原文
  /// （`degraded`），不吞掉正文。非 JS 形态的非法正则仍按既有
  /// `invalidFormat` 诊断报错（[ReplaceRegexResult.error]）。
  Future<String> _applyReplaceRegex(
    String input,
    String pattern, {
    required String phase,
    required String field,
    required RuleContext context,
  }) async {
    final logs = <String>[];
    final evaluator = jsEvaluator;
    final outcome = await RegexRule.applyReplaceRule(
      input,
      pattern,
      logs: logs,
      // 未注入求值器时传 null：由 applyReplaceRule 记录「未注入」日志并
      // 保留原文，而不是伪装成脚本执行失败。
      runJs: evaluator == null
          ? null
          : (script, result) => _runReplaceRegexJs(
              script,
              result,
              evaluator: evaluator,
              context: context,
            ),
    );
    final error = outcome.error;
    if (error != null) {
      throw ParserException(
        kind: ParserErrorKind.invalidFormat,
        phase: phase,
        message: '$field 不是合法正则: $error',
        field: field,
        rule: pattern,
        cause: error,
      );
    }
    if (outcome.degraded) {
      // 脚本降级只写固定标签事件：脚本原文、正文与异常文本都不进操作日志。
      SourceOperationLog.mark('$phase 正文替换降级', field: field);
    }
    return outcome.text;
  }

  /// 执行 `replaceRegex` 的 `@js:` / `<js>` 脚本：以当前正文为全局
  /// `result`，返回脚本产出的第一个字符串结果；带错误诊断（执行失败、
  /// 能力未接入、超预算等）时返回 null，由 [RegexRule.applyReplaceRule]
  /// 保留原文并标记降级。
  Future<String?> _runReplaceRegexJs(
    String script,
    String result, {
    required JsEvaluator evaluator,
    required RuleContext context,
  }) async {
    // 空脚本会把正文整体替换成空串：按「结果不可用」处理，保留原文。
    if (script.trim().isEmpty) return null;
    final evaluation = await evaluator.evaluate(
      script,
      content: result,
      context: context,
    );
    for (final diagnostic in evaluation.diagnostics) {
      if (diagnostic.isError) return null;
    }
    // 求值器把空串结果折成空列表（与脚本返回 null/undefined 同形），按
    // 「返回空串 = 正文被全部过滤」接受；只有错误诊断才降级保留原文。
    return evaluation.values.isEmpty ? '' : evaluation.values.first;
  }

  /// 编译正则：支持 `##pattern##replacement`、`/pattern/flags`
  /// （i / m / s）与裸正则三种写法。
  RegExp _compileRegex(
    String pattern, {
    required String phase,
    required String field,
  }) {
    final trimmed = pattern.trim();
    try {
      if (trimmed.startsWith('##')) {
        final parts = trimmed.split('##');
        final expr = parts.length >= 2 ? parts[1] : '';
        return RegExp(expr);
      }
      if (trimmed.startsWith('/') && trimmed.lastIndexOf('/') > 0) {
        final last = trimmed.lastIndexOf('/');
        final expr = trimmed.substring(1, last);
        final flags = trimmed.substring(last + 1);
        return RegExp(
          expr,
          caseSensitive: !flags.contains('i'),
          multiLine: flags.contains('m'),
          dotAll: flags.contains('s'),
        );
      }
      return RegExp(trimmed);
    } catch (e) {
      throw ParserException(
        kind: ParserErrorKind.invalidFormat,
        phase: phase,
        message: '$field 不是合法正则: $e',
        field: field,
        rule: pattern,
        cause: e,
      );
    }
  }

  /// 按 `ruleContent.sourceRegex` 从正文中提取资源 URL。
  ///
  /// 语义假设（**语义待验证**，规范仅列出字段名）：正则含捕获组时取首个
  /// 非空捕获组，否则取整个匹配；匹配结果解析为绝对 URL 并去重保序。
  List<String> _extractResources(
    String input,
    String? pattern, {
    required String baseUrl,
    required String phase,
    required String field,
  }) {
    final trimmed = pattern?.trim() ?? '';
    if (trimmed.isEmpty) return const <String>[];
    final regExp = _compileRegex(trimmed, phase: phase, field: field);
    final resources = <String>[];
    final seen = <String>{};
    for (final match in regExp.allMatches(input)) {
      var raw = '';
      for (var i = 1; i <= match.groupCount; i++) {
        final group = match.group(i)?.trim() ?? '';
        if (group.isNotEmpty) {
          raw = group;
          break;
        }
      }
      if (raw.isEmpty) raw = match.group(0)?.trim() ?? '';
      if (raw.isEmpty) continue;
      final resolved = resolveUrl(baseUrl, raw);
      if (seen.add(resolved)) resources.add(resolved);
    }
    return resources;
  }

  /// 收集「能力未接入」字段诊断：仅对配置了非空值的字段产生，
  /// 不中断流水线，由结果对象的 `diagnostics` 承载。
  void _collectUnsupportedFieldDiagnostics(
    List<JsDiagnostic> diagnostics, {
    required Map<String, String?> fields,
  }) {
    for (final entry in fields.entries) {
      final value = entry.value?.trim() ?? '';
      if (value.isEmpty) continue;
      // 字段名可能来自书源 JSON 的动态键：先收敛为固定安全标签，
      // 不让任意字符串进入可复制的诊断 / 日志文本。
      final field = _safeRuleField(entry.key);
      diagnostics.add(
        JsDiagnostic(
          code: RuleDiagnosticCode.capabilityUnsupported,
          message: '能力未接入：$field 需要尚未接入的执行能力，已跳过该字段',
          capability: field,
          ruleField: field,
        ),
      );
    }
  }

  /// 段评规则内的 JS 类字段与未展开语义的系列字段（`summary*` /
  /// `reviewDetail*` / `detail*` / `reply*`）：按字段给出「能力未接入」
  /// 诊断，不中断段评读取。
  void _collectReviewUnsupportedDiagnostics(
    ReviewRule rule,
    List<JsDiagnostic> diagnostics,
  ) {
    final keys = rule.extra.keys.toList()..sort();
    for (final key in keys) {
      final value = rule.extra[key];
      if (value == null) continue;
      if (value is String && value.trim().isEmpty) continue;
      final lower = key.toLowerCase();
      final isJsField = lower.endsWith('js');
      final isUnverifiedSeries =
          key.startsWith('summary') ||
          key.startsWith('reviewDetail') ||
          key.startsWith('detail') ||
          key.startsWith('reply');
      if (!isJsField && !isUnverifiedSeries) continue;
      // `key` 来自书源 JSON，可能是任意动态键：同样收敛为固定安全标签。
      final field = _safeRuleField('ruleReview.$key');
      diagnostics.add(
        JsDiagnostic(
          code: RuleDiagnosticCode.capabilityUnsupported,
          message: isJsField
              ? '能力未接入：$field 需要尚未接入的 JS 执行能力，已跳过该字段'
              : '能力未接入：$field 属于语义待验证的系列字段，本轮未执行该字段',
          capability: field,
          ruleField: field,
        ),
      );
    }
  }

  Future<RuleResponse> _eval({
    required String phase,
    required String field,
    required String? rule,
    required Object? content,
    required RuleContext context,
    required RuleResultMode mode,
  }) async {
    if (rule == null || rule.trim().isEmpty) {
      throw _ruleMissing(
        phase: phase,
        message: '缺少规则字段 $field',
        field: field,
        url: context.baseUrl,
      );
    }
    try {
      return await ruleEngine.evaluate(
        RuleRequest(
          rule: rule,
          content: content,
          context: context
              .withXPathElementAsXml(_isXPathContainerField(field))
              .withCssElementAsHtml(_isXPathContainerField(field)),
          mode: mode,
        ),
      );
    } on ParserException {
      rethrow;
    } catch (e) {
      throw ParserException(
        kind: ParserErrorKind.ruleEvaluation,
        phase: phase,
        message: '规则求值异常: $e',
        field: field,
        rule: rule,
        url: context.baseUrl,
        cause: e,
      );
    }
  }

  Future<RuleResponse> _evalOptional({
    required String phase,
    required String field,
    required String? rule,
    required Object? content,
    required RuleContext context,
    RuleResultMode mode = RuleResultMode.first,
    bool throwOnFailure = false,
  }) async {
    if (rule == null || rule.trim().isEmpty) {
      return const RuleResponse();
    }
    final response = await _eval(
      phase: phase,
      field: field,
      rule: rule,
      content: content,
      context: context,
      mode: mode,
    );
    if (throwOnFailure) {
      final diagnostic = _dominantDiagnostic(response.diagnostics);
      if (diagnostic != null) {
        throw ParserException.fromDiagnostic(
          diagnostic: diagnostic,
          phase: phase,
          field: field,
          rule: rule,
          url: context.baseUrl,
        );
      }
    }
    return response;
  }

  /// 可选单值字段：规则缺失或结果为空时返回空串。
  Future<String> _scalar(
    String? rule,
    String field,
    String phase,
    Object? content,
    RuleContext context,
  ) async {
    final response = await _evalOptional(
      phase: phase,
      field: field,
      rule: rule,
      content: content,
      context: context,
      mode: RuleResultMode.first,
    );
    return (response.first ?? '').trim();
  }

  /// 必需单值字段：规则缺失抛 [ParserErrorKind.ruleMissing]，结果为空抛
  /// [ParserErrorKind.emptyResult]。
  Future<String> _requiredScalar(
    String? rule,
    String field,
    String phase,
    Object? content,
    RuleContext context,
    String url,
  ) async {
    final response = await _eval(
      phase: phase,
      field: field,
      rule: rule,
      content: content,
      context: context,
      mode: RuleResultMode.first,
    );
    final value = (response.first ?? '').trim();
    if (value.isEmpty) {
      throw _responseException(
        response,
        phase: phase,
        field: field,
        noMatchMessage: '规则未匹配到 $field',
        rule: rule,
        url: url,
      );
    }
    return value;
  }

  /// 列表条目内的必需字段：错误信息携带条目序号便于定位。
  Future<String> _itemField(
    String? rule,
    String field,
    String phase,
    Object? item,
    RuleContext context,
    String pageUrl,
    int index,
  ) async {
    final response = await _eval(
      phase: phase,
      field: field,
      rule: rule,
      content: item,
      context: context,
      mode: RuleResultMode.first,
    );
    final value = (response.first ?? '').trim();
    if (value.isEmpty) {
      throw _responseException(
        response,
        phase: phase,
        field: field,
        noMatchMessage: '第 ${index + 1} 个条目缺少 $field',
        rule: rule,
        url: pageUrl,
      );
    }
    return value;
  }

  /// 构造带 `E_RULE_MISSING` 诊断的解析异常。
  static ParserException _ruleMissing({
    required String phase,
    required String message,
    required String field,
    String? rule,
    String? url,
  }) {
    return ParserException.fromDiagnostic(
      diagnostic: JsDiagnostic(
        code: RuleDiagnosticCode.ruleMissing,
        message: message,
        ruleField: field,
      ),
      phase: phase,
      field: field,
      rule: rule,
      url: url,
    );
  }

  /// 按 [RuleResponse] 的五态判别构造解析异常。
  ///
  /// 结果为空且存在错误类诊断（能力缺失 / 执行失败 / 超时 / 缺规则）时，
  /// 抛出携带主导诊断的 [ParserException]；否则按正常无匹配（`E_NO_MATCH`）
  /// 使用 [noMatchMessage] 文案。
  static ParserException _responseException(
    RuleResponse response, {
    required String phase,
    required String field,
    required String noMatchMessage,
    String? rule,
    String? url,
  }) {
    return _diagnosticException(
      diagnostics: response.diagnostics,
      hasValues: response.values.isNotEmpty,
      phase: phase,
      field: field,
      noMatchMessage: noMatchMessage,
      rule: rule,
      url: url,
    );
  }

  static ParserException _diagnosticException({
    required Iterable<JsDiagnostic> diagnostics,
    required bool hasValues,
    required String phase,
    required String field,
    required String noMatchMessage,
    String? rule,
    String? url,
  }) {
    final outcome = classifyRuleOutcome(
      hasValues: hasValues,
      diagnostics: diagnostics,
    );
    if (outcome != RuleOutcome.matched && outcome != RuleOutcome.noMatch) {
      final diagnostic = _dominantDiagnostic(diagnostics);
      if (diagnostic != null) {
        return ParserException.fromDiagnostic(
          diagnostic: diagnostic,
          phase: phase,
          field: field,
          rule: rule,
          url: url,
        );
      }
    }
    return ParserException.fromDiagnostic(
      diagnostic: JsDiagnostic(
        code: RuleDiagnosticCode.noMatch,
        message: noMatchMessage,
        ruleField: field,
      ),
      phase: phase,
      field: field,
      rule: rule,
      url: url,
    );
  }

  /// 按 [classifyRuleOutcome] 的优先级挑选主导错误诊断：
  /// 超时/取消 > 能力未接入 > 执行失败 > 缺规则 > 其他错误。
  static JsDiagnostic? _dominantDiagnostic(Iterable<JsDiagnostic> diagnostics) {
    JsDiagnostic? unsupported;
    JsDiagnostic? executionFailure;
    JsDiagnostic? missing;
    JsDiagnostic? fallback;
    for (final diagnostic in diagnostics) {
      final code = diagnostic.code;
      if (RuleDiagnosticCode.isTimeoutOrCancelled(code)) return diagnostic;
      if (RuleDiagnosticCode.isUnsupported(code)) {
        unsupported ??= diagnostic;
      } else if (RuleDiagnosticCode.isExecutionFailure(code)) {
        executionFailure ??= diagnostic;
      } else if (RuleDiagnosticCode.isRuleMissing(code)) {
        missing ??= diagnostic;
      } else if (diagnostic.isError) {
        fallback ??= diagnostic;
      }
    }
    return unsupported ?? executionFailure ?? missing ?? fallback;
  }

  bool _parseBool(String value) {
    final normalized = value.trim().toLowerCase();
    if (normalized.isEmpty) return false;
    if (normalized == 'false' || normalized == '0') return false;
    return true;
  }
}

/// 解析层字段中，XPath 选中元素节点时需保留序列化 XML（供后续字段规则
/// 继续解析子元素）的列表/容器字段：搜索结果列表、发现列表、目录列表与
/// 详情 `init`（列表首项）。其余字段（正文、段评、下载链接等）按标量文本取用。
bool _isXPathContainerField(String field) {
  return field == 'ruleBookInfo.init' ||
      field == 'ruleToc.chapterList' ||
      field.endsWith('.bookList');
}

/// URL 模板中是否存在零参标识符函数占位符 `{{name()}}`。
final RegExp _libraryFunctionTemplatePattern = RegExp(
  r'\{\{\s*[A-Za-z_][A-Za-z0-9_]*\s*\(\s*\)\s*\}\}',
);

bool _hasLibraryFunctionTemplate(String template) =>
    _libraryFunctionTemplatePattern.hasMatch(template);
